@tool
extends "toolset.gd"
## Running and observing the game, arbitrary code, commands and exports.

const AssetTools := preload("asset_tools.gd")
const LogCapture := preload("../runtime/log_capture.gd")
const PRESETS := "res://export_presets.cfg"
const PLATFORM_FILES := {
	"Windows Desktop": "exe", "Linux": "x86_64", "Web": "html", "macOS": "zip", "Android": "apk", "iOS": "zip",
}


func register(r: Registry) -> void:
	r.add("run_project", "run", "Save scenes, start the game and return its output after wait_seconds. The game keeps running so that you can test it.", {
		"scene": str_arg("Scene to run; default is the main scene"), "wait_seconds": num_arg("Default 3, at most 60"),
	}, run_project, {"core": true})
	r.add("stop_project", "run", "Stop the running game.", {}, stop_project, {"core": true})
	r.add("get_game_output", "read", "Prints, warnings and errors of the current or last run.", {
		"errors_only": B, "wait_seconds": num_arg("Wait before reading; at most 60"),
	}, get_game_output, {"core": true})
	r.add("take_screenshot", "read", "Capture the running game, the 2D or 3D editor viewport, or view an image file.", {
		"source": enum_arg(["game", "editor_2d", "editor_3d"], "Default game"), "path": str_arg("Image file to view instead"),
	}, take_screenshot, {"core": true})
	r.add("send_game_input", "run", "Play input into the running game, step by step.", {
		"steps*": list_arg("One of: {action: \"jump\", duration: 0.2}, {actions: [\"right\", \"jump\"], duration}, {key: \"Space\", duration}, {click: [x, y], button}, {move: [x, y]}, {text: \"abc\"}, {wait: seconds}", {"type": "object"}),
	}, send_game_input, {"core": true})
	r.add("inspect_game", "read", "Look at the live node tree of the running game, or read a node's properties.", {
		"node": str_arg("Node path; default is the current scene"), "tree": bool_arg("Return the tree below the node instead of properties"),
		"properties": list_arg("Property names"),
	}, inspect_game, {"core": true})
	r.add("modify_game", "run", "Change properties of a live node, or evaluate an expression on it. For testing; nothing is saved.", {
		"node": S, "set": obj_arg("Properties to set"), "expression": str_arg("e.g. take_damage(10) or tree.paused"),
	}, modify_game)
	r.add("get_editor_log", "read", "Recent errors and warnings of the editor itself, such as import and plugin problems.", {}, get_editor_log)
	r.add("run_editor_script", "execute", "Run GDScript inside the editor for tasks without a dedicated tool. Write the body of a function; `await` is allowed. Use print() or return a value for results. EditorInterface and `root` (the open scene's root) are available.", {
		"code*": S, "timeout_seconds": num_arg("For code that awaits; default 60, at most 600"),
	}, run_editor_script, {"core": true, "preview": func(a): return {"title": "GDScript in the editor", "code": a.code}})
	r.add("run_command", "execute", "Run a program in the project folder, e.g. git. No shell is involved: pass arguments separately.", {
		"program*": S, "arguments": list_arg("Arguments"), "timeout_seconds": num_arg("Default 60, at most 600"),
	}, run_command, {"preview": func(a): return {"title": "Command", "code": " ".join([a.program] + a.get("arguments", []))}})
	r.add("get_export_presets", "read", "List export presets and whether export templates are installed.", {}, get_export_presets)
	r.add("set_export_preset", "edit", "Create or update an export preset.", {
		"name*": S, "platform*": enum_arg(PLATFORM_FILES.keys()), "export_path": S, "options": obj_arg("Platform options"),
	}, set_export_preset)
	r.add("export_project", "execute", "Export the game with a preset. A .zip or .pck path exports only the data pack, which needs no templates.", {
		"preset*": S, "path*": str_arg("Output file"), "debug": B,
	}, export_project, {"preview": func(a): return {"title": "Export", "code": "%s → %s" % [a.preset, a.path]}})


# --- Game ---

func run_project(args: Dictionary) -> Dictionary:
	var scene := str(args.get("scene", ""))
	if scene != "":
		var target := ctx.resolve_path(scene)
		if target.error != "" or not ResourceLoader.exists(target.path):
			return fail("Scene '%s' does not exist." % scene)
		scene = target.path
	else:
		var main := str(ProjectSettings.get_setting("application/run/main_scene", ""))
		if main == "" or not ResourceLoader.exists(main):
			return fail("No valid main scene is set. Set application/run/main_scene with set_project_settings, or pass `scene`.")
	if EditorInterface.is_playing_scene():
		await _stop()
	var errors := await ctx.save_touched_scenes()
	if not errors.is_empty():
		return fail("\n".join(errors))
	await ctx.wait_until_idle()
	ctx.bridge.entries.clear()
	# Errors should be reported to us instead of halting the game in the debugger.
	var extra := "--ignore-error-breaks"
	if DisplayServer.get_name() == "headless":
		extra += " --headless"
	var field := _run_arguments_field()
	var user_arguments := field.text if field else ""
	if field:
		field.text = (extra + " " + user_arguments).strip_edges()
	if scene != "":
		EditorInterface.play_custom_scene(scene)
	else:
		EditorInterface.play_main_scene()
	if field:
		field.text = user_arguments

	var deadline := Time.get_ticks_msec() + 30000
	var was_playing := false
	while not ctx.bridge.connected and Time.get_ticks_msec() < deadline and not ctx.is_cancelled.call():
		await ctx.frame()
		if EditorInterface.is_playing_scene():
			was_playing = true
		elif was_playing or Time.get_ticks_msec() > deadline - 25000:
			break
	if not ctx.bridge.connected and ctx.bridge.entries.is_empty():
		return _describe_early_exit(was_playing)
	await _wait(clampf(args.get("wait_seconds", 3.0), 0.0, 60.0), func(): return not ctx.bridge.connected)
	if not ctx.bridge.connected and ctx.bridge.entries.is_empty():
		# The connection can close before the last messages of a quitting game arrive.
		return _describe_early_exit(true)
	return ok(_describe_run())


func _describe_early_exit(was_playing: bool) -> Dictionary:
	var log_text := _log_file_tail()
	if not was_playing:
		return fail("The game did not start.\n" + log_text)
	var report := "The game quit right after starting; it is not running.\n" + log_text
	return fail(report) if log_text.contains("ERROR") else ok(report)


## The "Main Run Args" field of the editor's run dialog. The editor launches the game with
## its text; the project setting of the same name is only read at startup. Changing the text
## from code neither saves nor notifies, so nothing of this reaches the project.
func _run_arguments_field() -> LineEdit:
	for dialog in EditorInterface.get_base_control().find_children("*", "RunInstancesDialog", true, false):
		for field in dialog.find_children("*", "LineEdit", true, false):
			return field
	push_warning("Godot Agent: run arguments are not accessible; runtime errors will pause the game.")
	return null


func _wait(seconds: float, stop := func(): return false) -> void:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < until and not ctx.is_cancelled.call() and not stop.call():
		await ctx.frame()


func _stop() -> void:
	EditorInterface.stop_playing_scene()
	await _wait(5.0, func(): return not EditorInterface.is_playing_scene() and not ctx.bridge.connected)


func _describe_run() -> String:
	var state := "The game is running."
	if ctx.bridge.is_paused():
		state = "The game is paused in the debugger."
	elif not ctx.bridge.connected:
		state = "The game is not running."
	var output := ctx.bridge.format_output()
	var count := ctx.bridge.error_count()
	return "%s %s\n%s" % [state, "%d error(s)." % count if count > 0 else "No errors so far.", "Output:\n" + output if output != "" else "No output."]


## The runtime helper cannot report problems that happen before it loads.
func _log_file_tail() -> String:
	var path := str(ProjectSettings.get_setting("debug/file_logging/log_path", "user://logs/godot.log"))
	if not FileAccess.file_exists(path) or FileAccess.get_modified_time(path) < Time.get_unix_time_from_system() - 60:
		return "No log was written."
	return "Log:\n" + FileAccess.get_file_as_string(path).right(4000)


func stop_project(_args: Dictionary) -> Dictionary:
	if not EditorInterface.is_playing_scene():
		return ok("The game was not running.")
	await _stop()
	return ok("Stopped.")


func get_game_output(args: Dictionary) -> Dictionary:
	await _wait(clampf(args.get("wait_seconds", 0.0), 0.0, 60.0), func(): return not ctx.bridge.connected)
	if args.get("errors_only", false):
		var errors := ctx.bridge.format_output(true)
		return ok(errors if errors != "" else "No errors or warnings.")
	return ok(_describe_run())


func take_screenshot(args: Dictionary) -> Dictionary:
	var image: Image
	var label := ""
	if str(args.get("path", "")) != "":
		var target := ctx.resolve_path(args.path)
		if target.error != "" or not FileAccess.file_exists(target.path):
			return fail("Image '%s' does not exist." % args.path)
		image = Image.load_from_file(ProjectSettings.globalize_path(target.path))
		label = target.path
	else:
		var source: String = args.get("source", "game")
		label = source
		if source == "game":
			DirAccess.make_dir_recursive_absolute(ctx.temp_dir)
			var file := ctx.temp_dir.path_join("screenshot.png")
			var response := await ctx.bridge.request("screenshot", {"path": file})
			if response.has("error"):
				return fail(response.error)
			image = Image.load_from_file(file)
			DirAccess.remove_absolute(file)
		else:
			if DisplayServer.get_name() == "headless":
				return fail("The editor runs headless, so there is nothing to capture.")
			EditorInterface.set_main_screen_editor("2D" if source == "editor_2d" else "3D")
			await _wait(0.3)
			await RenderingServer.frame_post_draw
			var viewport := EditorInterface.get_editor_viewport_2d() if source == "editor_2d" else EditorInterface.get_editor_viewport_3d(0)
			image = viewport.get_texture().get_image()
	if image == null or image.is_empty():
		return fail("No image could be captured.")
	return ok("%s, %dx%d. %s" % [label, image.get_width(), image.get_height(), describe_image(image)], [AssetTools.encode_image(image)])


## A coarse textual impression, so that models without vision can at least tell a blank
## screen from a rendered one.
static func describe_image(source: Image) -> String:
	var image: Image = source.duplicate()
	if image.is_compressed():
		image.decompress()
	image.convert(Image.FORMAT_RGBA8)
	image.resize(48, 27, Image.INTERPOLATE_NEAREST)
	var counts := {}
	for y in 27:
		for x in 48:
			var color := image.get_pixel(x, y)
			var key := Color(snappedf(color.r, 0.125), snappedf(color.g, 0.125), snappedf(color.b, 0.125)).to_html(false)
			counts[key] = counts.get(key, 0) + 1
	var keys := counts.keys()
	keys.sort_custom(func(a, b): return counts[a] > counts[b])
	if keys.size() == 1:
		return "The image is a single flat color (#%s)." % keys[0]
	return "Main colors: %s." % ", ".join(keys.slice(0, 5).map(func(k): return "#%s %d%%" % [k, roundi(counts[k] * 100.0 / 1296.0)]))


func send_game_input(args: Dictionary) -> Dictionary:
	var total := 5.0
	for step in args.steps:
		total += float(step.get("duration", 0.1)) + float(step.get("wait", 0.0))
	var before := ctx.bridge.error_count()
	var response := await ctx.bridge.request("input", {"steps": args.steps}, total + 5.0)
	if response.has("error"):
		return fail(response.error)
	var errors := ctx.bridge.error_count() - before
	return ok("Sent: %s.%s" % [response.text, " %d new error(s); see get_game_output." % errors if errors > 0 else ""])


func inspect_game(args: Dictionary) -> Dictionary:
	var method := "tree" if args.get("tree", false) or not args.has("node") and not args.has("properties") else "inspect"
	var response := await ctx.bridge.request(method, args)
	if response.has("error"):
		return fail(response.error)
	return ok(response.text if method == "tree" else pretty(response))


func modify_game(args: Dictionary) -> Dictionary:
	if not args.has("set") and not args.has("expression"):
		return fail("Pass set or expression.")
	var response := await ctx.bridge.request("inspect", args)
	return fail(pretty(response)) if response.has("error") else ok(pretty(response))


func get_editor_log(_args: Dictionary) -> Dictionary:
	var lines := PackedStringArray()
	for entry in ctx.log.since(0):
		if entry.level != "print":
			lines.append(LogCapture.format_entry(entry))
	return ok("\n".join(lines.slice(-40)) if not lines.is_empty() else "The editor log has no errors or warnings.")


# --- Code and commands ---

func run_editor_script(args: Dictionary) -> Dictionary:
	if ctx.checkpoints:
		ctx.checkpoints.record_project()
	var code: String = args.code.replace("\r\n", "\n").strip_edges(false, true)
	# Accept both a bare body and a complete script that defines run().
	var source := code
	if not RegEx.create_from_string("(?m)^func\\s+run\\s*\\(").search(code):
		source = "@tool\nextends RefCounted\n\nvar root: Node\n\nfunc run():\n" + _indent_body(code)
	elif not code.contains("@tool"):
		source = "@tool\n" + ("" if RegEx.create_from_string("(?m)^extends\\s").search(code) else "extends RefCounted\n") + code
	var script := GDScript.new()
	script.source_code = source
	var mark := ctx.log.mark()
	if script.reload() != OK:
		return fail("The code does not compile:\n%s" % _entries_text(mark, source))
	var instance: Variant = script.new()
	if instance is Node:
		instance.free()
		return fail("The script must extend RefCounted or EditorScript, not Node.")
	if "root" in instance:
		instance.root = EditorInterface.get_edited_scene_root()
	# A script may wait for a signal that never comes.
	var state := {"done": false, "value": null}
	(func():
		state.value = await instance.run()
		state.done = true).call()
	var timeout := clampf(args.get("timeout_seconds", 60.0), 1.0, 600.0)
	await _wait(timeout, func(): return state.done)
	var value: Variant = state.value
	var output := _entries_text(mark, source)
	var failed := ctx.log.since(mark).any(func(e): return e.level == "error" and (e.stack != "" or e.file.begins_with("gdscript://")))
	var scene := EditorInterface.get_edited_scene_root()
	if scene and scene.scene_file_path != "":
		ctx.touched_scenes[scene.scene_file_path] = true
	EditorInterface.get_resource_filesystem().scan()
	await ctx.wait_until_idle()
	var text := output
	if value != null:
		text += ("\n" if text != "" else "") + "Returned: " + pretty(Codec.to_json(value))
	if text == "":
		text = "Done; no output."
	if not state.done:
		return fail("%s\nThe script was still waiting after %d seconds, so it was given up. Something it awaits never happened." % [output, timeout])
	return fail(text) if failed else ok(text)


static func _indent_body(code: String) -> String:
	var lines := code.split("\n")
	var out := PackedStringArray()
	for line in lines:
		out.append("\t" + line)
	# A body of only comments would be a syntax error.
	out.append("\tpass")
	return "\n".join(out)


func _entries_text(mark: int, source: String) -> String:
	var lines := PackedStringArray()
	var source_lines := source.split("\n")
	for entry in ctx.log.since(mark):
		if entry.level == "print":
			lines.append(entry.text)
			continue
		var line := "%s: %s" % [entry.level.to_upper(), entry.text]
		if entry.file.begins_with("gdscript://") or entry.file == "":
			if entry.line > 0 and entry.line <= source_lines.size():
				line += "  at: " + source_lines[entry.line - 1].strip_edges()
		else:
			line += " (%s:%d)" % [entry.file, entry.line]
		lines.append(line)
	return "\n".join(lines)


func run_command(args: Dictionary) -> Dictionary:
	if ctx.checkpoints:
		ctx.checkpoints.record_project()
	var result := await execute(args.program, PackedStringArray(args.get("arguments", [])), clampf(args.get("timeout_seconds", 60.0), 1.0, 600.0))
	EditorInterface.get_resource_filesystem().scan()
	await ctx.wait_until_idle()
	return fail(result.text) if result.code != 0 else ok(result.text)


## Removes colors and other escape sequences that only mean something to a terminal.
static func strip_terminal_codes(text: String) -> String:
	return RegEx.create_from_string("\\x1b(\\[[0-9;?]*[ -/]*[@-~]|\\][^\\x07\\x1b]*(\\x07|\\x1b\\\\)|[@-Z\\\\^_])").sub(text, "", true)


## Runs a process without blocking the editor. Returns {code, text}.
func execute(program: String, arguments: PackedStringArray, timeout: float) -> Dictionary:
	# There is no API to set the working directory, so a small wrapper changes into it.
	# Arguments are passed positionally and never interpreted by the shell.
	var directory := ProjectSettings.globalize_path("res://")
	var process: Dictionary
	if OS.get_name() == "Windows":
		var quoted := PackedStringArray(["& '" + program.replace("'", "''") + "'"])
		for argument in arguments:
			quoted.append("'" + argument.replace("'", "''") + "'")
		process = OS.execute_with_pipe("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command",
			"Set-Location -LiteralPath '%s'; %s 2>&1; exit $LASTEXITCODE" % [directory.replace("'", "''"), " ".join(quoted)]], false)
	else:
		process = OS.execute_with_pipe("/bin/sh", PackedStringArray(["-c", "cd \"$1\" && shift && exec \"$@\" 2>&1 </dev/null", "sh", directory, program]) + arguments, false)
	if process.is_empty():
		return {"code": -1, "text": "Could not start '%s'." % program}
	var pipe: FileAccess = process.stdio
	var output := PackedByteArray()
	var deadline := Time.get_ticks_msec() + int(timeout * 1000.0)
	var stopped := ""
	while OS.is_process_running(process.pid):
		output.append_array(pipe.get_buffer(65536))
		if Time.get_ticks_msec() > deadline:
			stopped = "Timed out after %d seconds and was stopped." % timeout
		elif ctx.is_cancelled.call():
			stopped = "Cancelled."
		if stopped != "":
			OS.kill(process.pid)
			break
		await ctx.frame()
	while true:
		var rest := pipe.get_buffer(65536)
		if rest.is_empty():
			break
		output.append_array(rest)
	pipe.close()
	var text := strip_terminal_codes(output.get_string_from_utf8()).strip_edges()
	if stopped != "":
		return {"code": -1, "text": (text + "\n" + stopped).strip_edges()}
	var code := OS.get_process_exit_code(process.pid)
	return {"code": code, "text": "Exit code %d.\n%s" % [code, text] if text != "" else "Exit code %d, no output." % code}


# --- Export ---

func _templates_installed() -> bool:
	var info := Engine.get_version_info()
	var version := "%d.%d%s.%s" % [info.major, info.minor, ".%d" % info.patch if info.patch > 0 else "", info.status]
	var dir := EditorInterface.get_editor_paths().get_data_dir().path_join("export_templates").path_join(version)
	return DirAccess.dir_exists_absolute(dir) and not DirAccess.get_files_at(dir).is_empty()


func get_export_presets(_args: Dictionary) -> Dictionary:
	var config := ConfigFile.new()
	var lines := PackedStringArray()
	if config.load(PRESETS) == OK:
		for section in config.get_sections():
			if section.count(".") == 1 and section.begins_with("preset."):
				lines.append("%s (%s) -> %s" % [config.get_value(section, "name", ""), config.get_value(section, "platform", ""), config.get_value(section, "export_path", "")])
	var templates := "Export templates are installed." if _templates_installed() \
			else "Export templates are NOT installed. The user can install them under Editor > Manage Export Templates. Pack exports (.zip, .pck) work without them."
	return ok(("\n".join(lines) if not lines.is_empty() else "No export presets.") + "\n" + templates)


func set_export_preset(args: Dictionary) -> Dictionary:
	var config := ConfigFile.new()
	config.load(PRESETS)
	var index := 0
	var section := ""
	while config.has_section("preset.%d" % index):
		if config.get_value("preset.%d" % index, "name", "") == args.name:
			section = "preset.%d" % index
			break
		index += 1
	if section == "":
		section = "preset.%d" % index
		for pair in [["name", args.name], ["platform", args.platform], ["runnable", true], ["advanced_options", false], ["dedicated_server", false],
				["custom_features", ""], ["export_filter", "all_resources"], ["include_filter", ""], ["exclude_filter", ""], ["export_path", ""], ["script_export_mode", 2]]:
			config.set_value(section, pair[0], pair[1])
	if config.get_value(section, "platform") != args.platform:
		return fail("Preset '%s' already exists for %s." % [args.name, config.get_value(section, "platform")])
	if args.has("export_path"):
		config.set_value(section, "export_path", args.export_path.trim_prefix("res://"))
	var options := section + ".options"
	if not config.has_section(options):
		if args.platform in ["Windows Desktop", "Linux"]:
			config.set_value(options, "binary_format/embed_pck", true)
			config.set_value(options, "binary_format/architecture", "x86_64")
		elif args.platform == "Web":
			config.set_value(options, "variant/thread_support", false)
			config.set_value(options, "html/canvas_resize_policy", 2)
		else:
			config.set_value(options, "custom_template/debug", "")
	for key: String in args.get("options", {}):
		var current: Variant = config.get_value(options, key) if config.has_section_key(options, key) else null
		config.set_value(options, key, JsonUtil.normalize(args.options[key]) if current == null else type_convert(args.options[key], typeof(current)))
	var error := ctx.write_bytes(PRESETS, config.encode_to_text().to_utf8_buffer())
	if error != "":
		return fail(error)
	return ok("Preset '%s' is ready. The Export dialog shows it after the project is reloaded; export_project can use it now." % args.name)


func export_project(args: Dictionary) -> Dictionary:
	var config := ConfigFile.new()
	var known := PackedStringArray()
	if config.load(PRESETS) == OK:
		for section in config.get_sections():
			if section.count(".") == 1:
				known.append(config.get_value(section, "name", ""))
	if not args.preset in known:
		return fail("There is no preset '%s'. Presets: %s. Create one with set_export_preset." % [args.preset, ", ".join(known) if not known.is_empty() else "(none)"])
	var target := ctx.resolve_path(args.path, true)
	if target.error != "":
		return fail(target.error)
	var pack: bool = target.path.get_extension() in ["zip", "pck"] and not str(args.preset) in _presets_for(config, ["macOS", "iOS"])
	if not pack and not _templates_installed():
		return fail("Export templates are not installed. Ask the user to install them under Editor > Manage Export Templates, or export a .zip or .pck data pack.")
	await ctx.save_touched_scenes()
	DirAccess.make_dir_recursive_absolute(target.path.get_base_dir())
	if target.path.begins_with("res://") and target.path.get_base_dir() != "res://":
		# Keeps exported files out of the project's own resources.
		var ignore := FileAccess.open(target.path.get_base_dir().path_join(".gdignore"), FileAccess.WRITE)
		if ignore:
			ignore.close()
	var mode := "--export-pack" if pack else ("--export-debug" if args.get("debug", false) else "--export-release")
	var result := await execute(OS.get_executable_path(), PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"), mode, args.preset, ProjectSettings.globalize_path(target.path)]), 600.0)
	if not FileAccess.file_exists(target.path):
		return fail("The export failed.\n" + _clean_export_log(result.text))
	return ok("Exported %s (%d KB)." % [target.path, FileAccess.open(target.path, FileAccess.READ).get_length() / 1024])


## Drops progress lines and says what the model cannot know.
static func _clean_export_log(text: String) -> String:
	text = RegEx.create_from_string("(?m)^\\[( *\\d+%| DONE) \\].*\\n?").sub(text, "", true).strip_edges().right(4000)
	if text.contains("non-C# editor build"):
		text += "\nThis depends on the installed editor; nothing in the project can change it. Tell the user to open the project in the standard edition of Godot (without .NET), install its export templates, and export there."
	return text


static func _presets_for(config: ConfigFile, platforms: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for section in config.get_sections():
		if section.count(".") == 1 and config.get_value(section, "platform", "") in platforms:
			out.append(config.get_value(section, "name", ""))
	return out
