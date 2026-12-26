package term

// Command Center → app actions bridge.

app_apply_command_center_result :: proc(app: ^Term_App, res: Command_Center_Result) {
	if app == nil do return
	switch res.outcome {
	case .None:       return
	case .Run_Action: app_execute_action(app, res.action)
	}
	app_mark_chrome_dirty(app)
}
