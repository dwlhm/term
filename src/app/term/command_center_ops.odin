package term

// Command Center → app actions bridge.

import chrome_render "../../../packages/composer/chrome_gpu"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"

app_command_center_sources :: proc(app: ^Term_App) -> Command_Center_Sources {
	if app == nil do return {}
	return {tabs = &app.tabs_mgr, sessions = &app.session_reg, mux = &app.mux}
}

app_apply_command_center_result :: proc(app: ^Term_App, res: Command_Center_Result) {
	if app == nil do return
	switch res.outcome {
	case .None:           return
	case .Run_Action:     app_execute_action(app, res.action)
	case .Select_Tab:     app_select_tab(app, res.tab_index)
	case .Attach_Session:
		peer := res.session_peer
		_ = app_attach_background_session(app, res.session_id, sess_feat.registry_text(&peer))
	case .Kill_Session:
		// Only this machine's sessions are offered for kill (command_center_handle_key).
		_ = client_feat.client_kill(&app.clients.local, res.session_id)
		_ = sess_feat.session_registry_remove(&app.session_reg, res.session_id, "")
		command_center_refresh(&app.cmd_center, app_command_center_sources(app))
	}
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}
