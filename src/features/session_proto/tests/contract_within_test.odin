package feature_session_proto_tests

import "core:math/rand"
import "core:testing"
import "core:time"
import proto ".."

@(test)
test_contract_within_explicit :: proc(t: ^testing.T) {
	// 1. Any does not fit in List; List{1} fits in Any
	t1 := [1]proto.Session_Target{{id = 1, name = ""}}
	sf_any := proto.Sessions_Field{any = true}
	sf_list := proto.Sessions_Field{targets = t1[:]}
	testing.expect(t, !proto.sess_within(sf_any, sf_list), "Any not within List")
	testing.expect(t, proto.sess_within(sf_list, sf_any), "List{1} within Any")

	// 2. Once fits in Unlimited, but not vice versa
	exp_once := proto.Expiry_Field{use_limit = .Once}
	exp_unlim := proto.Expiry_Field{use_limit = .Unlimited}
	testing.expect(t, proto.exp_within(exp_once, exp_unlim, .Local), "Once within Unlimited")
	testing.expect(t, !proto.exp_within(exp_unlim, exp_once, .Local), "Unlimited not within Once")

	// 3. Duration 5s fits in 10s; 0 (unlimited) does not fit in 10s
	exp_5s := proto.Expiry_Field{use_limit = .Unlimited, duration = 5 * time.Second}
	exp_10s := proto.Expiry_Field{use_limit = .Unlimited, duration = 10 * time.Second}
	exp_0s := proto.Expiry_Field{use_limit = .Unlimited, duration = 0}
	testing.expect(t, proto.exp_within(exp_5s, exp_10s, .Local), "5s within 10s")
	testing.expect(t, !proto.exp_within(exp_0s, exp_10s, .Local), "0s not within 10s")
	testing.expect(t, !proto.exp_within(exp_10s, exp_5s, .Local), "10s not within 5s")

	// 4. The second list grants only its own target, never a non-owned one
	sf_owned := proto.Sessions_Field{owned_targets = t1[:]}
	testing.expect(t, !proto.sess_within(sf_list, sf_owned), "List not within owned-only target")
	testing.expect(t, proto.sess_within(sf_owned, proto.Sessions_Field{own = true}), "owned-only target within Own")
}

@(private = "file")
_gen_rand_expiry :: proc() -> proto.Expiry_Field {
	ul_choices := [3]proto.Use_Limit{.Once, .Instance, .Unlimited}
	dur_choices := [4]time.Duration{0, 1 * time.Second, 5 * time.Second, 60 * time.Second}
	ul := ul_choices[rand.int_max(len(ul_choices))]
	dur := dur_choices[rand.int_max(len(dur_choices))]
	loc := rand.choice([]bool{false, true})
	return {use_limit = ul, duration = dur, local_only = loc}
}

@(private = "file")
_gen_rand_sess_entry :: proc(targets_pool: []proto.Session_Target) -> proto.Entry(proto.Sess_Rule) {
	if rand.choice([]bool{false, true}) do return {omitted = true}
	cnt := 1 + rand.int_max(len(targets_pool))
	t_slice := targets_pool[:cnt]
	sf: proto.Sessions_Field
	switch rand.int_max(6) {
	case 0: sf = {any = true}
	case 1: sf = {own = true}
	case 2: sf = {targets = t_slice}
	case 3: sf = {owned_targets = t_slice}
	case 4: sf = {own = true, targets = t_slice}
	case 5: sf = {own = true, owned_targets = t_slice}
	}
	return {rule = {sessions = sf, expiry = _gen_rand_expiry()}}
}

@(private = "file")
_gen_rand_contract :: proc(targets_pool: []proto.Session_Target) -> proto.Contract {
	c: proto.Contract
	if rand.choice([]bool{false, true}) {
		c.spawn = {omitted = true}
	} else {
		c.spawn = {
			omitted = false,
			rule = {
				max = {present = rand.choice([]bool{false, true}), limit = u32(1 + rand.int_max(10))},
				expiry = _gen_rand_expiry(),
			},
		}
	}
	c.observe = _gen_rand_sess_entry(targets_pool)
	c.act = _gen_rand_sess_entry(targets_pool)
	c.kill = _gen_rand_sess_entry(targets_pool)
	c.shape = _gen_rand_sess_entry(targets_pool)
	c.message = _gen_rand_sess_entry(targets_pool)
	return c
}

@(test)
test_contract_within_laws :: proc(t: ^testing.T) {
	state := rand.create(0x1337_c0de)
	context.random_generator = rand.default_random_generator(&state)
	targets_pool := [3]proto.Session_Target{
		{id = 1, name = "s1"},
		{id = 2, name = "s2"},
		{id = 0, name = "worker"},
	}

	premises := 0
	for _ in 0 ..< 220 {
		a := _gen_rand_contract(targets_pool[:])
		b := _gen_rand_contract(targets_pool[:])

		testing.expect(t, proto.contract_within(a, a, .Local), "Reflexivity: within(a, a)")

		inter := proto.contract_intersect(a, b, .Local, context.temp_allocator)
		testing.expect(t, proto.contract_within(inter, a, .Local), "G-L3: within(inter(a,b), a)")
		testing.expect(t, proto.contract_within(inter, b, .Local), "G-L3: within(inter(a,b), b)")

		c := _gen_rand_contract(targets_pool[:])
		inter_bc := proto.contract_intersect(b, c, .Local, context.temp_allocator)
		inter_all := proto.contract_intersect(a, inter_bc, .Local, context.temp_allocator)
		_check_transitive(t, a, b, c, &premises)
		_check_transitive(t, inter_all, inter_bc, c, &premises)
		_check_transitive(t, inter_all, a, b, &premises)
	}
	testing.expect(t, premises >= 100, "transitivity premise exercised often enough")
}

@(private = "file")
_check_transitive :: proc(t: ^testing.T, x, y, z: proto.Contract, premises: ^int) {
	if proto.contract_within(x, y, .Local) && proto.contract_within(y, z, .Local) {
		premises^ += 1
		testing.expect(t, proto.contract_within(x, z, .Local), "Transitivity: within(x,y) and within(y,z) => within(x,z)")
	}
}

@(test)
test_contract_within_own_semantics :: proc(t: ^testing.T) {
	t1 := [1]proto.Session_Target{{id = 1}}
	own := proto.Sessions_Field{own = true}
	any := proto.Sessions_Field{any = true}
	list_owned := proto.Sessions_Field{owned_targets = t1[:]}
	list := proto.Sessions_Field{targets = t1[:]}
	own_list := proto.Sessions_Field{own = true, targets = t1[:]}
	testing.expect(t, proto.sess_within(own, own), "Own within Own")
	testing.expect(t, !proto.sess_within(any, own), "Any not within Own")
	testing.expect(t, !proto.sess_within(list, own), "List not within Own")
	testing.expect(t, proto.sess_within(list_owned, own), "owned-only List within Own")
	testing.expect(t, proto.sess_within(list_owned, list), "owned-only List within plain List")
	testing.expect(t, !proto.sess_within(own, list), "Own not within List")
	testing.expect(t, !proto.sess_within(own_list, own), "Own+targets not within Own")
	testing.expect(t, !proto.sess_within(own_list, list), "Own+targets not within List")
	testing.expect(t, proto.sess_within(own_list, any), "Own+targets within Any")
	testing.expect(t, proto.sess_within({}, any), "SessEmpty within anything")
	testing.expect(t, !proto.sess_within(any, {}), "Any not within SessEmpty")
}

@(test)
test_contract_within_class_and_guests :: proc(t: ^testing.T) {
	ex := proto.Expiry_Field{use_limit = .Unlimited}
	full := _only_spawn({present = true, limit = 5}, ex)
	none := _only_spawn({}, ex)
	none.spawn.omitted = true
	small := full
	small.spawn.rule.max.limit = 3
	testing.expect(t, proto.contract_within(none, full, .Local), "omitted inner within anything")
	testing.expect(t, !proto.contract_within(full, none, .Local), "granted inner not within omitted outer")
	testing.expect(t, proto.contract_within(small, full, .Local), "max 3 within max 5")
	testing.expect(t, !proto.contract_within(full, small, .Local), "max 5 not within max 3")
	missing := _only_spawn({present = true, limit = 1}, {})
	testing.expect(t, !proto.contract_within(missing, full, .Local), "Missing use_limit is invalid")

	g1 := [1]string{"a"}
	g2 := [2]string{"a", "b"}
	with_g1, with_g2 := none, none
	with_g1.guests = g1[:]
	with_g2.guests = g2[:]
	testing.expect(t, proto.contract_within(with_g1, with_g2, .Local), "guests subset")
	testing.expect(t, !proto.contract_within(with_g2, with_g1, .Local), "guests superset")
	testing.expect(t, proto.contract_within(with_g2, none, .Local), "outer without guests allows any")
}

@(private = "file")
_only_spawn :: proc(m: proto.Max_Field, ex: proto.Expiry_Field) -> proto.Contract {
	return {
		spawn   = {rule = {max = m, expiry = ex}},
		observe = {omitted = true},
		act     = {omitted = true},
		kill    = {omitted = true},
		shape   = {omitted = true},
		message = {omitted = true},
	}
}
