@tool
extends EditorPlugin


func _enter_tree() -> void:
	if OS.get_environment("AGENT_RUN_TESTS") != "":
		_run.call_deferred()


func _run() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	for i in 30:
		await get_tree().process_frame
	while fs.is_scanning():
		await get_tree().process_frame
	var script: GDScript = load("res://tests/support/test_case.gd")
	var failed: int = await script.run_directory("res://tests/" + OS.get_environment("AGENT_RUN_TESTS"), get_tree().root)
	print("AGENT_TESTS_EXIT=%d" % (1 if failed > 0 else 0))
	get_tree().quit(1 if failed > 0 else 0)
