extends SceneTree
## godot --headless -s tests/run_unit.gd


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var failed: int = await load("res://tests/support/test_case.gd").run_directory("res://tests/unit", root)
	quit(1 if failed > 0 else 0)
