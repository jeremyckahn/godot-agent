extends "../support/test_case.gd"
## Tool logic that needs no editor.

const Registry := preload("res://addons/godot_agent/tools/tool_registry.gd")
const Context := preload("res://addons/godot_agent/tools/tool_context.gd")
const FileTools := preload("res://addons/godot_agent/tools/file_tools.gd")
const AssetTools := preload("res://addons/godot_agent/tools/asset_tools.gd")
const ProjectTools := preload("res://addons/godot_agent/tools/project_tools.gd")
const RunTools := preload("res://addons/godot_agent/tools/run_tools.gd")
const SceneTools := preload("res://addons/godot_agent/tools/scene_tools.gd")


func test_all_definitions_are_valid_schemas() -> void:
	var registry := Registry.new()
	var ctx := Context.new()
	for script in [FileTools, ProjectTools, SceneTools, AssetTools, RunTools]:
		script.new(ctx).register(registry)
	ok(registry.tools.size() >= 45, "%d tools" % registry.tools.size())
	for tool in registry.tools.values():
		ok(RegEx.create_from_string("^[a-z][a-z0-9_]{0,63}$").search(tool.name) != null, tool.name)
		ok(tool.description.length() > 10, tool.name)
		ok(tool.category in ["read", "edit", "run", "execute"], tool.name)
		for key in tool.parameters.properties:
			ok(tool.parameters.properties[key].get("type") in ["string", "integer", "number", "boolean", "object", "array"], "%s.%s" % [tool.name, key])
			if tool.parameters.properties[key].type == "array":
				ok(tool.parameters.properties[key].has("items"), "%s.%s needs items" % [tool.name, key])
	var full: int = JSON.stringify(registry.definitions()).length()
	var core: int = JSON.stringify(registry.definitions(true)).length()
	ok(full < 32000, "definitions take %d characters" % full)
	ok(core < 18000 and core < full, "the compact set takes %d characters" % core)


func test_coercion() -> void:
	var c := func(value, schema): return Registry.coerce(value, schema)
	eq(c.call("5", {"type": "integer"}).value, 5)
	eq(c.call(5.0, {"type": "integer"}).value, 5)
	eq(c.call(5.0, {"type": "string"}).value, "5")
	eq(c.call({"a": 1.0}, {"type": "string"}).value, "{\n\t\"a\": 1\n}")
	eq(c.call("{\"a\": 1}", {"type": "object"}).value, {"a": 1.0})
	eq(c.call("a", {"type": "array", "items": {"type": "string"}}).value, ["a"])
	eq(c.call("[\"a\"]", {"type": "array", "items": {"type": "string"}}).value, ["a"])
	eq(c.call("TRUE", {"type": "boolean"}).value, true)
	ok(c.call("x", {"type": "number"}).error != "")
	ok(c.call("x", {"type": "string", "enum": ["a"]}).error != "")


func test_path_sandbox() -> void:
	var ctx := Context.new()
	for pair in [["player.gd", "res://player.gd"], ["./a/b.gd", "res://a/b.gd"], ["res://a/../b.gd", "res://b.gd"], ["", "res://"], ["res://", "res://"],
			[ProjectSettings.globalize_path("res://x/y.gd"), "res://x/y.gd"], ["user://s.json", "user://s.json"]]:
		var result := ctx.resolve_path(pair[0])
		eq([result.path, result.error], [pair[1], ""], pair[0])
	for bad in ["../secret", "res://../secret", "/etc/passwd", "res://a/../../x", "http://x/y", "C:/Windows/x"]:
		ok(ctx.resolve_path(bad).error != "", bad)
	for protected in ["res://project.godot", "res://.godot/x", "res://.GIT/config", "res://addons/godot_agent/plugin.gd", "res://Addons/Godot_Agent/x", "res://", "res://addons"]:
		ok(ctx.resolve_path(protected, true).error != "", protected)
	eq(ctx.resolve_path("res://addons/other/x.gd", true).error, "")


func test_replace() -> void:
	var r := func(source, old, new, all := false): return FileTools._replace(source, {"old_text": old, "new_text": new, "replace_all": all})
	eq(r.call("a b c", "b", "X").text, "a X c")
	contains(r.call("a a", "a", "b").error, "2 times")
	eq(r.call("a a", "a", "b", true).text, "b b")
	contains(r.call("a", "z", "b").error, "not found")
	eq(r.call("one\r\ntwo\r\n", "one\ntwo", "1\n2").text, "1\r\n2\r\n", "line endings are preserved")
	ok(r.call("a", "", "b").error != "")
	# Spaces instead of tabs, and the wrong depth.
	var source := "func f():\n\tif x:\n\t\tpass\n\t\treturn\n"
	var fixed: Dictionary = r.call(source, "if x:\n    pass\n    return", "if y:\n    foo()")
	eq(fixed.text, "func f():\n\tif y:\n\t\tfoo()\n")
	contains(fixed.note, "whitespace")
	contains(r.call("var speed = 100\n", "var speeed = 100", "x").error, "Closest line is 1")


func test_pixel_art() -> void:
	var drawn := AssetTools.draw_pixels(["#.", ".#"], {"#": "#ff0000"})
	eq(drawn.error, "")
	eq(drawn.image.get_pixel(0, 0), Color.RED)
	eq(drawn.image.get_pixel(1, 0).a, 0.0)
	contains(AssetTools.draw_pixels(["ab"], {"a": "red"}).error, "'b'")
	ok(AssetTools.draw_pixels([], {}).error != "")
	eq(RunTools.describe_image(AssetTools.draw_pixels(["##"], {"#": "#ff0000"}).image), "The image is a single flat color (#ff0000).")


func test_notes_and_sound() -> void:
	eq(AssetTools.note_frequency("A4"), 440.0)
	ok(absf(AssetTools.note_frequency("C4") - 261.63) < 0.01)
	ok(absf(AssetTools.note_frequency("Bb3") - AssetTools.note_frequency("A#3")) < 0.001)
	eq(AssetTools.note_frequency("H9"), 0.0)
	var sound := AssetTools.synthesize([{"wave": "square", "frequency": 200, "frequency_end": 800, "duration": 0.1}, {"wave": "noise", "start": 0.05, "duration": 0.1, "volume": 1}])
	eq(sound.error, "")
	ok(absi(sound.data.size() - 13230) <= 2)
	var loudest := 0
	for i in range(0, sound.data.size(), 2):
		loudest = maxi(loudest, absi(sound.data.decode_s16(i)))
	ok(loudest > 10000, "audible")
	contains(AssetTools.synthesize([{"wave": "bagpipe"}]).error, "bagpipe")
	ok(AssetTools.synthesize([]).error != "")


func test_input_bindings() -> void:
	var key: InputEventKey = ProjectTools.parse_binding("key:Space").event
	eq(key.physical_keycode, KEY_SPACE)
	eq(ProjectTools.parse_binding("W").event.physical_keycode, KEY_W)
	ok(ProjectTools.parse_binding("key:Ctrl+S").event.ctrl_pressed)
	eq(ProjectTools.parse_binding("key:esc").event.physical_keycode, KEY_ESCAPE)
	eq(ProjectTools.parse_binding("mouse:right").event.button_index, MOUSE_BUTTON_RIGHT)
	eq(ProjectTools.parse_binding("joy_button:a").event.button_index, JOY_BUTTON_A)
	eq(ProjectTools.parse_binding("joy_axis:left_x-").event.axis_value, -1.0)
	for bad in ["key:Nonsense", "mouse:9", "joy_axis:q+", "foo:bar"]:
		ok(ProjectTools.parse_binding(bad).error != "", bad)
