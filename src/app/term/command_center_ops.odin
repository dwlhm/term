package term

// Command Center → app actions bridge.

import chrome_render "../../../packages/composer/cmd"

app_apply_command_center_result :: proc(app: ^Term_App, res: Command_Center_Result) {
	if app == nil do return
	switch res.outcome {
	case .None:       return
	case .Run_Action: app_execute_action(app, res.action)
	}
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}
