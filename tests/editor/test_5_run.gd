@tool
extends "../support/editor_case.gd"

const GAME := """extends Node2D

signal scored
var presses := 0
var typed := ""

func _ready() -> void:
	print("game ready")
	push_warning("careful")

func _process(_delta: float) -> void:
	if Input.is_action_just_pressed("fire"):
		presses += 1
		print("fired ", presses)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		typed = str(event.position)

func explode() -> int:
	var nothing: Node = null
	nothing.queue_free()
	return 1

func add(a: int, b: int) -> int:
	return a + b
"""


func test_play_observe_and_control() -> void:
	await run("set_input_action", {"name": "fire", "events": ["key:F"]})
	await run("write_file", {"path": "res://g/game.gd", "content": GAME})
	await run("create_scene", {"path": "res://g/game.tscn", "root_type": "Node2D", "root_name": "Game", "children": [{"type": "Label", "name": "Score", "properties": {"text": "zero"}}]})
	await run("attach_script", {"node": ".", "path": "res://g/game.gd"})
	await fails("run_project", {}, "main scene")
	await run("set_project_settings", {"settings": {"application/run/main_scene": "res://g/game.tscn"}})
	var started := await run("run_project", {"wait_seconds": 1})
	contains(started.content, "The game is running")
	contains(started.content, "game ready")
	contains(started.content, "WARNING: careful")
	eq(plugin.registry.tools.run_project.handler.get_object()._run_arguments_field().text, "", "run arguments are restored")
	lacks(text("res://project.godot"), "ignore-error-breaks")

	await run("send_game_input", {"steps": [{"action": "fire", "duration": 0.1}, {"wait": 0.1}, {"key": "F"}, {"click": [30, 40]}]})
	var state: String = (await run("inspect_game", {"node": ".", "properties": ["presses", "typed", "position:x"]})).content
	contains(state, "\"presses\":2")
	contains(state, "(30.0, 40.0)")
	contains((await run("inspect_game", {"tree": true})).content, "Score (Label)")
	contains((await run("modify_game", {"node": ".", "set": {"position": [5, 5]}, "expression": "add(2, 3)"})).content, "\"result\":5")
	contains((await run("inspect_game", {"node": "Score"})).content, "zero")
	await fails("send_game_input", {"steps": [{"action": "warp"}]}, "Unknown input action")
	await fails("inspect_game", {"node": "Missing", "properties": ["x"]}, "No node")

	# A runtime error is reported, and the game keeps running.
	await try_run("modify_game", {"node": ".", "expression": "explode()"})
	var output: String = (await run("get_game_output", {"wait_seconds": 0.3, "errors_only": true})).content
	contains(output, "res://g/game.gd:22")
	ok(plugin.context.bridge.connected)
	await run("stop_project")
	ok(not EditorInterface.is_playing_scene())
	await fails("inspect_game", {}, "not running")


func test_game_that_quits_or_fails() -> void:
	await run("write_file", {"path": "res://g/quit.gd", "content": "extends Node\nfunc _ready():\n\tprint(\"bye\")\n\tget_tree().quit()\n"})
	await run("create_scene", {"path": "res://g/quit.tscn", "root_type": "Node"})
	await run("attach_script", {"node": ".", "path": "res://g/quit.gd"})
	var result := await run("run_project", {"scene": "res://g/quit.tscn", "wait_seconds": 5})
	contains(result.content, "not running")
	contains(result.content, "bye")
	await fails("run_project", {"scene": "res://g/none.tscn"}, "does not exist")


func test_player_lands_on_painted_tiles() -> void:
	await run("create_image", {"path": "res://g/ground.png", "rows": ["#"], "palette": {"#": "brown"}, "pixel_size": 32})
	await run("create_tileset", {"path": "res://g/ground.tres", "tile_size": [32, 32], "sources": [{"texture": "res://g/ground.png", "solid": true}]})
	await run("write_file", {"path": "res://g/faller.gd", "content": "extends CharacterBody2D\nfunc _physics_process(delta: float) -> void:\n\tvelocity += get_gravity() * delta\n\tmove_and_slide()\n"})
	await run("create_scene", {"path": "res://g/fall.tscn", "root_type": "Node2D", "children": [
		{"type": "TileMapLayer", "name": "Map", "properties": {"tile_set": "res://g/ground.tres"}},
		{"type": "CharacterBody2D", "name": "Faller", "script": "res://g/faller.gd", "properties": {"position": [48, 0]}, "children": [
			{"type": "CollisionShape2D", "name": "Shape", "properties": {"shape": {"type": "RectangleShape2D", "size": [20, 20]}}}]}]})
	await run("set_tilemap_cells", {"node": "Map", "origin": [0, 3], "rows": ["####"], "legend": {"#": {"source": 0, "atlas": [0, 0]}}})
	await run("run_project", {"scene": "res://g/fall.tscn", "wait_seconds": 1.5})
	var state: Dictionary = JSON.parse_string((await run("inspect_game", {"node": "Faller", "properties": ["position"]})).content)
	ok(absf(state.properties.position[1] - 86.0) < 1.0, "rests on the tiles: %s" % str(state.properties.position))
	await run("stop_project")


func test_editor_script() -> void:
	contains((await run("run_editor_script", {"code": "print(\"hey\")\nreturn 6 * 7"})).content, "hey\nReturned: 42")
	await fails("run_editor_script", {"code": "var x = "}, "does not compile")
	await fails("run_editor_script", {"code": "var n: Node = null\nn.free()\n"}, "n.free()")
	await run("run_editor_script", {"code": "func run():\n\tawait Engine.get_main_loop().process_frame\n\treturn EditorInterface.get_editor_scale()\n"})
	await fails("run_editor_script", {"code": "func(x): print(x)"}, "Standalone lambdas")
	await fails("run_editor_script", {"code": "print(\"hey\")\nawait Node.new().tree_entered", "timeout_seconds": 1}, "still waiting after 1 seconds")
	await fails("run_editor_script", {"code": "await Engine.get_main_loop().process_frame\nvar n = null\nn.foo()"}, "n.foo()")
	await run("create_scene", {"path": "res://g/es.tscn", "root_type": "Node2D"})
	contains((await run("run_editor_script", {"code": "return root.name"})).content, "Es")


func test_commands() -> void:
	if OS.get_name() == "Windows":
		ok(true)
		return
	var result := await run("run_command", {"program": "ls", "arguments": ["project.godot"]})
	contains(result.content, "project.godot")
	contains((await run("run_command", {"program": "echo", "arguments": ["$HOME; `id`"]})).content, "$HOME; `id`", )
	await fails("run_command", {"program": "false"}, "Exit code 1")
	contains((await run("run_command", {"program": "printf", "arguments": ["\\033[90m\\033[1mgrey\\033[0m ok"]})).content, "\ngrey ok")
	await fails("run_command", {"program": "sleep", "arguments": ["30"], "timeout_seconds": 1}, "Timed out")


func test_failed_export_report() -> void:
	var text: String = load("res://addons/godot_agent/tools/run_tools.gd")._clean_export_log("Exit code 1.\n[  16% ] scan | x\n[ DONE ] scan\nERROR: If this project does not use C#, use a non-C# editor build to export the project.\n")
	lacks(text, "scan")
	contains(text, "Exit code 1.\nERROR")
	contains(text, "standard edition of Godot")


func test_export_leaves_the_agent_out() -> void:
	await run("set_export_preset", {"name": "Pack", "platform": "Linux"})
	contains((await run("get_export_presets")).content, "Pack (Linux)")
	contains((await run("export_project", {"preset": "Pack", "path": "res://build/game.zip"})).content, "Exported")
	var zip := ZIPReader.new()
	eq(zip.open("res://build/game.zip"), OK)
	var files := zip.get_files()
	ok(Array(files).any(func(f): return f.contains("game.tscn") or f.contains("game.gd")), "the game is there")
	ok(not Array(files).any(func(f): return f.contains("godot_agent")), "the agent is not: %s" % str(Array(files).filter(func(f): return f.contains("godot_agent"))))
	lacks(zip.read_file("project.binary").get_string_from_ascii(), "GodotAgentRuntime")
	for f in files:
		if f.ends_with("project.binary"):
			lacks(_printable(zip.read_file(f)), "GodotAgentRuntime")
	contains(text("res://project.godot"), "GodotAgentRuntime")
	zip.close()
	await fails("export_project", {"preset": "Nope", "path": "res://build/x.zip"}, "no preset")


func _printable(bytes: PackedByteArray) -> String:
	var out := PackedByteArray()
	for b in bytes:
		out.append(b if b >= 32 and b < 127 else 46)
	return out.get_string_from_ascii()
