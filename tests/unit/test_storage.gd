extends "../support/test_case.gd"

const Config := preload("res://addons/godot_agent/core/config.gd")
const SystemPrompt := preload("res://addons/godot_agent/core/system_prompt.gd")

var path := OS.get_cache_dir().path_join("godot_agent_cfg_%d/config.json" % OS.get_process_id())


func test_round_trip() -> void:
	var config := Config.new(path)
	var profile := config.add_profile({"name": "P", "model": "m", "temperature": 0.25, "api_key": "k", "extra_body": {"a": 1}, "bogus": 1})
	config.general.permission_mode = Config.MODE_AUTO_EDIT
	config.general.always_allow = ["x"]
	config.general.max_steps = 12
	eq(config.save(), OK)
	var loaded := Config.new(path)
	eq(loaded.active_profile().id, profile.id)
	eq([loaded.active_profile().temperature, loaded.active_profile().context_window, loaded.active_profile().extra_body], [0.25, 32768, {"a": 1.0}])
	eq([loaded.general.permission_mode, loaded.general.always_allow, loaded.general.max_steps], [Config.MODE_AUTO_EDIT, ["x"], 12])
	ok(not loaded.active_profile().has("bogus"))
	if OS.get_name() != "Windows":
		eq(FileAccess.get_unix_permissions(path) & 0x3f, 0, "the file with API keys is private")


func test_corrupt_file_is_kept() -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	FileAccess.open(path, FileAccess.WRITE).store_string("{oops")
	var config := Config.new(path)
	eq(config.profiles.size(), 0)
	eq(FileAccess.get_file_as_string(path + ".invalid"), "{oops")


func test_remove_active_profile() -> void:
	var config := Config.new()
	var a := config.add_profile({"name": "a"})
	var b := config.add_profile({"name": "b"})
	config.remove_profile(a.id)
	eq(config.active_profile().id, b.id)
	config.remove_profile(b.id)
	eq(config.active_profile(), {})


func test_validation() -> void:
	contains(Config.validate_profile({}), "No LLM profile")
	var profile := Config.new().add_profile({"base_url": "localhost:1", "model": "m"})
	contains(Config.validate_profile(profile), "http://")
	profile.base_url = "http://x"
	eq(Config.validate_profile(profile), "")
	profile.api_key = "env:SURELY_NOT_SET_123"
	contains(Config.validate_profile(profile), "SURELY_NOT_SET_123")


func test_presets_are_well_formed() -> void:
	for preset in Config.PRESETS:
		var profile := Config.new().add_profile(preset)
		for key in preset:
			eq(profile[key], preset[key], preset.name)


func test_system_prompt() -> void:
	var prompt := SystemPrompt.build(["Name: Demo"], "Always use tabs")
	contains(prompt, "Name: Demo")
	contains(prompt, "Always use tabs")
	lacks(prompt, "{version}")
