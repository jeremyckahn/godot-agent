@tool
extends "test_case.gd"
## Base for integration tests: calls tools the way the agent does.

var plugin: EditorPlugin


func before_each() -> void:
	if plugin == null:
		for node in host.find_children("*", "EditorPlugin", true, false):
			var script: Script = node.get_script()
			if script and script.resource_path == "res://addons/godot_agent/plugin.gd":
				plugin = node
	ok(plugin != null, "the plugin is active")


## Runs a tool and returns its result; reports an unexpected failure.
func run(tool_name: String, args := {}) -> Dictionary:
	var result := await try_run(tool_name, args)
	if result.is_error:
		fail("%s failed: %s" % [tool_name, result.content])
	return result


func try_run(tool_name: String, args := {}) -> Dictionary:
	var tool: Dictionary = plugin.registry.tools[tool_name]
	# Round-trip through JSON, as with a real model, so numbers arrive as floats.
	var checked: Dictionary = plugin.registry.validate(tool, JSON.parse_string(JSON.stringify(args)))
	if checked.error != "":
		return {"content": checked.error, "is_error": true, "images": []}
	var result: Variant = await tool.handler.call(checked.args)
	if not result is Dictionary:
		return {"content": "internal error", "is_error": true, "images": []}
	return result


func fails(tool_name: String, args: Dictionary, part: String) -> void:
	var result := await try_run(tool_name, args)
	ok(result.is_error, "%s should fail" % tool_name)
	contains(result.content, part, tool_name)


func undo() -> void:
	var root := EditorInterface.get_edited_scene_root()
	var manager := EditorInterface.get_editor_undo_redo()
	manager.get_history_undo_redo(manager.get_object_history_id(root)).undo()


func redo() -> void:
	var root := EditorInterface.get_edited_scene_root()
	var manager := EditorInterface.get_editor_undo_redo()
	manager.get_history_undo_redo(manager.get_object_history_id(root)).redo()


func text(path: String) -> String:
	return FileAccess.get_file_as_string(path)
