@tool
extends RefCounted
## Persists conversations as one JSON file per session.

const JsonUtil := preload("json_util.gd")

var directory := ""


func _init(p_directory: String) -> void:
	directory = p_directory


static func new_session() -> Dictionary:
	var now := Time.get_unix_time_from_system()
	return {
		"id": "%s-%04x" % [Time.get_datetime_string_from_system().replace(":", "").replace("T", "-"), randi() & 0xffff],
		"title": "", "created": now, "updated": now, "system": "", "messages": [], "plan": [],
		"usage": {"input": 0, "output": 0, "cached": 0},
	}


func save(session: Dictionary) -> Error:
	if session.messages.is_empty():
		return OK
	session.updated = Time.get_unix_time_from_system()
	DirAccess.make_dir_recursive_absolute(directory)
	var path := _path(session.id)
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JsonUtil.stringify(session))
	file.close()
	return DirAccess.rename_absolute(path + ".tmp", path)


func load_session(id: String) -> Dictionary:
	var parsed := JsonUtil.parse(FileAccess.get_file_as_string(_path(id)))
	if not parsed.ok or not parsed.value is Dictionary or not parsed.value.get("messages") is Array:
		return {}
	var session := new_session()
	session.merge(parsed.value, true)
	return session


## Returns [{id, title, updated}] sorted by most recent first.
func list_sessions() -> Array:
	var out := []
	for file in DirAccess.get_files_at(directory) if DirAccess.dir_exists_absolute(directory) else PackedStringArray():
		if file.get_extension() != "json":
			continue
		var session := load_session(file.get_basename())
		if not session.is_empty():
			out.append({"id": session.id, "title": session.title, "updated": session.updated})
	out.sort_custom(func(a, b): return a.updated > b.updated)
	return out


func delete_session(id: String) -> void:
	DirAccess.remove_absolute(_path(id))


func _path(id: String) -> String:
	return directory.path_join(id.validate_filename() + ".json")
