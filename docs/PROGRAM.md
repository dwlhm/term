# Term programs

A term program is a Lua file that returns `term.program{…}`. It is the one
thing Term's native side knows about Lua. Lua only describes what should
happen; every effect (time, output, input, windows, and later sessions,
processes and connections) is asked of `p`, the running program, and Term
carries it out natively. Everything else is a plain Lua package.

```lua
-- greet.lua
local json = require "term.json"

return term.program {
  name = "greet",
  description = "Greet someone, a few times.",
  args = {
    { "who", "whom to greet", required = true },
    { "--times", "how often", default = 1 },
    { "--json", "print JSON lines", flag = true },
  },
  main = function(p, args)
    for i = 1, args.times do
      if args.json then p:print(json.encode({ who = args.who, n = i }))
      else p:print("hello " .. args.who) end
      p:sleep(0.1)
    end
  end,
}
```

```bash
termctl run greet.lua ann --times 2   # a path
termctl run greet ann                 # a name: ./.term/programs/greet.lua, then ~/.config/term/programs/greet.lua
termctl run greet --help              # made from description and args
termctl program ls [--json]           # every program found, with its description
termctl check greet                   # load it and say what is wrong
```

## `term.program{…}`

| Field | |
|---|---|
| `name` | required: `a-z`, `0-9`, `_`, `-` |
| `description` | one line; shown by `--help` and `termctl program ls` |
| `args` | the arguments `termctl run` parses (below); without it `main` gets the raw list |
| `main` | required: `main(p, args)` |

Each entry of `args` is `{ name, help, … }`:

- `"--name"` is an option, taking a value (`--name v` or `--name=v`); with `flag = true` it takes none and is `true` or `false`. `default = <number>` makes its value a number.
- `"name"` is a positional, in order; `required = true` makes it needed; `many = true` (the last one only) collects the rest into a list.
- `args.<name>` holds each one (`-` becomes `_`); `--` ends the options.

## How a program ends

| `main` ends with | exit code |
|---|---|
| nothing, `true` or `0` | 0 |
| `false` | 1 |
| an integer 0–125 | that integer |
| an error | 1, the message on stderr |
| bad arguments | 2, the problem and usage on stderr |
| `^C` / SIGTERM | 5 |

Error codes from packages pick the exit code: `args` 2, `timeout` 3,
`refused` 4, `cancelled` 5.

## `p`: the running program

| Method | |
|---|---|
| `p:now()` | wall clock, seconds (a float) |
| `p:sleep(s)` | wait `s` seconds |
| `p:spawn(fn, …)` | run `fn(…)` in a new fiber; a task with `:join()`, `:cancel()`, `:done()` |
| `p:queue()` | a queue: `:push(v)`, `:pop()` (waits; `nil` once closed and empty), `:close()`, `:iter()` |
| `p:defer(fn)` | run `fn` when this fiber ends, however it ends (last in, first out) |
| `p:print(…)` / `p:log(…)` | a line on stdout / stderr (arguments joined by tabs) |
| `p:out(s)` | bytes to the program's terminal, as they are |
| `p:raw(on)` | the terminal in raw mode (put back when the program ends) |
| `p:size()` | `cols, rows` of the terminal |
| `p:input{timeout = s}` | what is typed next; `nil` when nothing came in time or input ended |
| `p:read_file(path)` | a file's bytes (relative to the working directory; `~/` is home; up to 16 MiB) |
| `p:window{verb, …}` | the GUI window: `{"split", direction = "right", session = id}`, `{"tab", session = id}`, `{"show"}`, `{"attach", session = id}` |

`p.name`, `p.cwd` and `p.home` are plain fields; `p.session_id` is the id
of the session the program runs in (`nil` outside one); `p.term` is the
`termctl` executable running the program (tell another program to run that one,
so it talks to the same session core).

### Sessions

A session is its id, or a table with one (`sessions()` and `session_open`
give such tables). The first session method opens the program's one link to
the session core; a lease lives as long as that link, so it ends with the
program at the latest.

| Method | |
|---|---|
| `p:sessions()` | every session: `{id, name, state, process, cwd, title, status, controller, listening, serving, pid, cols, rows, quiet, exit_code, last_exit}` (listening: workers waiting for requests; serving: requests it runs) |
| `p:session(id or name)` | that one, or an error |
| `p:session_open{argv, cwd, name, env, clean_env, cols, rows}` | a new session (no `argv`: the login shell; a core is started when none runs); it outlives the program unless closed. `clean_env = true` is `termctl new --clean-env` |
| `p:session_close(sess)` | kill it |
| `p:snapshot(sess, {history = n})` | the screen now (read it with `term.screen`) |
| `p:wait(sess, {since = gen, quiet = s, timeout = s})` | until the screen moved past `since` and stayed quiet for `quiet` (default 0.05 s), or `timeout` (default 10 s): `{gen, exited, exit_code}` |
| `p:send(sess, input…)` | what `term.input` built, typed in one go (encoded for the modes the session's program asked for); the screen generation it went in at |
| `p:lease(sess, owner)` / `p:release(sess, flush)` | the session's input is the program's: a person's typing is held (flushed to the program on release unless `flush == false`) |
| `p:lease_mode(sess, pass)` | `pass = true`: a person's typing goes through (a handoff) |
| `p:lease_events(sess)` | a stream of `{kind = human|takeover|exited|removed, bytes, interrupt, held, exit_code}`; `:next()` (nil once it ends), `:iter()`, `:close()` |
| `p:screen_load(path)` | a screen from a snapshot saved as JSON |

### Queue

Each session has an internal task queue (`termctl tell` / `queue` from a shell,
`p:tell` / `p:queue_*` from a program). Tasks carry hierarchical IDs:
session `54`, task `54#7`, message in thread `54#7.3`. Tasks are claimed by
workers, prioritized by urgency, and never enter the PTY.

| Method | |
|---|---|
| `p:tell(sess, text, {urgency, timeout})` | enqueue task in session queue, returns `{id, session, seq, state, urgency}` |
| `p:tell(req, text)` | reply in task thread, returns `{id, msg_id, msg_seq, …}` |
| `p:tell(req, [text,] {done = "ok"\|"fail"})` | mark task done with result (idempotent) |
| `p:tell(req, {cancel = true})` | cancel task |
| `p:queue_claim(sess, {max, timeout, no_wait})` | claim highest-urgency pending task(s) for worker |
| `p:queue_show(req, {since})` | view task summary and message thread |
| `p:queue_wait(req, {["for"] = "reply"\|"done", timeout, since})` | wait for thread reply or terminal state |
| `p:queue_release(req)` | release claim back to pending |
| `p:queue_set(sess, {max_claim, cap})` | configure queue limits |
| `p:tasks(sess, opts)` | iterator yielding claimed tasks |

`term.flow.serve(p, sess, fn, {workers = 1})` drives task processing:
it claims tasks from `sess`, running `fn(p, req)` concurrently up to `workers`
at a time. If `fn` returns a text, it finishes the task as `done=ok`; if `fn`
raises an error, it finishes with `done=fail`. Ready-made programs for apps
(agy, fzf, …) live in `term-contrib`.

### Transports

Another machine, a plugin or any party outside this one reaches sessions
through an **adapter**: a process of any language that bridges a protocol
(iroh, ssh, a socket) and that a program runs. For each party the adapter
brings, the program decides who it is and what it may do; the party then
gets a session link of its own, which the core holds to that grant (the
wire: docs/PROTOCOL.md, "Transports").

| Method | |
|---|---|
| `p:adapter(argv, {cwd})` | runs the adapter (control channel on its fd 3); a stream of the parties it opens for, `{id, claim}`. It ends when the process does (an error unless it exited 0); closing it ends the process, its process group and every channel they hold |
| `p:admit(ad, id, {principal, grant = {control, create, sessions, expires}})` | party `id` gets a session link acting as `principal`, allowed only `grant` (`sessions` nil = all; `expires` in seconds) |
| `p:refuse(ad, id, reason)` | party `id` is turned away with `reason` |

`term.transport.serve(p, {run = argv, principal = fn(claim), grant =
fn(principal, claim), backoff = {min = 0.5, max = 30, healthy = 60}})` puts
these together and keeps the adapter running. `principal` returns who the
party is (nil and a reason: refused); `grant` returns `{mode = observe |
control, create, sessions, expires}` (nil: refused); a hook that fails
refuses the party. An adapter that fails is started again after
`backoff.min` seconds, twice that after each failure in a row up to
`backoff.max`; once it ran `backoff.healthy` seconds the count starts over.
`serve` returns when the adapter exits 0 by itself. An adapter that
crashes takes only its own channels with it: the core, its sessions and
their programs, and every other client go on (`scripts/transport/ss37_test.py`).
A reference adapter whose "network" is a unix socket is
`scripts/transport/unix_adapter.py`; `transport_test.py` beside it runs it
end to end.

### Screens and elements

A screen is the session's screen as the core parsed it (never raw PTY
bytes), read-only: `cols`, `rows`, `gen`, `cursor {row, col, visible}`,
`alt`, `title`, `process`, `prompt` (OSC 133 state), `status {state, app,
kind, msg, gen}` (OSC 7501; `gen`: the screen generation it last changed at,
so a turn that went working → done between two looks still shows). Its methods are `line(n)`, `lines()`, `history()`,
`cell(row, col)` (raw attributes: `char`, `fg`, `bg`, `rgb_fg`, `bold`,
`inverse`, `link`, …) and `elements()`. Rows and columns are 1-based.
`termctl snapshot <id>` prints one with its elements; `--save` writes
the JSON `p:screen_load` reads.

Each element is `{ref, role, name, text, row, col, width, height, parent,
selected, focused, checked, source}`, from three sources:

1. **marked**: what the program says itself — OSC 133 prompt rows, the line
   being typed and the last command's output; OSC 8 links. Inference never
   overrides these.
2. **inferred**: generic rules for how terminal UIs draw — box-drawing
   panels (also ones a dialog covers), dialogs and column panes, `[x]`/`( )`
   toggles, `[___]` fields, `<OK>`/`[ OK ]` and pill buttons, the selected
   list item and its siblings, status bars, scrollbars, the input at the
   cursor.
3. **refined**: what a package adds for one app (`term.screen.elements(s,
   refine)`).

### In the window

A pane a program holds a lease on shows who drives it; after a person types
there it shows that the input is held, and during a handoff that the
program waits for them. **⇧⌘.** ("Take Over from Automation" in the Command
Center) takes the session back: the lease ends (a `takeover` lease event;
`term.flow.with_lease` fails as refused).

### Fibers

`main` is the first fiber. A fiber waits only inside `p`'s methods, so Lua
between two of them runs without interruption. Rules:

- **A fiber's children never outlive it.** When a fiber's function returns,
  its unfinished children are cancelled and it waits for them to end.
- **An error is never lost.** A child's error goes to whoever waits in
  `task:join()`; if nobody does, it fails the parent.
- **Cancelling** (`task:cancel()`, or `^C` for the whole program) makes the
  fiber's next wait raise `cancelled`; its defers still run and may wait.
  A cancelled child does not fail its parent.
- Every fiber waits and nothing can wake them: the program fails
  ("every fiber waits…") instead of hanging.

A program's own coroutines (`coroutine.wrap` generators) may call `p`'s
methods; `coroutine.yield` directly in a fiber is an error.

### Limits

The sandbox has Lua's pure libraries only (`string` without `dump`,
`table`, `math` without `random`, `utf8`, `coroutine`; no `load`, `io`,
`os`, `print`), 64 MiB of memory, and 2 s of CPU between two waits; past
that, the running fiber fails ("ran over its CPU budget"). The first `^C`
cancels the program; a second one, or 5 s without it ending, stops it at
once, with its terminal put back.

## `require`

- `term.*`: Term's packages, plain Lua:
  - `term.screen`: `match(s, target, refine)` (a predicate, `"@eN"`, a text,
    or a locator `{role, name, text, match, selected, focused, checked,
    source, inside, nth}`), `elements(s, refine)`, `find(s, pattern)`,
    `find_last(s, pattern)`, `text(s)`
  - `term.input`: `key(name, …)`, `text(s)`, `paste(s)`, `raw(bytes)`,
    `click(target, {button, double})`, `scroll(target, n)`, `drag(from, to)`
  - `term.flow`: waiting and steering — `expect(p, sess, target, {timeout,
    refine, on})` (`on`: handlers for what comes in between, each once per
    wait), `gone`, `choose`, `within(p, s, fn)`, `retry(n, fn)`,
    `with_lease(p, sess, fn)` (a person's Esc or ^C, or a takeover, ends it as
    refused), `handoff(p, sess, {reason, until_})`, `ask(p, {text,
    choices})`, `serve(p, sess, fn, {workers})`; a target that does not come fails as `timeout` with the
    screen's last lines in the message
  - `term.transport`: `serve(p, {run, principal, grant, backoff})` (see
    Transports)
  - `term.status`: OSC 7501 as any program reports it — `state`, `idle`,
    `working`, `blocked`, `settled`, `is(s, app, process)`, `app`, `kind`,
    `message`, `gen(s)` and `since(s, gen)` (it reported something after
    that screen generation: a turn that ended `done` again)
  - `term.json`: `encode`, `decode`, `null`
  - `term.ui`: OSC 8400 surfaces (`split`, `popup`, `target`, `focus`,
    `show`, `hide`, `close`, `reset`, `probe`, `parse_event`); show what they
    build with `p:out`. An incoming resize event (`op 9`) brings `{kind="resize", id, cols, rows, w_px, h_px, scale}`
    where `w_px`, `h_px` and `scale` (% e.g. 100, 200) reflect true unquantized backing pixels and DPI (nil if unknown).
    `bind(id, image_id, fit)` binds a Kitty image to a
    surface and `fence(id, seq)` asks for a `fence` event once the frames
    before it are committed. The core accepts both (a bound image id is
    kept out of eviction; a frame shorter than `w*h*4` is dropped, and a
    `t=s` transfer into it must name `/term-shm-<uid>-<session id>-<name>`),
    and a viewer shows the image instead of the grid when the probe answers
    `layer=1`, which Term now reports. A bound image uses a composer layer
    when one is free; otherwise it is drawn as a Kitty quad in the surface's
    fit rect, so bind is valid output in either case
- anything else: `<name>.lua` (dots are directories) from the program's own
  directory, then `./.term/programs`, then `~/.config/term/programs`. A
  module is plain Lua; if it needs Term, it takes `p` as an argument.

Examples: `examples/term_studio.lua` and `examples/tui_surfaces.lua`
(`termctl run examples/term_studio.lua --demo`).
