@tool
extends "../support/editor_case.gd"


func test_write_read_edit_script() -> void:
	var made := await run("write_file", {"path": "res://f/hero.gd", "content": "class_name Hero\nextends Node2D\n\n@export var speed := 100.0\n\nfunc _ready() -> void:\n\tprint(speed)\n"})
	contains(made.content, "No script errors")
	contains((await run("read_file", {"path": "f/hero.gd"})).content, "4\t@export var speed := 100.0")
	contains((await run("read_file", {"path": "f/hero.gd", "offset": 2, "limit": 1})).content, "2\textends Node2D")
	await run("edit_file", {"path": "res://f/hero.gd", "old_text": "100.0", "new_text": "250.0"})
	contains(text("res://f/hero.gd"), "250.0")
	eq(load("res://f/hero.gd").get_property_default_value("speed"), 250.0, "the cached script is refreshed")
	contains((await run("get_class_docs", {"class": "Hero"})).content, "var speed: float")


func test_script_errors_are_reported() -> void:
	var result := await run("write_file", {"path": "res://f/broken.gd", "content": "extends Node\n\nfunc _ready():\n\tvar x: int = \"text\"\n\tfoo()\n"})
	contains(result.content, "Problems found")
	contains(result.content, "line 4")
	contains((await run("check_project")).content, "broken.gd")
	result = await run("write_file", {"path": "res://f/broken.gd", "content": "extends Node\n"})
	contains(result.content, "No script errors")
	lacks((await run("check_project")).content, "broken.gd")


func test_protected_and_missing_files() -> void:
	await fails("write_file", {"path": "res://project.godot", "content": "x"}, "set_project_settings")
	await fails("write_file", {"path": "../x", "content": "x"}, "outside")
	await fails("write_file", {"path": "res://a.png", "content": "x"}, "create_image")
	await fails("delete_file", {"path": "res://addons/godot_agent"}, "agent's own")
	await fails("read_file", {"path": "res://nothing.gd"}, "does not exist")
	await fails("edit_file", {"path": "res://f/hero.gd", "old_text": "missing text", "new_text": "x"}, "not found")


func test_search_and_list() -> void:
	await run("write_file", {"path": "res://f/data.json", "content": "{\"needle_here\": 1}"})
	contains((await run("search_files", {"query": "NEEDLE_"})).content, "res://f/data.json:1:")
	contains((await run("search_files", {"query": "needle_\\w+", "regex": true, "pattern": "*.json"})).content, "data.json")
	contains((await run("search_files", {"query": "needle_", "path": "res://f", "pattern": "*.gd"})).content, "No matches")
	var listed: String = (await run("list_files", {"pattern": "*.json"})).content
	contains(listed, "res://f/data.json")
	lacks((await run("list_files")).content, "godot_agent")


func test_move_updates_references() -> void:
	# The tool also updates this file, and the editor would then reload the running test.
	# So no path below may appear here in full.
	var m := "res://m"
	await run("write_file", {"path": m + "/part.gd", "content": "extends Node\n"})
	await run("write_file", {"path": m + "/part.gd2.txt", "content": m + "/part.gd2.txt"})
	await run("write_file", {"path": m + "/user.gd", "content": "extends Node\nconst P = preload(\"%s/part.gd\")\n" % m})
	await run("create_scene", {"path": m + "/s.tscn", "root_type": "Node", "children": [{"type": "Node", "name": "A", "script": m + "/part.gd"}]})
	await run("set_autoload", {"name": "PartLoader", "path": m + "/part.gd"})
	var moved := await run("move_file", {"from": m + "/part.gd", "to": "res://n/piece.gd"})
	contains(moved.content, m + "/user.gd")
	contains(text(m + "/user.gd"), "res://n/piece.gd")
	contains(text(m + "/s.tscn"), "res://n/piece.gd")
	eq(text(m + "/part.gd2.txt"), m + "/part.gd2.txt", "longer names are not touched")
	contains(str(ProjectSettings.get_setting("autoload/PartLoader")), "res://n/piece.gd")
	contains((await run("check_project")).content, "No main scene")
	await run("set_autoload", {"name": "PartLoader", "remove": true})
	await run("move_file", {"from": m, "to": "res://moved"})
	ok(FileAccess.file_exists("res://moved/user.gd") and not DirAccess.dir_exists_absolute(m))
	ok(load("res://moved/s.tscn").instantiate().get_node("A").get_script() != null)


func test_delete_reports_users() -> void:
	await run("write_file", {"path": "res://d/lib.gd", "content": "extends Node\n"})
	await run("write_file", {"path": "res://d/use.gd", "content": "extends Node\nconst L = preload(\"res://d/lib.gd\")\n"})
	contains((await run("delete_file", {"path": "res://d/lib.gd"})).content, "res://d/use.gd")
	ok(not FileAccess.file_exists("res://d/lib.gd.uid"))
	await run("delete_file", {"path": "res://d"})
	ok(not DirAccess.dir_exists_absolute("res://d"))


func test_shader_errors() -> void:
	var good := await run("write_file", {"path": "res://f/ok.gdshader", "content": "shader_type canvas_item;\nvoid fragment() { COLOR = vec4(1.0); }\n"})
	lacks(good.content, "Problems")
