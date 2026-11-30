package feature_session_proto

session_state_name :: proc(s: Session_State) -> string {
	switch s {
	case .Prompt:  return "prompt"
	case .Running: return "running"
	case .Blocked: return "blocked"
	case .Exit:    return "exit"
	case .Idle:    return "idle"
	}
	return "prompt"
}

state_source_name :: proc(s: State_Source) -> string {
	switch s {
	case .Pgrp:    return "pgrp"
	case .Osc133:  return "osc133"
	case .Osc7501: return "osc7501"
	case .Exit:    return "exit"
	}
	return "pgrp"
}

finish_status_name :: proc(s: Finish_Status) -> string {
	switch s {
	case .None:  return "none"
	case .Ok:    return "ok"
	case .Error: return "error"
	}
	return "none"
}
