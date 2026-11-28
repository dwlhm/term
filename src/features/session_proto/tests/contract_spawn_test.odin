package feature_session_proto_tests

import "core:testing"
import "core:time"
import proto ".."

@(private = "file")
spawn_maxes := [?]proto.Max_Field{
	{present = false},
	{present = true, limit = 0},
	{present = true, limit = 1},
	{present = true, limit = 3},
	{present = true, limit = 5},
}

@(private = "file")
spawn_exps := [?]proto.Expiry_Field{
	{use_limit = .Missing},
	{use_limit = .Once},
	{use_limit = .Instance},
	{use_limit = .Unlimited, duration = 2 * time.Hour},
	{use_limit = .Unlimited, duration = 1 * time.Hour},
	{use_limit = .Unlimited, local_only = true},
	{use_limit = .Once, duration = 2 * time.Hour},
	{use_limit = .Instance, duration = 1 * time.Hour},
}

@(private = "file")
spawn_useds := [?]u32{0, 1, 2, 4}

@(private = "file")
spawn_nows := [?]time.Duration{30 * time.Minute, 90 * time.Minute, 3 * time.Hour}

@(private = "file")
spawn_uses := [?]proto.Use_Req{.First, .Subsequent, .Next_Instance}

@(private = "file")
spawn_contract :: proc(max: proto.Max_Field, exp: proto.Expiry_Field) -> proto.Contract {
	c: proto.Contract
	c.spawn = {
		omitted = !max.present || exp.use_limit == .Missing,
		rule = {max = max, expiry = exp},
	}
	return c
}

@(private = "file")
spawn_configs :: proc() -> (cfgs: [len(spawn_maxes) * len(spawn_exps)]proto.Contract) {
	i := 0
	for max in spawn_maxes {
		for exp in spawn_exps {
			cfgs[i] = spawn_contract(max, exp)
			i += 1
		}
	}
	return
}

@(private = "file")
spawn_requests :: proc() -> (reqs: [len(spawn_useds) * len(spawn_nows) * len(spawn_uses)]proto.Guest_Req) {
	i := 0
	for used in spawn_useds {
		for now in spawn_nows {
			for use in spawn_uses {
				reqs[i] = {cls = .Spawn, used = used, now = now, use = use}
				i += 1
			}
		}
	}
	return
}

@(private = "file")
check_spawn_pair :: proc(t: ^testing.T, gk: proto.Guest_Kind, parent, child: proto.Contract) {
	inter := proto.contract_intersect(parent, child, gk, context.temp_allocator)
	for req in spawn_requests() {
		allow_p := proto.contract_allows(parent, req, gk)
		allow_c := proto.contract_allows(child, req, gk)
		allow_i := proto.contract_allows(inter, req, gk)

		testing.expectf(
			t,
			allow_i == (allow_p && allow_c),
			"G-L3 spawn equality failed: gk=%v, p_rule=%v, c_rule=%v, req=%v: inter=%v vs (p=%v && c=%v)",
			gk, parent.spawn.rule, child.spawn.rule, req, allow_i, allow_p, allow_c,
		)
		testing.expectf(
			t,
			!allow_i || allow_p,
			"G-L3 spawn subset of parent violated: gk=%v, p_rule=%v, c_rule=%v, req=%v: inter=%v p=%v",
			gk, parent.spawn.rule, child.spawn.rule, req, allow_i, allow_p,
		)
	}
	free_all(context.temp_allocator)
}

@(test)
test_G_L3_spawn_intersect_property :: proc(t: ^testing.T) {
	gks := [?]proto.Guest_Kind{.Local, .Remote}
	cfgs := spawn_configs()
	for gk in gks {
		for parent in cfgs {
			for child in cfgs {
				check_spawn_pair(t, gk, parent, child)
			}
		}
	}
}
