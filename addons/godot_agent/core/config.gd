@tool
extends RefCounted
## User configuration: LLM profiles and agent behavior. Stored in the editor's own
## config directory rather than in the project, so API keys never reach version control.

signal changed

const JsonUtil := preload("json_util.gd")

const MODE_ASK := "ask"
const MODE_AUTO_EDIT := "auto_edit"
const MODE_FULL_AUTO := "full_auto"

const PROFILE_DEFAULTS := {
	"id": "", "name": "New profile", "api": "openai", "base_url": "http://localhost:11434/v1",
	"api_key": "", "model": "", "context_window": 32768, "max_output_tokens": 0,
	"temperature": null, "reasoning_effort": "", "tool_mode": "native", "vision": false,
	"compact_tools": false, "stream": true, "extra_headers": {}, "extra_body": {},
	"timeout": 600.0, "max_retries": 3, "insecure_tls": false,
}

const GENERAL_DEFAULTS := {
	"active_profile": "", "permission_mode": MODE_ASK, "always_allow": [], "max_steps": 150,
	"auto_save_scenes": true, "custom_instructions": "",
}

## Starting points offered in the settings dialog.
const PRESETS := [
	{"name": "Ollama (local)", "api": "ollama", "base_url": "http://localhost:11434", "context_window": 32768},
	{"name": "LM Studio (local)", "api": "openai", "base_url": "http://localhost:1234/v1", "context_window": 32768},
	{"name": "llama.cpp server (local)", "api": "openai", "base_url": "http://localhost:8080/v1", "context_window": 32768},
	{"name": "vLLM (local)", "api": "openai", "base_url": "http://localhost:8000/v1", "context_window": 32768},
	{"name": "Anthropic", "api": "anthropic", "base_url": "https://api.anthropic.com/v1", "model": "claude-opus-5-6",
		"api_key": "env:ANTHROPIC_API_KEY", "context_window": 1000000, "max_output_tokens": 64000, "vision": true,
		"reasoning_effort": "medium"},
	{"name": "OpenAI", "api": "openai", "base_url": "https://api.openai.com/v1", "api_key": "env:OPENAI_API_KEY",
		"context_window": 200000, "vision": true},
	{"name": "OpenRouter", "api": "openai", "base_url": "https://openrouter.ai/api/v1", "api_key": "env:OPENROUTER_API_KEY",
		"context_window": 128000},
	{"name": "Google Gemini", "api": "openai", "base_url": "https://generativelanguage.googleapis.com/v1beta/openai",
		"api_key": "env:GEMINI_API_KEY", "context_window": 1000000, "vision": true},
	{"name": "Custom (OpenAI-compatible)", "api": "openai", "base_url": "http://localhost:8000/v1", "context_window": 32768},
]

var path := ""
var profiles: Array[Dictionary] = []
var general := GENERAL_DEFAULTS.duplicate(true)


func _init(p_path := "") -> void:
	path = p_path
	if path != "":
		load_file()


func load_file() -> void:
	if not FileAccess.file_exists(path):
		return
	var parsed := JsonUtil.parse(FileAccess.get_file_as_string(path))
	if not parsed.ok or not parsed.value is Dictionary:
		# Keep the unreadable file: it may hold keys the user cannot recover elsewhere.
		DirAccess.copy_absolute(path, path + ".invalid")
		push_warning("Godot Agent: could not read %s; using defaults. A copy was kept as .invalid." % path)
		return
	profiles.clear()
	for entry in parsed.value.get("profiles", []):
		if entry is Dictionary:
			profiles.append(_with_defaults(entry))
	var stored: Variant = parsed.value.get("general", {})
	if stored is Dictionary:
		for key in GENERAL_DEFAULTS:
			if stored.has(key) and (typeof(stored[key]) == typeof(GENERAL_DEFAULTS[key]) or GENERAL_DEFAULTS[key] is int and stored[key] is float):
				general[key] = int(stored[key]) if GENERAL_DEFAULTS[key] is int else stored[key]


func save() -> Error:
	if path != "":
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
		# Write to a sibling first so a crash cannot leave a half-written config.
		var temp := path + ".tmp"
		var file := FileAccess.open(temp, FileAccess.WRITE)
		if file == null:
			push_error("Godot Agent: cannot write %s (%s)" % [temp, error_string(FileAccess.get_open_error())])
			return FileAccess.get_open_error()
		if OS.get_name() != "Windows":
			FileAccess.set_unix_permissions(temp, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
		file.store_string(JsonUtil.stringify({"version": 1, "profiles": profiles, "general": general}, "  "))
		file.close()
		var err := DirAccess.rename_absolute(temp, path)
		if err != OK:
			return err
	changed.emit()
	return OK


func active_profile() -> Dictionary:
	for profile in profiles:
		if profile.id == general.active_profile:
			return profile
	return profiles[0] if not profiles.is_empty() else {}


func add_profile(values: Dictionary) -> Dictionary:
	var profile := _with_defaults(values)
	profile.id = "p%08x%04x" % [Time.get_unix_time_from_system() as int, randi() & 0xffff]
	profiles.append(profile)
	if active_profile() == profile:
		general.active_profile = profile.id
	return profile


func remove_profile(id: String) -> void:
	for i in profiles.size():
		if profiles[i].id == id:
			profiles.remove_at(i)
			break
	if general.active_profile == id:
		general.active_profile = profiles[0].id if not profiles.is_empty() else ""


## Whether a tool of [param category] may run without asking.
func is_allowed(tool_name: String, category: String) -> bool:
	if category == "read" or tool_name in general.always_allow:
		return true
	match general.permission_mode:
		MODE_FULL_AUTO:
			return true
		MODE_AUTO_EDIT:
			return category in ["edit", "run"]
	return false


## Returns a problem that prevents using [param profile], or "".
static func validate_profile(profile: Dictionary) -> String:
	if profile.is_empty():
		return "No LLM profile is configured. Open the settings to add one."
	if not RegEx.create_from_string("^https?://[^/\\s]+").search(str(profile.base_url)):
		return "The base URL of '%s' must start with http:// or https://." % profile.name
	if str(profile.model).strip_edges().is_empty():
		return "Choose a model for '%s' in the settings." % profile.name
	var key := str(profile.api_key).strip_edges()
	if key.begins_with("env:") and OS.get_environment(key.substr(4).strip_edges()).is_empty():
		return "The environment variable %s used by '%s' is not set." % [key.substr(4), profile.name]
	return ""


static func _with_defaults(values: Dictionary) -> Dictionary:
	var out := PROFILE_DEFAULTS.duplicate(true)
	for key in values:
		if not out.has(key):
			continue
		if out[key] is int and values[key] is float:
			out[key] = int(values[key])
		elif key == "temperature" or typeof(out[key]) == typeof(values[key]) or out[key] is float and values[key] is int:
			out[key] = values[key]
	return out
