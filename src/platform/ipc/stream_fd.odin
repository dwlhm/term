package platform_ipc

// File descriptors over a Stream_Conn (SCM_RIGHTS). A STREAM_FD frame carries
// [kind u8][payload] and exactly one fd, sent with the frame's first byte;
// fds reach the receiver no later than that byte, so the n-th STREAM_FD frame
// owns the n-th fd received. Fd messages are control frames: ordered among
// themselves, ahead of a channel's DATA, so a receiver pairs an fd with what
// it belongs to by an id in its body, not by its place in the stream.
// Security:
// - only a conn that opted in (accept_fds) takes fds; any fd arriving
//   elsewhere is closed and the peer is a protocol error (.Bad_Frame);
// - at most STREAM_MAX_FDS wait on either side; past that the peer is in
//   error, never an fd leak;
// - every queued fd is closed when the conn detaches or is freed;
// - received fds are made close-on-exec.

import "core:c"
import "core:sys/posix"

STREAM_FD      :: u8(255) // [kind u8][payload] + one fd (SCM_RIGHTS); reserved like 0..2
STREAM_MAX_FDS :: 8

@(private)
_Fd_Out :: struct {
	fd: posix.FD, // our dup, closed once sent
	at: u64,      // ctl byte offset of its frame
}

// stream_send_fd queues one frame of kind with a dup of fd (the caller keeps
// fd). false = the queue is full or fd cannot be duplicated.
stream_send_fd :: proc(s: ^Stream_Conn, kind: u8, channel: u32, fd: posix.FD, parts: ..[]u8) -> bool {
	if s.fd_out_len >= STREAM_MAX_FDS do return false
	dup := posix.fcntl(fd, .DUPFD_CLOEXEC, 0)
	if dup < 0 do return false
	at := s.ctl_pushed
	head := [1]u8{kind}
	all: [8][]u8
	all[0] = head[:]
	n := 1
	for p in parts {
		if n == len(all) do break
		all[n] = p
		n += 1
	}
	if !stream_send(s, STREAM_FD, channel, ..all[:n]) {
		posix.close(posix.FD(dup))
		return false
	}
	s.fd_out[s.fd_out_len] = {posix.FD(dup), at}
	s.fd_out_len += 1
	return true
}

// _ctl_write writes the front of the control queue; a frame that carries an
// fd goes with it in its first write, and no write crosses into the next such
// frame (whose fd would then arrive after its first byte).
@(private)
_ctl_write :: proc(s: ^Stream_Conn) -> bool {
	data := ring_front(&s.ctl)
	n := 0
	if s.fd_out_len > 0 {
		o := s.fd_out[0]
		if o.at == s.ctl_written {
			// Nothing of the frame after it may ride along: its fd must come with its first byte.
			if s.fd_out_len > 1 do data = data[:min(len(data), int(s.fd_out[1].at - s.ctl_written))]
			if !_write_with_fd(s, data, o.fd, &n) do return false
			posix.close(o.fd)
			copy(s.fd_out[:], s.fd_out[1:s.fd_out_len])
			s.fd_out_len -= 1
			ring_consume(&s.ctl, n)
			s.ctl_written += u64(n)
			return true
		}
		data = data[:min(len(data), int(o.at - s.ctl_written))]
	}
	if !_write_some(s, data, &n) do return false
	ring_consume(&s.ctl, n)
	s.ctl_written += u64(n)
	return true
}

@(private = "file")
_write_with_fd :: proc(s: ^Stream_Conn, data: []u8, fd: posix.FD, advanced: ^int) -> bool {
	control: [64]u64 // aligned room for one cmsghdr + an fd
	iov := posix.iovec{iov_base = raw_data(data), iov_len = c.size_t(len(data))}
	msg := posix.msghdr{msg_iov = &iov, msg_iovlen = 1, msg_control = &control, msg_controllen = size_of(control)}
	cm := posix.CMSG_FIRSTHDR(&msg)
	hdr_size := uintptr(posix.CMSG_DATA(cm)) - uintptr(cm)
	cm.cmsg_level, cm.cmsg_type = posix.SOL_SOCKET, posix.SCM_RIGHTS
	cm.cmsg_len = type_of(cm.cmsg_len)(hdr_size + size_of(posix.FD))
	(^posix.FD)(posix.CMSG_DATA(cm))^ = fd
	msg.msg_controllen = type_of(msg.msg_controllen)(cm.cmsg_len)
	for {
		n := posix.sendmsg(s.fd, &msg, {.NOSIGNAL})
		if n > 0 {
			advanced^ += int(n)
			return true
		}
		e := posix.errno()
		if n < 0 && e == .EINTR do continue
		if n < 0 && e == .EAGAIN do return false
		s.err = .Closed if e == .EPIPE || e == .ECONNRESET else .Socket_Failed
		return false
	}
}

// _recv reads into dst and takes the fds that came with it.
@(private)
_recv :: proc(s: ^Stream_Conn, dst: []u8) -> int {
	control: [64]u64
	iov := posix.iovec{iov_base = raw_data(dst), iov_len = c.size_t(len(dst))}
	msg := posix.msghdr{msg_iov = &iov, msg_iovlen = 1, msg_control = &control, msg_controllen = size_of(control)}
	n := posix.recvmsg(s.fd, &msg, {})
	if n < 0 do return int(n)
	_take_fds(s, &msg)
	return int(n)
}

@(private = "file")
_take_fds :: proc(s: ^Stream_Conn, msg: ^posix.msghdr) {
	if .CTRUNC in msg.msg_flags do s.err = .Bad_Frame // fds were lost: the stream no longer lines up
	for cm := posix.CMSG_FIRSTHDR(msg); cm != nil; cm = posix.CMSG_NXTHDR(msg, cm) {
		if cm.cmsg_level != posix.SOL_SOCKET || cm.cmsg_type != posix.SCM_RIGHTS do continue
		hdr_size := uintptr(posix.CMSG_DATA(cm)) - uintptr(cm)
		count := (int(cm.cmsg_len) - int(hdr_size)) / size_of(posix.FD)
		fds := ([^]posix.FD)(posix.CMSG_DATA(cm))
		for i in 0 ..< count do _keep_fd(s, fds[i])
	}
}

@(private = "file")
_keep_fd :: proc(s: ^Stream_Conn, fd: posix.FD) {
	if !s.accept_fds || s.fd_in_len >= STREAM_MAX_FDS {
		posix.close(fd)
		s.err = .Bad_Frame
		return
	}
	_ = posix.fcntl(fd, .SETFD, posix.FD_CLOEXEC)
	s.fd_in[s.fd_in_len] = fd
	s.fd_in_len += 1
}

// _fd_frame turns a STREAM_FD frame into its kind, payload and fd.
@(private)
_fd_frame :: proc(s: ^Stream_Conn, channel: u32, payload: []u8) -> (f: Stream_Frame, ok: bool) {
	if !s.accept_fds || s.fd_in_len == 0 || len(payload) < 1 do return {}, false
	fd := s.fd_in[0]
	copy(s.fd_in[:], s.fd_in[1:s.fd_in_len])
	s.fd_in_len -= 1
	return {kind = payload[0], channel = channel, payload = payload[1:], fd = fd, has_fd = true}, true
}

// _close_fds closes every fd still queued either way.
@(private)
_close_fds :: proc(s: ^Stream_Conn) {
	for i in 0 ..< s.fd_in_len do posix.close(s.fd_in[i])
	for i in 0 ..< s.fd_out_len do posix.close(s.fd_out[i].fd)
	s.fd_in_len, s.fd_out_len = 0, 0
}
