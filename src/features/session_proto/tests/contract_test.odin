package feature_session_proto_tests

import "core:testing"
import "core:time"
import proto ".."

@(test)
test_parse_duration :: proc(t: ^testing.T) {
	d, ok := proto.parse_duration("500ms")
	testing.expect(t, ok && d == 500 * time.Millisecond, "500ms")

	d, ok = proto.parse_duration("10s")
	testing.expect(t, ok && d == 10 * time.Second, "10s")

	d, ok = proto.parse_duration("30m")
	testing.expect(t, ok && d == 30 * time.Minute, "30m")

	d, ok = proto.parse_duration("8h")
	testing.expect(t, ok && d == 8 * time.Hour, "8h")

	d, ok = proto.parse_duration("1d")
	testing.expect(t, ok && d == 24 * time.Hour, "1d")

	_, ok = proto.parse_duration("")
	testing.expect(t, !ok, "empty")

	_, ok = proto.parse_duration("0s")
	testing.expect(t, !ok, "0s")

	_, ok = proto.parse_duration("-5m")
	testing.expect(t, !ok, "negative")

	_, ok = proto.parse_duration("invalid")
	testing.expect(t, !ok, "invalid")
}

@(test)
test_parse_expiry :: proc(t: ^testing.T) {
	exp, ok := proto.parse_expiry("once")
	testing.expect(t, ok && exp.use_limit == .Once && exp.duration == 0 && !exp.local_only, "once")

	exp, ok = proto.parse_expiry("instance")
	testing.expect(t, ok && exp.use_limit == .Instance && exp.duration == 0 && !exp.local_only, "instance")

	exp, ok = proto.parse_expiry("never")
	testing.expect(t, ok && exp.use_limit == .Unlimited && exp.duration == 0 && exp.local_only, "never")

	exp, ok = proto.parse_expiry("8h")
	testing.expect(t, ok && exp.use_limit == .Unlimited && exp.duration == 8 * time.Hour && !exp.local_only, "8h")

	_, ok = proto.parse_expiry("bogus")
	testing.expect(t, !ok, "bogus")
}

@(test)
test_G_L1_omitted_denied :: proc(t: ^testing.T) {
	c: proto.Contract
	c.spawn = {omitted = true}
	c.observe = {omitted = true}
	c.act = {omitted = true}
	c.kill = {omitted = true}
	c.shape = {omitted = true}
	c.message = {omitted = true}

	req_spawn := proto.Guest_Req{cls = .Spawn, used = 0, now = 0}
	testing.expect(t, !proto.contract_allows(c, req_spawn, .Local), "omitted spawn denied")

	req_act := proto.Guest_Req{cls = .Act, target_own = true, now = 0}
	testing.expect(t, !proto.contract_allows(c, req_act, .Local), "omitted act denied")

	req_kill := proto.Guest_Req{cls = .Kill, target_own = true, now = 0}
	testing.expect(t, !proto.contract_allows(c, req_kill, .Local), "omitted kill denied")
}

@(test)
test_G_L2_empty_fields_denied :: proc(t: ^testing.T) {
	c: proto.Contract
	c.spawn = {
		omitted = false,
		rule = {
			max = {present = true, limit = 0},
			expiry = {use_limit = .Unlimited, duration = time.Hour},
		},
	}
	c.act = {
		omitted = false,
		rule = {
			sessions = {kind = .Missing},
			expiry = {use_limit = .Unlimited, duration = time.Hour},
		},
	}

	req_spawn := proto.Guest_Req{cls = .Spawn, used = 0, now = 0}
	testing.expect(t, !proto.contract_allows(c, req_spawn, .Local), "limit 0 denied")

	req_act := proto.Guest_Req{cls = .Act, target_own = true, now = 0}
	testing.expect(t, !proto.contract_allows(c, req_act, .Local), "missing sessions denied")
}

@(test)
test_expiry_never_local_only :: proc(t: ^testing.T) {
	c: proto.Contract
	c.act = {
		omitted = false,
		rule = {
			sessions = {kind = .Own},
			expiry = {use_limit = .Unlimited, local_only = true},
		},
	}
	req := proto.Guest_Req{cls = .Act, target_own = true, now = 0}

	testing.expect(t, proto.contract_allows(c, req, .Local), "never allowed for local guest")
	testing.expect(t, !proto.contract_allows(c, req, .Remote), "never denied for remote guest")
}

@(test)
test_sess_list_inter_does_not_leak_name :: proc(t: ^testing.T) {
	// A has name "foo", B has name "bar" -> inter is Missing
	a_foo := proto.Sessions_Field{
		kind = .List,
		targets = []proto.Session_Target{{id = 0, name = "foo"}},
	}
	b_bar := proto.Sessions_Field{
		kind = .List,
		targets = []proto.Session_Target{{id = 0, name = "bar"}},
	}
	inter_ab := proto.sess_inter(a_foo, b_bar, context.temp_allocator)
	testing.expect(t, inter_ab.kind == .Missing, "foo and bar conflict -> missing")

	// A has {id=54, name="foo"}, B has {id=54, name="bar"} -> conflict, missing
	a_id_foo := proto.Sessions_Field{
		kind = .List,
		targets = []proto.Session_Target{{id = 54, name = "foo"}},
	}
	b_id_bar := proto.Sessions_Field{
		kind = .List,
		targets = []proto.Session_Target{{id = 54, name = "bar"}},
	}
	inter_id := proto.sess_inter(a_id_foo, b_id_bar, context.temp_allocator)
	testing.expect(t, inter_id.kind == .Missing, "same id different name -> missing")

	// A has {id=54, name="foo"}, B has {id=54} (no name) -> inter has {id=54, name="foo"}
	b_id_only := proto.Sessions_Field{
		kind = .List,
		targets = []proto.Session_Target{{id = 54, name = ""}},
	}
	inter_merged := proto.sess_inter(a_id_foo, b_id_only, context.temp_allocator)
	testing.expect(t, inter_merged.kind == .List, "merged kind is list")
	testing.expect(t, len(inter_merged.targets) == 1, "merged has 1 target")
	testing.expect(t, inter_merged.targets[0].id == 54, "merged id is 54")
	testing.expect(t, inter_merged.targets[0].name == "foo", "merged name is foo")

	// Name "foo" MUST NOT be allowed for session id 99
	req_99_foo := proto.Guest_Req{cls = .Act, session_id = 99, session_name = "foo"}
	testing.expect(t, !proto.sess_allows(inter_merged, req_99_foo), "id 99 with name foo denied")

	// Session id 54 with wrong name MUST NOT be allowed
	req_54_other := proto.Guest_Req{cls = .Act, session_id = 54, session_name = "other"}
	testing.expect(t, !proto.sess_allows(inter_merged, req_54_other), "id 54 with name other denied")

	// Session id 54 with name foo IS allowed
	req_54_foo := proto.Guest_Req{cls = .Act, session_id = 54, session_name = "foo"}
	testing.expect(t, proto.sess_allows(inter_merged, req_54_foo), "id 54 with name foo allowed")
	free_all(context.temp_allocator)
}

@(test)
test_G_L3_intersect_property :: proc(t: ^testing.T) {
	gks := [?]proto.Guest_Kind{.Local, .Remote}

	// Test configurations for expiry
	exp_configs := [?]proto.Expiry_Field{
		{use_limit = .Missing},
		{use_limit = .Once},
		{use_limit = .Instance},
		{use_limit = .Unlimited, duration = 2 * time.Hour},
		{use_limit = .Unlimited, duration = 1 * time.Hour},
		{use_limit = .Unlimited, local_only = true},
		{use_limit = .Once, duration = 2 * time.Hour},
		{use_limit = .Instance, duration = 1 * time.Hour},
	}

	// Test configurations for sessions
	target_54 := proto.Session_Target{id = 54, name = ""}
	target_build := proto.Session_Target{id = 0, name = "build"}
	target_54_build := proto.Session_Target{id = 54, name = "build"}
	target_99 := proto.Session_Target{id = 99, name = ""}
	target_foo := proto.Session_Target{id = 0, name = "foo"}

	sess_configs := [?]proto.Sessions_Field{
		{kind = .Missing},
		{kind = .Own},
		{kind = .Any},
		{kind = .List, targets = []proto.Session_Target{target_54}},
		{kind = .List, targets = []proto.Session_Target{target_build}},
		{kind = .List, targets = []proto.Session_Target{target_54_build}},
		{kind = .List, targets = []proto.Session_Target{target_99, target_foo}},
	}

	requests := [?]proto.Guest_Req{
		{cls = .Act, target_own = true, session_id = 54, session_name = "build", now = 30 * time.Minute, use = .First},
		{cls = .Act, target_own = false, session_id = 54, session_name = "build", now = 90 * time.Minute, use = .Subsequent},
		{cls = .Act, target_own = true, session_id = 99, session_name = "foo", now = 3 * time.Hour, use = .Next_Instance},
		{cls = .Act, target_own = false, session_id = 99, session_name = "other", now = 30 * time.Minute, use = .First},
		{cls = .Act, target_own = true, session_id = 0, session_name = "build", now = 30 * time.Minute, use = .First},
		{cls = .Act, target_own = false, session_id = 54, session_name = "", now = 30 * time.Minute, use = .First},
	}

	for gk in gks {
		for exp_p in exp_configs {
			for exp_c in exp_configs {
				for sess_p in sess_configs {
					for sess_c in sess_configs {
						parent, child: proto.Contract
						parent.act = {
							omitted = (sess_p.kind == .Missing || exp_p.use_limit == .Missing),
							rule = {sessions = sess_p, expiry = exp_p},
						}
						child.act = {
							omitted = (sess_c.kind == .Missing || exp_c.use_limit == .Missing),
							rule = {sessions = sess_c, expiry = exp_c},
						}

						inter := proto.contract_intersect(parent, child, gk, context.temp_allocator)

						for req in requests {
							allow_p := proto.contract_allows(parent, req, gk)
							allow_c := proto.contract_allows(child, req, gk)
							allow_i := proto.contract_allows(inter, req, gk)

							// G-L3: allow(irisan) == allow(induk) && allow(anak)
							testing.expectf(
								t,
								allow_i == (allow_p && allow_c),
								"G-L3 equality failed: gk=%v, p_sess=%v p_exp=%v, c_sess=%v c_exp=%v, req=%v: inter=%v vs (p=%v && c=%v)",
								gk, sess_p.kind, exp_p, sess_c.kind, exp_c, req,
								allow_i, allow_p, allow_c,
							)
							// G-L3: allow(irisan) <= allow(induk)
							testing.expect(t, !allow_i || allow_p, "G-L3 subset of parent violated")
						}
						free_all(context.temp_allocator)
					}
				}
			}
		}
	}
}
