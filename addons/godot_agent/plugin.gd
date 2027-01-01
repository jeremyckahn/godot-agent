@tool
extends EditorPlugin
## Wires the agent into the editor.

const Agent := preload("core/agent.gd")
const Config := preload("core/config.gd")
const SessionStore := preload("core/session_store.gd")
const Checkpoints := preload("core/checkpoints.gd")
const SystemPrompt := preload("core/system_prompt.gd")
const HttpStream := preload("llm/http_stream.gd")
const Registry := preload("tools/tool_registry.gd")
const ToolContext := preload("tools/tool_context.gd")
const FileTools := preload("tools/file_tools.gd")
const ProjectTools := preload("tools/project_tools.gd")
const SceneTools := preload("tools/scene_tools.gd")
const AssetTools := preload("tools/asset_tools.gd")
const RunTools := preload("tools/run_tools.gd")
const DebuggerBridge := preload("runtime/debugger_bridge.gd")
const LogCapture := preload("runtime/log_capture.gd")
const ExportStrip := preload("runtime/export_strip.gd")
const ChatDock := preload("ui/chat_dock.gd")
const Style := preload("ui/style.gd")

const AUTOLOAD_NAME := "GodotAgentRuntime"
const AUTOLOAD_PATH := "res://addons/godot_agent/runtime/agent_runtime.gd"
## Overrides where settings and chats are stored; used by the tests.
const HOME_VARIABLE := "GODOT_AGENT_HOME"

var agent: Agent
var context: ToolContext
var registry: Registry
var dock: ChatDock
var _editor_dock: Node
var _bridge: DebuggerBridge
var _log: LogCapture
var _export_strip: ExportStrip
var _toolsets := []


func _enter_tree() -> void:
	_log = LogCapture.new()
	OS.add_logger(_log)
	_bridge = DebuggerBridge.new()
	add_debugger_plugin(_bridge)
	_export_strip = ExportStrip.new()
	add_export_plugin(_export_strip)
	_register_runtime.call_deferred()

	var paths := EditorInterface.get_editor_paths()
	var home := OS.get_environment(HOME_VARIABLE)
	var config_dir := home if home != "" else paths.get_config_dir().path_join("godot_agent")
	var data_dir := home if home != "" else paths.get_data_dir().path_join("godot_agent")
	var project_id := "%s-%s" % [ProjectSettings.globalize_path("res://").trim_suffix("/").get_file().validate_filename(), ProjectSettings.globalize_path("res://").md5_text().left(8)]
	var config := Config.new(config_dir.path_join("config.json"))
	var checkpoints := Checkpoints.new(data_dir.path_join("checkpoints").path_join(project_id))
	var store := SessionStore.new(data_dir.path_join("sessions").path_join(project_id))

	context = ToolContext.new()
	context.checkpoints = checkpoints
	context.log = _log
	context.watch_imports()
	context.bridge = _bridge
	context.temp_dir = paths.get_cache_dir().path_join("godot_agent").path_join(project_id)
	registry = Registry.new()
	for script in [FileTools, ProjectTools, SceneTools, AssetTools, RunTools]:
		var toolset: RefCounted = script.new(context)
		toolset.register(registry)
		_toolsets.append(toolset) # Callables do not keep their object alive.

	agent = Agent.new(config, registry, store, checkpoints)
	agent.client.diagnostics_path = data_dir.path_join("last_refused_request.txt")
	context.set_plan = agent.set_plan
	context.is_cancelled = func(): return agent.cancelled
	agent.system_prompt_provider = func():
		return SystemPrompt.build(ProjectTools.describe_project().split("\n"), config.general.custom_instructions)
	agent.state_provider = describe_editor_state
	agent.turn_cleanup = _after_turn

	var settings := EditorInterface.get_editor_settings()
	if settings.has_setting("network/http_proxy/host"):
		HttpStream.proxy_host = str(settings.get_setting("network/http_proxy/host"))
		HttpStream.proxy_port = int(settings.get_setting("network/http_proxy/port"))

	dock = ChatDock.new(agent)
	dock.reverted.connect(_on_reverted)
	_add_dock()


func _exit_tree() -> void:
	if agent:
		agent.cancel()
	if _editor_dock:
		call(&"remove_dock", _editor_dock)
		_editor_dock.queue_free()
	elif dock:
		remove_control_from_docks(dock)
		dock.queue_free()
	remove_debugger_plugin(_bridge)
	remove_export_plugin(_export_strip)
	OS.remove_logger(_log)


## The runtime helper must be an autoload to be present in the running game. Checked on
## every start because project.godot may have been edited or merged by hand.
func _register_runtime() -> void:
	var key := "autoload/" + AUTOLOAD_NAME
	if ProjectSettings.get_setting(key, "") != "*" + AUTOLOAD_PATH:
		ProjectSettings.set_setting(key, "*" + AUTOLOAD_PATH)
		ProjectSettings.save()


func _disable_plugin() -> void:
	remove_autoload_singleton(AUTOLOAD_NAME)


func _add_dock() -> void:
	# A column of its own keeps the chat and the Inspector visible side by side.
	# EditorDock replaced add_control_to_dock() after 4.5; referring to it by name
	# keeps this script loadable on both.
	if ClassDB.class_exists(&"EditorDock"):
		_editor_dock = ClassDB.instantiate(&"EditorDock")
		_editor_dock.set("title", "Agent")
		_editor_dock.set("layout_key", "godot_agent")
		_editor_dock.set("dock_icon", Style.icon(&"Script"))
		_editor_dock.set("default_slot", ClassDB.class_get_integer_constant(&"EditorDock", &"DOCK_SLOT_RIGHT_UR"))
		_editor_dock.add_child(dock)
		call(&"add_dock", _editor_dock)
	else:
		add_control_to_dock(DOCK_SLOT_RIGHT_UR, dock)


## Volatile facts, attached to each message so that the system prompt stays constant.
func describe_editor_state() -> String:
	var lines := PackedStringArray()
	var root := EditorInterface.get_edited_scene_root()
	lines.append("Open scene: %s" % (root.scene_file_path if root else "(none)"))
	if root:
		var selected := EditorInterface.get_selection().get_selected_nodes().filter(func(n): return n == root or root.is_ancestor_of(n))
		if not selected.is_empty():
			lines.append("Selected nodes: %s" % ", ".join(selected.slice(0, 20).map(func(n): return str(root.get_path_to(n)))))
	var script := EditorInterface.get_script_editor().get_current_script()
	if script and script.resource_path != "":
		lines.append("Script open in the editor: %s" % script.resource_path)
	if EditorInterface.is_playing_scene():
		lines.append("The game is running.")
	if _bridge.error_count() > 0:
		lines.append("The last run reported %d errors; see get_game_output." % _bridge.error_count())
	return "\n".join(lines)


func _after_turn() -> void:
	if agent.config.general.auto_save_scenes:
		var errors := await context.save_touched_scenes()
		if not errors.is_empty():
			agent.notice.emit("\n".join(errors), true)
	context.touched_scenes.clear()


func _on_reverted(paths: PackedStringArray) -> void:
	context.touched_scenes.clear()
	if "res://project.godot" in paths:
		_reload_project_settings()
	for path in paths:
		if path in EditorInterface.get_open_scenes():
			if FileAccess.file_exists(path):
				EditorInterface.reload_scene_from_path(path)
			else:
				await context.edited_root(path)
				EditorInterface.close_scene()
		elif path.get_extension() == "gd" and FileAccess.file_exists(path):
			context.check_script(path)
			context.refresh_script_editor(path)
	EditorInterface.get_resource_filesystem().scan()


## Brings the editor's in-memory settings in line with a restored project.godot, which
## the next save would otherwise overwrite again.
func _reload_project_settings() -> void:
	var file := ConfigFile.new()
	if file.load("res://project.godot") != OK:
		return
	var restored := {}
	for section in file.get_sections():
		for key in file.get_section_keys(section):
			restored[section + "/" + key] = file.get_value(section, key)
	for property in ProjectSettings.get_property_list():
		var key: String = property.name
		if restored.has(key):
			ProjectSettings.set_setting(key, restored[key])
		elif ProjectSettings.has_setting(key) and (key.begins_with("input/") and not key.begins_with("input/ui_") or key.begins_with("autoload/")):
			ProjectSettings.set_setting(key, null)
		elif ProjectSettings.has_setting(key) and ProjectSettings.property_can_revert(key):
			ProjectSettings.set_setting(key, ProjectSettings.property_get_revert(key))
	for key in restored:
		ProjectSettings.set_setting(key, restored[key])
