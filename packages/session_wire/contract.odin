package session_wire

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"

Guest_Kind :: enum u8 {
	Local,
	Remote,
}

Grant_Class :: enum u8 {
	Spawn,
	Observe,
	Act,
	Kill,
	Shape,
}

GRANT_CLASSES := [Grant_Class]string{
	.Spawn   = "spawn",
	.Observe = "observe",
	.Act     = "act",
	.Kill    = "kill",
	.Shape   = "shape",
}

grant_class_from_string :: proc(s: string) -> (Grant_Class, bool) {
	for name, cls in GRANT_CLASSES {
		if s == name do return cls, true
	}
	return .Spawn, false
}

Session_Target :: struct {
	id:   u32,
	name: string,
}

// The zero value is SessEmpty (FM-3): nothing is allowed. FM-3's
// sess_allows = any | (own & t.owned) | t.id in targets |
// (t.id in owned_targets & t.owned). Names are resolved to ids outside the model.
Sessions_Field :: struct {
	any:            bool,
	own:            bool,
	targets:        []Session_Target,
	owned_targets:  []Session_Target,
}

Use_Limit :: enum u8 {
	Missing,
	Once,
	Instance,
	Unlimited,
}

Use_Req :: enum u8 {
	First,
	Subsequent,
	Next_Instance,
}

Expiry_Field :: struct {
	use_limit:  Use_Limit,
	duration:   time.Duration,
	local_only: bool,
}

Max_Field :: struct {
	present: bool,
	limit:   u32,
}

Spawn_Rule :: struct {
	max:    Max_Field,
	expiry: Expiry_Field,
}

Sess_Rule :: struct {
	sessions: Sessions_Field,
	expiry:   Expiry_Field,
}

Entry :: struct($T: typeid) {
	omitted: bool,
	rule:    T,
}

Contract :: struct {
	guests:  []string,
	spawn:   Entry(Spawn_Rule),
	observe: Entry(Sess_Rule),
	act:     Entry(Sess_Rule),
	kill:    Entry(Sess_Rule),
	shape:   Entry(Sess_Rule),
}

// contract_nothing: a contract that allows nothing (every class omitted, no
// guests): what an inbound bridge stream gets when its peer has no usable grant.
contract_nothing :: proc() -> Contract {
	return {spawn = {omitted = true}, observe = {omitted = true}, act = {omitted = true}, kill = {omitted = true}, shape = {omitted = true}}
}

Guest_Req :: struct {
	cls:          Grant_Class,
	target_own:   bool,
	target_other: bool,
	session_id:   u32,
	session_name: string,
	used:         u32,
	now:          time.Duration,
	use:          Use_Req,
}

parse_expiry :: proc(s: string) -> (exp: Expiry_Field, ok: bool) {
	switch s {
	case "once":
		return {use_limit = .Once}, true
	case "instance":
		return {use_limit = .Instance}, true
	case "never":
		return {use_limit = .Unlimited, local_only = true}, true
	}
	dur, dok := parse_duration(s)
	if dok do return {use_limit = .Unlimited, duration = dur}, true
	return {}, false
}

format_expiry :: proc(exp: Expiry_Field, allocator := context.temp_allocator) -> string {
	if exp.use_limit == .Missing do return ""
	if exp.use_limit == .Once {
		if exp.duration > 0 {
			return fmt.tprintf("once, %s", format_duration(exp.duration, allocator))
		}
		return "once"
	}
	if exp.use_limit == .Instance {
		if exp.duration > 0 {
			return fmt.tprintf("instance, %s", format_duration(exp.duration, allocator))
		}
		return "instance"
	}
	if exp.duration > 0 {
		return format_duration(exp.duration, allocator)
	}
	if exp.local_only {
		return "never"
	}
	return ""
}

format_sessions :: proc(sf: Sessions_Field, allocator := context.temp_allocator) -> string {
	if sf.any do return "any"
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if sf.own do strings.write_string(&b, "own")
	if len(sf.targets) > 0 {
		if sf.own do strings.write_string(&b, "+")
		_format_targets(&b, sf.targets, allocator)
	}
	if len(sf.owned_targets) > 0 {
		if sf.own || len(sf.targets) > 0 do strings.write_string(&b, "+")
		strings.write_string(&b, "owned")
		_format_targets(&b, sf.owned_targets, allocator)
	}
	return strings.to_string(b)
}

@(private = "file")
_format_targets :: proc(b: ^strings.Builder, targets: []Session_Target, allocator: runtime.Allocator) {
	strings.write_string(b, "{")
	for t, i in targets {
		if i > 0 do strings.write_string(b, ", ")
		if t.id > 0 {
			strings.write_string(b, fmt.tprintf("%d", t.id))
		} else {
			strings.write_string(b, fmt.tprintf("%q", t.name))
		}
	}
	strings.write_string(b, "}")
}

contract_clone_sessions :: proc(sf: Sessions_Field, allocator := context.allocator) -> Sessions_Field {
	res := sf
	res.targets = _clone_targets(sf.targets, allocator)
	res.owned_targets = _clone_targets(sf.owned_targets, allocator)
	return res
}

@(private = "file")
_clone_targets :: proc(targets: []Session_Target, allocator: runtime.Allocator) -> []Session_Target {
	if len(targets) == 0 do return nil
	out := make([]Session_Target, len(targets), allocator)
	for t, i in targets do out[i] = {id = t.id, name = strings.clone(t.name, allocator)}
	return out
}

contract_clone :: proc(c: Contract, allocator := context.allocator) -> Contract {
	res := c
	if len(c.guests) > 0 {
		res.guests = make([]string, len(c.guests), allocator)
		for g, i in c.guests do res.guests[i] = strings.clone(g, allocator)
	}
	res.observe.rule.sessions = contract_clone_sessions(c.observe.rule.sessions, allocator)
	res.act.rule.sessions = contract_clone_sessions(c.act.rule.sessions, allocator)
	res.kill.rule.sessions = contract_clone_sessions(c.kill.rule.sessions, allocator)
	res.shape.rule.sessions = contract_clone_sessions(c.shape.rule.sessions, allocator)
	return res
}
