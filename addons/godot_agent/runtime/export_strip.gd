@tool
extends EditorExportPlugin
## Keeps the agent out of exported games: skips its files and hides its autoload.

const AUTOLOAD := "autoload/GodotAgentRuntime"

var _saved := {}


func _get_name() -> String:
	# Plugins run in order of their names, and this one must come before "GDScript", which
	# would otherwise add the compiled scripts before they can be skipped.
	return "AgentExportStrip"


func _export_begin(_features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
	_saved.clear()
	if ProjectSettings.has_setting(AUTOLOAD):
		_saved = {"value": ProjectSettings.get_setting(AUTOLOAD), "order": ProjectSettings.get_order(AUTOLOAD)}
		ProjectSettings.set_setting(AUTOLOAD, null)


func _export_file(path: String, _type: String, _features: PackedStringArray) -> void:
	if path.begins_with("res://addons/godot_agent/"):
		skip()


func _export_end() -> void:
	if not _saved.is_empty():
		ProjectSettings.set_setting(AUTOLOAD, _saved.value)
		ProjectSettings.set_order(AUTOLOAD, _saved.order)
		_saved.clear()
