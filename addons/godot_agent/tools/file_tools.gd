@tool
extends "toolset.gd"
## Files and scripts.

const TEXT_REFERENCES := ["tscn", "tres", "gd", "gdshader", "gdshaderinc", "cfg", "json", "cs", "import", "md", "txt"]
const MAX_READ_BYTES := 4 * 1024 * 1024


func register(r: Registry) -> void:
	r.add("list_files", "read", "List project files. Start here to learn the project layout.", {
		"path": str_arg("Folder; default res://"),
		"pattern": str_arg("Optional wildcard on the file name, e.g. *.gd"),
	}, list_files, {"core": true})
	r.add("read_file", "read", "Read a text file, with line numbers.", {
		"path*": S, "offset": int_arg("First line, from 1"), "limit": int_arg("Number of lines; default 1000"),
	}, read_file, {"core": true})
	r.add("write_file", "edit", "Create or overwrite a text file. Scripts are checked for errors, and assets such as .svg are imported. Prefer edit_file for small changes.", {
		"path*": S, "content*": str_arg("Complete file content"),
	}, write_file, {"core": true, "preview": func(a): return _diff_preview(a.path, func(_old): return a.content)})
	r.add("edit_file", "edit", "Replace text in a file. old_text must match exactly one place, including indentation, unless replace_all is set.", {
		"path*": S, "old_text*": S, "new_text*": S, "replace_all": B,
	}, edit_file, {"core": true, "preview": func(a): return _diff_preview(a.path, func(old): return _replace(old, a).text)})
	r.add("delete_file", "edit", "Delete a file or folder.", {"path*": S}, delete_file, {"core": true})
	r.add("move_file", "edit", "Move or rename a file or folder, updating references to it across the project.", {
		"from*": S, "to*": S,
	}, move_file)
	r.add("search_files", "read", "Search file contents. Returns path:line: text.", {
		"query*": S, "regex": B, "path": str_arg("Folder to search; default res://"), "pattern": str_arg("File name wildcard, e.g. *.gd"),
	}, search_files, {"core": true})
	r.add("check_project", "read", "Report script errors and missing dependencies in all or the given scripts, scenes and resources.", {
		"paths": list_arg("Files to check; default everything outside addons"),
	}, check_project, {"core": true})


func list_files(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.get("path", "res://"))
	if target.error != "":
		return fail(target.error)
	if not DirAccess.dir_exists_absolute(target.path):
		return fail("Folder %s does not exist." % target.path)
	var lines := PackedStringArray()
	for path in ctx.walk(target.path):
		if path.get_extension() in ["import", "uid"]:
			continue
		if args.has("pattern") and not path.get_file().matchn(args.pattern):
			continue
		lines.append(path)
	if lines.is_empty():
		return ok("No files found.")
	if lines.size() > 500:
		return ok("\n".join(lines.slice(0, 500)) + "\n... %d more files; narrow the path or pattern." % (lines.size() - 500))
	return ok("\n".join(lines))


func read_file(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path)
	if target.error != "":
		return fail(target.error)
	if not FileAccess.file_exists(target.path):
		var same_name := Array(ctx.walk("res://")).filter(func(p): return p.get_file() == target.path.get_file())
		return fail("%s does not exist.%s" % [target.path, " Did you mean %s?" % ", ".join(same_name.slice(0, 5)) if not same_name.is_empty() else ""])
	var file := FileAccess.open(target.path, FileAccess.READ)
	if file == null:
		return fail("Could not read %s." % target.path)
	if file.get_length() > MAX_READ_BYTES:
		return fail("%s is too large to read (%d bytes). Use search_files." % [target.path, file.get_length()])
	var bytes := file.get_buffer(file.get_length())
	if bytes.slice(0, 8000).has(0):
		return fail("%s is a binary file. Use get_resource to inspect it, or take_screenshot with its path to view an image." % target.path)
	var lines := bytes.get_string_from_utf8().replace("\r\n", "\n").split("\n")
	var from := maxi(int(args.get("offset", 1)), 1)
	var to := mini(from + maxi(int(args.get("limit", 1000)), 1) - 1, lines.size())
	if from > lines.size():
		return fail("%s has only %d lines." % [target.path, lines.size()])
	var out := PackedStringArray()
	for i in range(from, to + 1):
		out.append("%d\t%s" % [i, lines[i - 1]])
	if to < lines.size():
		out.append("... (%d of %d lines shown)" % [to - from + 1, lines.size()])
	return ok("\n".join(out))


func write_file(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path, true)
	if target.error != "":
		return fail(target.error)
	if target.path.get_file() == "" or DirAccess.dir_exists_absolute(target.path):
		return fail("%s is a folder." % target.path)
	if target.path.get_extension().to_lower() in ["png", "jpg", "jpeg", "webp", "wav", "ogg", "mp3", "glb", "res", "scn", "ttf"]:
		return fail("%s is a binary format. Use create_image, create_sound or create_resource." % target.path)
	var existed := FileAccess.file_exists(target.path)
	var error := ctx.write_bytes(target.path, args.content.to_utf8_buffer())
	if error != "":
		return fail(error)
	return await _after_write(target.path, "%s %s (%d lines)." % ["Updated" if existed else "Created", target.path, args.content.count("\n") + 1])


func edit_file(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path, true)
	if target.error != "":
		return fail(target.error)
	if not FileAccess.file_exists(target.path):
		return fail("%s does not exist." % target.path)
	var old := FileAccess.get_file_as_string(target.path)
	var edit := _replace(old, args)
	if edit.error != "":
		return fail(edit.error)
	var error := ctx.write_bytes(target.path, edit.text.to_utf8_buffer())
	if error != "":
		return fail(error)
	return await _after_write(target.path, "Edited %s (%d replacement%s)%s." % [target.path, edit.count, "" if edit.count == 1 else "s", edit.note])


func _after_write(path: String, message: String) -> Dictionary:
	await ctx.sync_files([path])
	var extension := path.get_extension().to_lower()
	if extension == "gd":
		var problems := ctx.check_script(path)
		ctx.refresh_script_editor(path)
		if not problems.is_empty():
			return ok(message + "\nProblems found; fix them:\n" + "\n".join(problems))
		message += " No script errors."
	elif extension in ["tscn", "tres", "gdshader"]:
		var problems := _check_resource(path)
		if path in EditorInterface.get_open_scenes():
			EditorInterface.reload_scene_from_path(path)
		if not problems.is_empty():
			return ok(message + "\nProblems found; fix them:\n" + "\n".join(problems))
	return ok(message)


## Returns {text, count, note, error}.
static func _replace(source: String, args: Dictionary) -> Dictionary:
	var crlf := source.contains("\r\n")
	var text := source.replace("\r\n", "\n")
	var old: String = args.old_text.replace("\r\n", "\n")
	var new: String = args.new_text.replace("\r\n", "\n")
	var out := {"text": source, "count": 0, "note": "", "error": ""}
	if old == "":
		out.error = "old_text is empty. Use write_file to create a file."
		return out
	if old == new:
		out.error = "old_text and new_text are identical."
		return out
	var count := text.count(old)
	if count > 1 and not args.get("replace_all", false):
		out.error = "old_text occurs %d times. Include more surrounding lines to make it unique, or set replace_all." % count
		return out
	if count > 0:
		text = text.replace(old, new)
	else:
		var loose := _replace_ignoring_indent(text, old, new)
		if loose.error != "":
			out.error = loose.error
			return out
		text = loose.text
		count = 1
		out.note = ", matched ignoring whitespace differences"
	out.text = text.replace("\n", "\r\n") if crlf else text
	out.count = count
	return out


## Models often mix up tabs and spaces. If the lines match uniquely apart from their
## indentation, apply the edit using the file's own indentation.
static func _replace_ignoring_indent(text: String, old: String, new: String) -> Dictionary:
	var lines := text.split("\n")
	var wanted := Array(old.strip_edges(false, true).split("\n"))
	while not wanted.is_empty() and wanted[0].strip_edges() == "":
		wanted.pop_front()
	var matches := []
	for i in lines.size() - wanted.size() + 1:
		var same := not wanted.is_empty()
		for j in wanted.size():
			if lines[i + j].strip_edges() != wanted[j].strip_edges():
				same = false
				break
		if same:
			matches.append(i)
	if matches.size() != 1:
		var hint := ""
		var best := 0.6
		for i in lines.size():
			var score: float = lines[i].strip_edges().similarity(wanted[0].strip_edges()) if not wanted.is_empty() else 0.0
			if score > best:
				best = score
				hint = " Closest line is %d: %s" % [i + 1, lines[i].strip_edges()]
		return {"text": "", "error": "old_text was not found%s. Read the file again and copy the text exactly.%s" % [" uniquely" if matches.size() > 1 else "", hint]}
	var start: int = matches[0]
	var uses_tabs := lines[start].begins_with("\t") or text.contains("\n\t")
	var shift := _depth(lines[start]) - _depth(wanted[0])
	var replacement := PackedStringArray()
	for line in new.strip_edges(false, true).split("\n"):
		if line.strip_edges() == "":
			replacement.append("")
			continue
		var depth := maxi(_depth(line) + shift, 0)
		replacement.append(("\t" if uses_tabs else "    ").repeat(depth) + line.strip_edges(true, false))
	var result := lines.slice(0, start)
	if new.strip_edges() != "":
		result.append_array(replacement)
	result.append_array(lines.slice(start + wanted.size()))
	return {"text": "\n".join(result), "error": ""}


static func _depth(line: String) -> int:
	var tabs := 0
	var spaces := 0
	for c in line:
		if c == "\t":
			tabs += 1
		elif c == " ":
			spaces += 1
		else:
			break
	return tabs + roundi(spaces / 4.0)


func _diff_preview(raw_path: String, transform: Callable) -> Dictionary:
	var target := ctx.resolve_path(raw_path)
	var old := FileAccess.get_file_as_string(target.path) if FileAccess.file_exists(target.path) else ""
	return {"title": target.path, "diff": {"old": old, "new": transform.call(old)}}


func delete_file(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path, true)
	if target.error != "":
		return fail(target.error)
	var path: String = target.path
	var is_dir := DirAccess.dir_exists_absolute(path)
	if not is_dir and not FileAccess.file_exists(path):
		return fail("%s does not exist." % path)
	ctx.record(path)
	var users := _find_references(path) if not is_dir else PackedStringArray()
	if path in EditorInterface.get_open_scenes():
		await ctx.edited_root(path)
		EditorInterface.close_scene()
	ctx.touched_scenes.erase(path)
	var err := _remove_tree(path) if is_dir else DirAccess.remove_absolute(path)
	if err != OK:
		return fail("Could not delete %s: %s" % [path, error_string(err)])
	for side in [".import", ".uid"]:
		if FileAccess.file_exists(path + side):
			DirAccess.remove_absolute(path + side)
	await ctx.sync_files([path])
	return ok("Deleted %s.%s" % [path, " It is still referenced by: %s" % ", ".join(users) if not users.is_empty() else ""])


static func _remove_tree(path: String) -> Error:
	var dir := DirAccess.open(path)
	if dir == null:
		return DirAccess.get_open_error()
	dir.include_hidden = true
	for file in dir.get_files():
		var err := dir.remove(file)
		if err != OK:
			return err
	for sub in dir.get_directories():
		# Never follow links out of the project.
		var err := dir.remove(sub) if dir.is_link(sub) else _remove_tree(path.path_join(sub))
		if err != OK:
			return err
	return DirAccess.remove_absolute(path)


func _find_references(path: String) -> PackedStringArray:
	var out := PackedStringArray()
	for file in ctx.walk("res://"):
		if file != path and file.get_extension() in TEXT_REFERENCES and not file.ends_with(path.get_file() + ".import") \
				and FileAccess.get_file_as_string(file).contains("\"%s\"" % path):
			out.append(file)
	return out


func move_file(args: Dictionary) -> Dictionary:
	var from := ctx.resolve_path(args.from, true)
	var to := ctx.resolve_path(args.to, true)
	if from.error != "" or to.error != "":
		return fail(from.error if from.error != "" else to.error)
	var is_dir := DirAccess.dir_exists_absolute(from.path)
	if not is_dir and not FileAccess.file_exists(from.path):
		return fail("%s does not exist." % from.path)
	if DirAccess.dir_exists_absolute(to.path) and not is_dir:
		to.path = to.path.path_join(from.path.get_file())
	if FileAccess.file_exists(to.path) or DirAccess.dir_exists_absolute(to.path):
		return fail("%s already exists." % to.path)
	if to.path.begins_with(from.path + "/"):
		return fail("A folder cannot be moved into itself.")
	# Unsaved scene edits would be lost once references are rewritten on disk.
	await ctx.save_touched_scenes()
	ctx.record(from.path)
	if is_dir:
		for file in ctx.walk(from.path):
			ctx.record(to.path + file.trim_prefix(from.path))
	else:
		ctx.record(to.path)
	DirAccess.make_dir_recursive_absolute(to.path.get_base_dir())
	var err := DirAccess.rename_absolute(from.path, to.path)
	if err != OK:
		return fail("Could not move: %s" % error_string(err))
	for side in [".import", ".uid"]:
		if FileAccess.file_exists(from.path + side):
			DirAccess.rename_absolute(from.path + side, to.path + side)

	var updated := PackedStringArray()
	var boundary := RegEx.create_from_string(_escape(from.path) + ("(?=/)" if is_dir else "(?![\\w./-])"))
	for file in ctx.walk("res://"):
		if not file.get_extension() in TEXT_REFERENCES:
			continue
		var text := FileAccess.get_file_as_string(file)
		if text.contains(from.path):
			var changed := boundary.sub(text, to.path.replace("$", "$$"), true)
			if changed != text:
				ctx.write_bytes(file, changed.to_utf8_buffer())
				updated.append(file)
	var settings_changed := false
	for property in ProjectSettings.get_property_list():
		var value: Variant = ProjectSettings.get_setting(property.name) if ProjectSettings.has_setting(property.name) else null
		if value is String and value.contains(from.path):
			var replaced := boundary.sub(value, to.path.replace("$", "$$"), true)
			if replaced != value:
				ProjectSettings.set_setting(property.name, replaced)
				settings_changed = true
	if settings_changed:
		ctx.save_project_settings()
		updated.append("project.godot")
	await ctx.sync_files([from.path, to.path] + Array(updated))
	EditorInterface.get_resource_filesystem().scan()
	await ctx.wait_until_idle()
	for file in updated:
		if file in EditorInterface.get_open_scenes():
			EditorInterface.reload_scene_from_path(file)
	return ok("Moved %s to %s.%s" % [from.path, to.path, " Updated references in: %s" % ", ".join(updated) if not updated.is_empty() else ""])


static func _escape(text: String) -> String:
	return RegEx.create_from_string("[.*+?^${}()|\\[\\]\\\\]").sub(text, "\\$0", true)


func search_files(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.get("path", "res://"))
	if target.error != "":
		return fail(target.error)
	var regex := RegEx.new()
	if regex.compile(args.query if args.get("regex", false) else "(?i)" + _escape(args.query), false) != OK:
		return fail("Invalid regular expression.")
	var files := PackedStringArray([target.path]) if FileAccess.file_exists(target.path) else ctx.walk(target.path)
	var out := PackedStringArray()
	for path in files:
		if path.get_extension() in ["import", "uid"] or args.has("pattern") and not path.get_file().matchn(args.pattern):
			continue
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null or file.get_length() > MAX_READ_BYTES:
			continue
		var bytes := file.get_buffer(file.get_length())
		if bytes.slice(0, 1000).has(0):
			continue
		var lines := bytes.get_string_from_utf8().split("\n")
		for i in lines.size():
			if regex.search(lines[i]):
				out.append("%s:%d: %s" % [path, i + 1, lines[i].strip_edges().left(200)])
				if out.size() >= 200:
					return ok("\n".join(out) + "\n... more matches; narrow the search.")
	return ok("\n".join(out) if not out.is_empty() else "No matches.")


func check_project(args: Dictionary) -> Dictionary:
	var paths := PackedStringArray()
	if args.get("paths", []).is_empty():
		for path in ctx.walk("res://"):
			if not path.begins_with("res://addons/"):
				paths.append(path)
	else:
		for raw in args.paths:
			var target := ctx.resolve_path(raw)
			if target.error != "":
				return fail(target.error)
			if not FileAccess.file_exists(target.path):
				return fail("%s does not exist." % target.path)
			paths.append(target.path)
	var problems := PackedStringArray()
	var checked := 0
	for path in paths:
		var found := PackedStringArray()
		match path.get_extension().to_lower():
			"gd":
				# Reloading a script that is active in the editor would disturb it for nothing.
				var shared: Variant = ResourceLoader.load(path)
				if not (shared is GDScript and shared.is_tool() and shared.can_instantiate()):
					found = ctx.check_script(path)
			"tscn", "tres", "gdshader": found = _check_resource(path)
			_: continue
		checked += 1
		for problem in found:
			if not problem in problems:
				problems.append(problem)
	var main := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if args.get("paths", []).is_empty():
		if main == "":
			problems.append("No main scene is set (application/run/main_scene).")
		elif not ResourceLoader.exists(main):
			problems.append("The main scene %s does not exist." % main)
	if problems.is_empty():
		return ok("Checked %d files; no problems found." % checked)
	return ok("Checked %d files. Problems:\n%s" % [checked, "\n".join(problems)])


func _check_resource(path: String) -> PackedStringArray:
	var problems := PackedStringArray()
	for dependency in ResourceLoader.get_dependencies(path):
		var target := dependency.get_slice("::", 2) if dependency.contains("::") else dependency
		if target != "" and not ResourceLoader.exists(target):
			problems.append("%s: missing dependency %s" % [path, target])
	if not problems.is_empty():
		return problems
	var mark := ctx.log.mark() if ctx.log else 0
	var resource := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if ctx.log:
		for entry in ctx.log.since(mark):
			if entry.level == "error":
				problems.append("%s: %s%s" % [path, entry.text, " (line %d)" % entry.line if entry.file == path else ""])
	if resource == null and problems.is_empty():
		problems.append("%s could not be loaded." % path)
	elif resource is Shader:
		# Reading the parameter list forces the shader to compile.
		mark = ctx.log.mark() if ctx.log else 0
		resource.get_shader_uniform_list()
		if ctx.log:
			for entry in ctx.log.since(mark):
				if entry.level == "error":
					problems.append("%s line %d: %s" % [path, entry.line, entry.text])
	return problems
