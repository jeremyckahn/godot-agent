@tool
extends RefCounted
## Services shared by all tools: path checks, checkpoints, filesystem sync, scene access.

const Checkpoints := preload("../core/checkpoints.gd")
const LogCapture := preload("../runtime/log_capture.gd")
const DebuggerBridge := preload("../runtime/debugger_bridge.gd")
const AGENT_DIR := "res://addons/godot_agent"
const IMPORTED := ["png", "jpg", "jpeg", "webp", "svg", "bmp", "tga", "exr", "hdr", "ktx", "dds", "wav", "ogg", "mp3",
	"glb", "gltf", "fbx", "obj", "dae", "blend", "ttf", "otf", "woff", "woff2", "fnt", "csv", "po"]

var checkpoints: Checkpoints
var log: LogCapture
var bridge: DebuggerBridge
## Directory for screenshots and other scratch files, outside the project.
var temp_dir := ""
var set_plan := func(_plan: Array) -> void: pass
var is_cancelled := func() -> bool: return false
## Scenes edited during this turn, saved when it ends.
var touched_scenes := {}


# --- Paths ---

## Returns {path, error}. Accepts res://, user://, relative and in-project absolute paths.
func resolve_path(raw: String, for_write := false) -> Dictionary:
	var path := raw.strip_edges().replace("\\", "/")
	if path.begins_with("uid://"):
		var id := ResourceUID.text_to_id(path)
		if not ResourceUID.has_id(id):
			return {"path": "", "error": "Unknown resource UID '%s'." % raw}
		path = ResourceUID.get_id_path(id)
	if path in ["", ".", "/", "res:", "res:/"]:
		path = "res://"
	elif path.is_absolute_path() and not path.contains("://"):
		var root := ProjectSettings.globalize_path("res://").simplify_path()
		if path.simplify_path() == root:
			path = "res://"
		elif path.simplify_path().begins_with(root + "/"):
			path = "res://" + path.simplify_path().trim_prefix(root + "/")
		else:
			return {"path": "", "error": "'%s' is outside the project. Use res:// paths." % raw}
	elif not path.contains("://"):
		path = "res://" + path.trim_prefix("./")
	if not path.begins_with("res://") and not path.begins_with("user://"):
		return {"path": "", "error": "Unsupported path '%s'. Use res:// or user://." % raw}
	var scheme := path.left(path.find("://") + 3)
	var rest := path.substr(scheme.length()).simplify_path().trim_prefix("/")
	if rest == "." :
		rest = ""
	if rest == ".." or rest.begins_with("../"):
		return {"path": "", "error": "'%s' points outside the project." % raw}
	path = scheme + rest
	if for_write:
		# Compared case-insensitively because Windows and macOS file systems are.
		var lower := path.to_lower()
		if rest == "":
			return {"path": path, "error": "The project root itself cannot be modified."}
		if lower == "res://project.godot":
			return {"path": path, "error": "project.godot is managed by the editor. Use set_project_settings, set_input_action or set_autoload."}
		if lower == "res://.godot" or lower.begins_with("res://.godot/") or lower == "res://.git" or lower.begins_with("res://.git/"):
			return {"path": path, "error": "'%s' is internal data and must not be modified." % path}
		if lower == AGENT_DIR or lower.begins_with(AGENT_DIR + "/") or lower == "res://addons":
			return {"path": path, "error": "The agent's own files cannot be modified."}
	return {"path": path, "error": ""}


func record(path: String) -> void:
	if checkpoints:
		checkpoints.record(path)
		checkpoints.record(path + ".import")
		checkpoints.record(path + ".uid")


## Writes a file after snapshotting it. Returns an error message or "".
func write_bytes(path: String, data: PackedByteArray) -> String:
	record(path)
	var err := DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if err != OK and err != ERR_ALREADY_EXISTS:
		return "Could not create %s: %s" % [path.get_base_dir(), error_string(err)]
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return "Could not write %s: %s" % [path, error_string(FileAccess.get_open_error())]
	file.store_buffer(data)
	file.close()
	return ""


func save_resource(resource: Resource, path: String) -> String:
	record(path)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var err := ResourceSaver.save(resource, path)
	if err != OK:
		return "Could not save %s: %s" % [path, error_string(err)]
	# Keeps users of the cached resource in sync with the file.
	resource.take_over_path(path)
	return ""


## Lists files below [param root], skipping hidden folders and .gdignore'd ones.
func walk(root: String, include_agent := false) -> PackedStringArray:
	var out := PackedStringArray()
	var stack := [root]
	while not stack.is_empty():
		var dir: String = stack.pop_back()
		if dir != root and FileAccess.file_exists(dir.path_join(".gdignore")):
			continue
		var files := Array(DirAccess.get_files_at(dir))
		files.sort()
		for file: String in files:
			if not file.begins_with("."):
				out.append(dir.path_join(file))
		var dirs := Array(DirAccess.get_directories_at(dir))
		dirs.sort()
		dirs.reverse()
		for sub: String in dirs:
			var path := dir.path_join(sub)
			if not sub.begins_with(".") and (include_agent or path != AGENT_DIR):
				stack.append(path)
	return out


# --- Editor synchronization ---

static func frame() -> Signal:
	return (Engine.get_main_loop() as SceneTree).process_frame


## The progress dialog of an import draws frames, so waiting code can resume in the middle
## of it. is_scanning() does not cover that.
var _importing := false


func watch_imports() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	fs.resources_reimporting.connect(_set_importing.bind(true))
	fs.resources_reimported.connect(_set_importing.bind(false))


func _set_importing(_paths: PackedStringArray, value: bool) -> void:
	_importing = value


func wait_until_idle(timeout := 60.0) -> void:
	var fs := EditorInterface.get_resource_filesystem()
	var deadline := Time.get_ticks_msec() + int(timeout * 1000)
	var quiet := 0
	# Imports start a frame or two after a scan ends, so ask for several quiet frames.
	while quiet < 3 and Time.get_ticks_msec() < deadline:
		await frame()
		quiet = 0 if fs.is_scanning() or _importing else quiet + 1


## Makes the editor notice created, changed or deleted files and waits for imports.
func sync_files(paths: Array) -> void:
	if not Engine.is_editor_hint():
		return
	var fs := EditorInterface.get_resource_filesystem()
	await wait_until_idle()
	var full_scan := false
	var imports := PackedStringArray()
	for path: String in paths:
		if not path.begins_with("res://"):
			continue
		if fs.get_filesystem_path(path.get_base_dir()) == null or DirAccess.dir_exists_absolute(path):
			full_scan = true
		elif path.get_extension().to_lower() in IMPORTED and FileAccess.file_exists(path):
			imports.append(path)
	if full_scan:
		fs.scan()
	else:
		for path: String in paths:
			if path.begins_with("res://"):
				fs.update_file(path)
		if not imports.is_empty():
			fs.reimport_files(imports)
	await wait_until_idle()


## Reloads a script from disk and returns its diagnostics. Also refreshes an open script
## editor tab, whose stale buffer would otherwise overwrite the change on save.
func check_script(path: String) -> PackedStringArray:
	var out := PackedStringArray()
	if log == null:
		return out
	var mark := log.mark()
	# For scripts, "ignore" means: read the file again and update the shared script in place.
	var script: Variant = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	for entry in log.since(mark):
		if entry.level == "print" or not entry.file.begins_with("res://"):
			continue
		var line := "%s line %d: %s" % [entry.file, entry.line, entry.text]
		if entry.level == "warning":
			line = "(warning) " + line
		if not line in out:
			out.append(line)
	if script == null and out.is_empty():
		out.append("%s could not be loaded." % path)
	return out


func refresh_script_editor(path: String) -> void:
	if not Engine.is_editor_hint() or DisplayServer.get_name() == "headless":
		return
	var editor := EditorInterface.get_script_editor()
	var scripts := editor.get_open_scripts()
	var tabs := editor.get_open_script_editors()
	for i in mini(scripts.size(), tabs.size()):
		if scripts[i].resource_path == path:
			var code := tabs[i].get_base_editor()
			var text := FileAccess.get_file_as_string(path)
			if code is CodeEdit and code.text != text:
				var line: int = code.get_caret_line()
				var scroll: int = code.scroll_vertical
				code.text = text
				code.set_caret_line(mini(line, code.get_line_count() - 1))
				code.scroll_vertical = scroll
				code.tag_saved_version()


# --- Scenes ---

## Opens [param scene] if given and not already current. Returns {root, error}.
func edited_root(scene := "") -> Dictionary:
	var root := EditorInterface.get_edited_scene_root()
	if scene != "":
		var resolved := resolve_path(scene)
		if resolved.error != "":
			return {"root": null, "error": resolved.error}
		if root == null or root.scene_file_path != resolved.path:
			if not ResourceLoader.exists(resolved.path):
				return {"root": null, "error": "Scene %s does not exist. Create it with create_scene." % resolved.path}
			EditorInterface.open_scene_from_path(resolved.path)
			for i in 120:
				await frame()
				root = EditorInterface.get_edited_scene_root()
				if root and root.scene_file_path == resolved.path:
					break
			if root == null or root.scene_file_path != resolved.path:
				return {"root": null, "error": "The editor could not open %s. Check get_editor_log." % resolved.path}
	if root == null:
		return {"root": null, "error": "No scene is open. Pass `scene`, or use create_scene or open_scene."}
	return {"root": root, "error": ""}


## Finds a node by path, tolerating the common variations models produce.
func find_node(root: Node, raw: String) -> Dictionary:
	var path := raw.strip_edges().trim_suffix("/")
	if path in ["", ".", "/", "/root", "/root/" + root.name, "/" + root.name]:
		return {"node": root, "error": ""}
	# A child may have the same name as the root; the exact path wins.
	if path == root.name and not root.has_node(path):
		return {"node": root, "error": ""}
	path = path.trim_prefix("/root/").trim_prefix("/").trim_prefix("./")
	var node := root.get_node_or_null(path)
	if node == null and path.begins_with(root.name + "/"):
		node = root.get_node_or_null(path.trim_prefix(root.name + "/"))
	if node and (node == root or root.is_ancestor_of(node)):
		return {"node": node, "error": ""}
	var matches := root.find_children(path.get_file(), "", true, false)
	if matches.size() == 1 and not path.contains("/"):
		return {"node": matches[0], "error": ""}
	var hint := ""
	if not matches.is_empty():
		hint = " Did you mean: %s?" % ", ".join(matches.slice(0, 5).map(func(n): return str(root.get_path_to(n))))
	return {"node": null, "error": "No node at '%s' in %s.%s Use get_scene_tree to list the nodes." % [raw, root.scene_file_path, hint]}


func undo() -> EditorUndoRedoManager:
	return EditorInterface.get_editor_undo_redo()


func touch_scene(root: Node) -> void:
	if root.scene_file_path != "":
		touched_scenes[root.scene_file_path] = true
	EditorInterface.mark_scene_as_unsaved()


## Saves the open scene, or [param path] after switching to it. Returns an error or "".
func save_scene(path := "") -> String:
	var opened := await edited_root(path)
	if opened.error != "":
		return opened.error
	var file: String = opened.root.scene_file_path
	if file == "":
		return "The open scene was never saved. Create scenes with create_scene."
	record(file)
	var err := EditorInterface.save_scene()
	if err != OK:
		return "Could not save %s: %s" % [file, error_string(err)]
	touched_scenes.erase(file)
	return ""


## Saves every scene edited in this turn and returns to the one that was open.
func save_touched_scenes() -> PackedStringArray:
	var errors := PackedStringArray()
	if touched_scenes.is_empty():
		return errors
	var current := EditorInterface.get_edited_scene_root()
	var original := current.scene_file_path if current else ""
	for path: String in touched_scenes.keys():
		if path in EditorInterface.get_open_scenes():
			var error := await save_scene(path)
			if error != "":
				errors.append(error)
	touched_scenes.clear()
	if original != "" and ResourceLoader.exists(original):
		await edited_root(original)
	return errors


func save_project_settings() -> String:
	record("res://project.godot")
	var err := ProjectSettings.save()
	return "" if err == OK else "Could not save project.godot: %s" % error_string(err)
