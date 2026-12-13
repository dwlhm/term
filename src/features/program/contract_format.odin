package feature_program

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import proto "../../../packages/session_wire"
Contract_Json_Allow :: struct {
	sessions: string     `json:"sessions,omitempty"`,
	max:      Maybe(u32) `json:"max,omitempty"`,
	expiry:   string     `json:"expiry"`,
}

Contract_Json :: struct {
	type:     string                          `json:"type"`,
	name:     string                          `json:"name,omitempty"`,
	peer_key: string                          `json:"peer_key,omitempty"`,
	path:     string                          `json:"path,omitempty"`,
	allow:    map[string]Contract_Json_Allow `json:"allow"`,
	warnings: []string                        `json:"warnings"`,
}

contract_format_json :: proc(c: proto.Contract, warnings: []string = nil, path := "", allocator := context.temp_allocator, name := "", peer_key := "") -> string {
	cj: Contract_Json
	cj.type = "define"
	cj.name = name
	cj.peer_key = peer_key
	cj.path = path
	cj.warnings = warnings
	cj.allow = make(map[string]Contract_Json_Allow, allocator)

	if !c.spawn.omitted {
		cj.allow["spawn"] = {
			max = c.spawn.rule.max.limit,
			expiry = proto.format_expiry(c.spawn.rule.expiry, allocator),
		}
	}
	_append_sess_json(&cj.allow, "observe", c.observe, allocator)
	_append_sess_json(&cj.allow, "act", c.act, allocator)
	_append_sess_json(&cj.allow, "kill", c.kill, allocator)
	_append_sess_json(&cj.allow, "shape", c.shape, allocator)

	data, _ := json.marshal(cj, allocator = allocator)
	return string(data)
}

@(private = "file")
_append_sess_json :: proc(m: ^map[string]Contract_Json_Allow, name: string, entry: proto.Entry(proto.Sess_Rule), allocator: runtime.Allocator) {
	if entry.omitted do return
	m[name] = {
		sessions = proto.format_sessions(entry.rule.sessions, allocator),
		expiry = proto.format_expiry(entry.rule.expiry, allocator),
	}
}

contract_format_summary :: proc(c: proto.Contract, warnings: []string = nil, path := "", allocator := context.temp_allocator, name := "", peer_key := "") -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)

	if len(path) > 0 do fmt.sbprintfln(&b, "Define: %s", path)
	if len(name) > 0 do fmt.sbprintfln(&b, "Name: %s", name)
	if len(peer_key) > 0 do fmt.sbprintfln(&b, "Peer: %s", peer_key)
	strings.write_string(&b, "Permissions:\n")

	if !c.spawn.omitted {
		fmt.sbprintfln(&b, "  %-8s max %d, expiry %s", "spawn", c.spawn.rule.max.limit, proto.format_expiry(c.spawn.rule.expiry, allocator))
	}
	_append_sess_summary(&b, "observe", c.observe, allocator)
	_append_sess_summary(&b, "act", c.act, allocator)
	_append_sess_summary(&b, "kill", c.kill, allocator)
	_append_sess_summary(&b, "shape", c.shape, allocator)

	for w in warnings do fmt.sbprintfln(&b, "%s", w)
	return strings.to_string(b)
}

@(private = "file")
_append_sess_summary :: proc(b: ^strings.Builder, name: string, entry: proto.Entry(proto.Sess_Rule), allocator: runtime.Allocator) {
	if entry.omitted do return
	sess_str := proto.format_sessions(entry.rule.sessions, allocator)
	exp_str := proto.format_expiry(entry.rule.expiry, allocator)
	fmt.sbprintfln(b, "  %-8s sessions %s, expiry %s", name, sess_str, exp_str)
}
