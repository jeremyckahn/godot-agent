@tool
extends RefCounted
## Remembers the original content of every file the agent touches, grouped by user
## turn, so a turn can be undone even without version control.

const JsonUtil := preload("json_util.gd")
const MAX_FILE_BYTES := 64 * 1024 * 1024
const TEXT_EXTENSIONS := ["gd", "tscn", "tres", "cfg", "godot", "gdshader", "gdshaderinc", "json", "md", "txt", "svg", "cs", "csv", "import"]

var root := ""
var _turn := ""
var _seen := {}


func _init(p_root: String) -> void:
	root = p_root


func begin(session_id: String, turn_id: String) -> void:
	_turn = session_id.validate_filename().path_join(turn_id.validate_filename())
	_seen = _manifest(_turn)


## Snapshots [param path] (a file or a directory) before it is modified, created or
## deleted. Only the first call per turn matters.
func record(path: String) -> void:
	if _turn == "" or _seen.has(path):
		return
	if DirAccess.dir_exists_absolute(path):
		for file in DirAccess.get_files_at(path):
			record(path.path_join(file))
		for sub in DirAccess.get_directories_at(path):
			record(path.path_join(sub))
		return
	var entry := {"existed": FileAccess.file_exists(path), "blob": ""}
	var dir := root.path_join(_turn)
	DirAccess.make_dir_recursive_absolute(dir)
	if entry.existed:
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null or file.get_length() > MAX_FILE_BYTES:
			return
		file.close()
		entry.blob = "%d.bin" % _seen.size()
		if DirAccess.copy_absolute(path, dir.path_join(entry.blob)) != OK:
			return
	_seen[path] = entry
	var manifest := FileAccess.open(dir.path_join("manifest.json"), FileAccess.WRITE)
	if manifest:
		manifest.store_string(JsonUtil.stringify(_seen))


## Snapshots every text asset of the project. Used before running arbitrary code,
## whose side effects cannot be predicted.
func record_project(directory := "res://", limit := 4000) -> void:
	var stack := [directory]
	while not stack.is_empty() and _seen.size() < limit:
		var dir: String = stack.pop_back()
		for file in DirAccess.get_files_at(dir):
			if file.get_extension().to_lower() in TEXT_EXTENSIONS:
				record(dir.path_join(file))
		for sub in DirAccess.get_directories_at(dir):
			if not sub.begins_with(".") and not dir.path_join(sub).begins_with("res://addons/godot_agent"):
				stack.append(dir.path_join(sub))


## Paths whose content differs from the snapshot taken in [param turn_id].
func changed_files(session_id: String, turn_id: String) -> PackedStringArray:
	var out := PackedStringArray()
	var turn := session_id.validate_filename().path_join(turn_id.validate_filename())
	var manifest := _manifest(turn)
	for path: String in manifest:
		var exists := FileAccess.file_exists(path)
		if exists != manifest[path].existed:
			out.append(path)
		elif exists and FileAccess.get_md5(path) != FileAccess.get_md5(root.path_join(turn).path_join(manifest[path].blob)):
			out.append(path)
	return out


## Restores the files recorded in the given turns, which must be ordered oldest first.
## Returns the paths that were modified.
func revert(session_id: String, turn_ids: Array) -> PackedStringArray:
	var out := PackedStringArray()
	var reversed := turn_ids.duplicate()
	reversed.reverse()
	for turn_id: String in reversed:
		var turn := session_id.validate_filename().path_join(turn_id.validate_filename())
		var manifest := _manifest(turn)
		for path in changed_files(session_id, turn_id):
			if manifest[path].existed:
				DirAccess.make_dir_recursive_absolute(path.get_base_dir())
				DirAccess.copy_absolute(root.path_join(turn).path_join(manifest[path].blob), path)
			else:
				DirAccess.remove_absolute(path)
			if not path in out:
				out.append(path)
	return out


func delete_session(session_id: String) -> void:
	var dir := root.path_join(session_id.validate_filename())
	if session_id == "" or not DirAccess.dir_exists_absolute(dir):
		return
	for turn in DirAccess.get_directories_at(dir):
		for file in DirAccess.get_files_at(dir.path_join(turn)):
			DirAccess.remove_absolute(dir.path_join(turn).path_join(file))
		DirAccess.remove_absolute(dir.path_join(turn))
	DirAccess.remove_absolute(dir)


func _manifest(turn: String) -> Dictionary:
	var path := root.path_join(turn).path_join("manifest.json")
	if not FileAccess.file_exists(path):
		return {}
	var parsed := JsonUtil.parse(FileAccess.get_file_as_string(path))
	return parsed.value if parsed.ok and parsed.value is Dictionary else {}
