package feature_session_core_tests

// Law D6: Remote connections take at most core.CORE_MAX_REMOTE of the core's
// slots, whatever their principals, so linked peers never take the room local
// clients need. The NARROW that would turn one more connection Remote fails
// Busy; the connection keeps what it had, and a slot freed by a Remote that
// left can be taken again.

import "core:testing"
import "core:time"
import proto "../../../../packages/session_wire"
import core ".."

@(private = "file")
_PEERS := [2]string{"peer:a", "peer:b"}

@(test)
test_D6_remote_connections_leave_room_for_local :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	remotes: [core.CORE_MAX_REMOTE]Cli
	opened := 0
	defer for i in 0 ..< opened do cli_close(&remotes[i])
	for i in 0 ..< core.CORE_MAX_REMOTE {
		if !testing.expectf(t, cli_conn(&remotes[i]), "remote %d connects", i) do return
		opened += 1
		code, reason := _narrow_remote(&remotes[i], proto.contract_nothing(), _PEERS[i % len(_PEERS)], true)
		if !testing.expectf(t, code == {}, "remote %d narrows: %v %s", i, code, reason) do return
	}

	extra: Cli
	if !testing.expect(t, cli_conn(&extra), "one more connection still joins") do return
	defer cli_close(&extra)
	code, reason := _narrow_remote(&extra, proto.contract_nothing(), _PEERS[0], true)
	testing.expect_value(t, code, proto.Fail_Code.Busy)
	testing.expect_value(t, reason, core.CORE_REMOTE_BUSY_REASON)

	local: Cli
	if !testing.expect(t, cli_conn(&local), "a local client connects") do return
	defer cli_close(&local)
	cli_send(&local, proto.MSG_LIST)
	f, ok := cli_answer(&local, proto.MSG_SESSIONS, 3000)
	testing.expect(t, ok && f.kind == proto.MSG_SESSIONS, "and is served")

	cli_close(&remotes[opened - 1])
	opened -= 1
	deadline := time.tick_now()._nsec + 3 * i64(time.Second)
	for {
		code, _ = _narrow_remote(&extra, proto.contract_nothing(), _PEERS[1], true)
		if code == {} || time.tick_now()._nsec > deadline do break
		time.sleep(20 * time.Millisecond)
	}
	testing.expect_value(t, code, proto.Fail_Code{})
}
