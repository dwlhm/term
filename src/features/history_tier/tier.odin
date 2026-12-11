package feature_history_tier

import "core:fmt"
import "core:sync"
import "core:sys/posix"
import ipc "../../../packages/ipc"
import hist "../../../packages/history"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import codec "../../../packages/ipc/codec"
@(private = "file")
_history_stop: bool
@(private = "file")
_history_poll_set: ^ipc.Poll_Set

history_run :: proc() -> int {
	store: hist.History_Store
	hist.history_init(&store) // the default budget
	defer hist.history_destroy(&store)
	return history_run_with_store(&store)
}

history_run_with_store :: proc(store: ^hist.History_Store) -> int {
	sync.atomic_store(&_history_stop, false)
	set: ipc.Poll_Set
	if err := ipc.poll_set_init(&set, 32); err.kind != .None {
		fmt.eprintfln("history: failed to init poll set: %s", ipc.error_message(err))
		return 1
	}
	defer ipc.poll_set_destroy(&set)
	_history_poll_set = &set
	defer _history_poll_set = nil
	_install_history_signals()

	c: ipc.Client
	if err := rt.session_open(&c, .Derived, false); err.kind != .None {
		fmt.eprintfln("history: failed to connect to core: %s", rt.error_text(err))
		return 1
	}
	defer ipc.client_close(&c)

	srv: ipc.Server
	if err := history_server_open(&srv, &set); err.kind != .None {
		fmt.eprintfln("history: failed to open history server: %s", ipc.error_message(err))
		return 1
	}
	defer ipc.server_close(&srv)

	return _history_run_services(store, &c, &srv, &set)
}

@(private = "file")
_history_run_services :: proc(store: ^hist.History_Store, c: ^ipc.Client, srv: ^ipc.Server, set: ^ipc.Poll_Set) -> int {
	pfd, _, ok := ipc.client_pollfd(c)
	if !ok {
		fmt.eprintfln("history: failed to get client pollfd")
		return 1
	}
	watch, werr := ipc.poll_set_watch(set, pfd.fd, _on_client_ready, nil, _fd_want_from_pollfd(pfd))
	if werr.kind != .None {
		fmt.eprintfln("history: failed to watch core client fd: %s", ipc.error_message(werr))
		return 1
	}
	defer ipc.poll_set_unwatch(set, watch)

	subscribed := make(map[u32]bool, 16)
	defer delete(subscribed)
	list_tk, _ := ipc.client_start(c, proto.MSG_LIST, nil)

	return _history_main_loop(store, c, srv, set, watch, &subscribed, list_tk)
}

@(private = "file")
_history_main_loop :: proc(
	store: ^hist.History_Store,
	c: ^ipc.Client,
	srv: ^ipc.Server,
	set: ^ipc.Poll_Set,
	watch: ipc.Fd_Watch,
	subscribed: ^map[u32]bool,
	list_tk: ipc.Ticket,
) -> int {
	for !sync.atomic_load(&_history_stop) {
		pfd, due, ok := ipc.client_pollfd(c)
		if !ok do break
		ipc.poll_set_want(set, watch, _fd_want_from_pollfd(pfd))
		due_ns: i64 = -1
		if due._nsec > 0 do due_ns = due._nsec
		ipc.poll_set_wait(set, due_ns)

		core_lost := false
		for {
			ev, err := ipc.client_poll(c, ipc.NO_WAIT)
			if err.kind == .Timeout do break
			if err.kind != .None {
				core_lost = true
				break
			}
			_dispatch_event(store, c, subscribed, list_tk, ev)
		}
		if core_lost do break
		history_server_drain(srv, store)
	}
	return 0
}

@(private = "file")
_on_client_ready :: proc(data: rawptr, ev: ipc.Fd_Event) {}

@(private = "file")
_fd_want_from_pollfd :: proc(pfd: posix.pollfd) -> ipc.Fd_Want {
	want: ipc.Fd_Want
	if .IN in pfd.events do want += {.Readable}
	if .OUT in pfd.events do want += {.Writable}
	return want
}

@(private = "file")
_dispatch_event :: proc(
	store: ^hist.History_Store,
	c: ^ipc.Client,
	subscribed: ^map[u32]bool,
	list_tk: ipc.Ticket,
	ev: ipc.Client_Event,
) {
	switch e in ev {
	case ipc.Late_Answer:
		if e.ticket == list_tk && e.err.kind == .None && e.answer.kind == proto.MSG_SESSIONS {
			_handle_sessions_reply(c, subscribed, e.answer.body)
		}
	case ipc.Notice:
		_handle_notice(store, c, subscribed, e)
	case ipc.Stream_Fd:
		posix.close(e.fd)
	case ipc.Progress, ipc.Stream_Data, ipc.Stream_End:
	}
}

@(private = "file")
_subscribe_session :: proc(c: ^ipc.Client, subscribed: ^map[u32]bool, id: u32) {
	if id == 0 || subscribed[id] do return
	subscribed[id] = true
	buf: [16]u8
	w := codec.wire_writer(buf[:])
	proto.enc_block_sub_req(&w, {id = id, enable = true})
	_, _ = ipc.client_start(c, proto.MSG_BLOCK_SUB, codec.wire_bytes_written(&w))
}

@(private = "file")
_handle_sessions_reply :: proc(c: ^ipc.Client, subscribed: ^map[u32]bool, body: []u8) {
	r := codec.wire_reader(body)
	count := codec.wr_u32(&r)
	for _ in 0 ..< count {
		if !r.ok do break
		row := proto.dec_row(&r)
		_subscribe_session(c, subscribed, row.id)
	}
}

@(private = "file")
_handle_notice :: proc(store: ^hist.History_Store, c: ^ipc.Client, subscribed: ^map[u32]bool, n: ipc.Notice) {
	r := codec.wire_reader(n.body)
	switch n.kind {
	case proto.MSG_EVENT:
		row := proto.dec_row(&r)
		if r.ok && row.id > 0 do _subscribe_session(c, subscribed, row.id)
	case proto.MSG_BLOCK:
		block := proto.dec_block_event(&r)
		if r.ok {
			hist.history_ingest(store, block.session_id, _history_event(block))
			if block.kind == .Complete || block.kind == .Partial {
				fmt.printf("history: block sess=%d id=%d kind=%v lines=%d\n", block.session_id, block.block_id, block.kind, len(block.lines))
			}
		}
	case proto.MSG_REMOVED:
		id := codec.wr_u32(&r)
		if r.ok {
			hist.history_forget(store, id)
			delete_key(subscribed, id)
			fmt.printf("history: forget sess=%d\n", id)
		}
	}
}

@(private = "file")
_sig_handler :: proc "c" (sig: posix.Signal) {
	sync.atomic_store(&_history_stop, true)
	if _history_poll_set != nil {
		ipc.poll_set_poke(_history_poll_set)
	}
}

@(private = "file")
_install_history_signals :: proc() {
	posix.signal(.SIGTERM, _sig_handler)
	posix.signal(.SIGINT, _sig_handler)
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
}

// _history_event: a BLOCK notice as the store's event.
@(private = "file")
_history_event :: proc(b: proto.Block_Event) -> hist.Event {
	switch b.kind {
	case .Clear: return hist.Clear{}
	case .Gap:   return hist.Gap{}
	case .Partial, .Complete:
		u := hist.Block_Update{
			block_id   = b.block_id,
			source     = hist.Source(b.source),
			command    = b.command,
			status     = hist.Status(b.status),
			cwd        = b.cwd,
			started_ns = b.started_ns,
			ended_ns   = b.ended_ns,
			alt        = b.alt,
			cont_head  = b.cont_head,
			cont_tail  = b.cont_tail,
			lines      = b.lines,
		}
		if b.has_exit_code do u.exit_code = b.exit_code
		return hist.Complete(u) if b.kind == .Complete else hist.Partial(u)
	}
	return nil
}
