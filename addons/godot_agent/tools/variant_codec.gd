@tool
extends RefCounted
## Converts between JSON values written by a model and typed Godot properties.

const JsonUtil := preload("../core/json_util.gd")
const Renames := preload("class_renames.gd")

const BUILTIN_SIZES := {
	TYPE_VECTOR2: 2, TYPE_VECTOR2I: 2, TYPE_VECTOR3: 3, TYPE_VECTOR3I: 3, TYPE_VECTOR4: 4, TYPE_VECTOR4I: 4,
	TYPE_RECT2: 4, TYPE_RECT2I: 4, TYPE_PLANE: 4, TYPE_QUATERNION: 4, TYPE_AABB: 6,
}
const PACKED_ELEMENTS := {
	TYPE_PACKED_BYTE_ARRAY: TYPE_INT, TYPE_PACKED_INT32_ARRAY: TYPE_INT, TYPE_PACKED_INT64_ARRAY: TYPE_INT,
	TYPE_PACKED_FLOAT32_ARRAY: TYPE_FLOAT, TYPE_PACKED_FLOAT64_ARRAY: TYPE_FLOAT, TYPE_PACKED_STRING_ARRAY: TYPE_STRING,
	TYPE_PACKED_VECTOR2_ARRAY: TYPE_VECTOR2, TYPE_PACKED_VECTOR3_ARRAY: TYPE_VECTOR3,
	TYPE_PACKED_VECTOR4_ARRAY: TYPE_VECTOR4, TYPE_PACKED_COLOR_ARRAY: TYPE_COLOR,
}
const COMPONENTS := {
	TYPE_VECTOR2: ["x", "y"], TYPE_VECTOR2I: ["x", "y"], TYPE_VECTOR3: ["x", "y", "z"], TYPE_VECTOR3I: ["x", "y", "z"],
	TYPE_VECTOR4: ["x", "y", "z", "w"], TYPE_VECTOR4I: ["x", "y", "z", "w"], TYPE_QUATERNION: ["x", "y", "z", "w"],
	TYPE_COLOR: ["r", "g", "b", "a", "h", "s", "v"], TYPE_RECT2: ["position", "size", "end"], TYPE_RECT2I: ["position", "size", "end"],
	TYPE_AABB: ["position", "size", "end"], TYPE_PLANE: ["x", "y", "z", "d", "normal"], TYPE_BASIS: ["x", "y", "z"],
	TYPE_TRANSFORM2D: ["x", "y", "origin"], TYPE_TRANSFORM3D: ["basis", "origin"],
}


## Converts [param value] to something JSON can represent.
static func to_json(value: Variant, depth := 3) -> Variant:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return value
		TYPE_FLOAT:
			return snappedf(value, 0.0001)
		TYPE_STRING_NAME, TYPE_NODE_PATH:
			return str(value)
		TYPE_COLOR:
			return "#" + value.to_html(value.a < 1.0)
		TYPE_VECTOR2, TYPE_VECTOR2I:
			return [to_json(value.x), to_json(value.y)]
		TYPE_VECTOR3, TYPE_VECTOR3I:
			return [to_json(value.x), to_json(value.y), to_json(value.z)]
		TYPE_VECTOR4, TYPE_VECTOR4I, TYPE_QUATERNION:
			return [to_json(value.x), to_json(value.y), to_json(value.z), to_json(value.w)]
		TYPE_RECT2, TYPE_RECT2I:
			return to_json(value.position) + to_json(value.size)
		TYPE_AABB:
			return to_json(value.position) + to_json(value.size)
		TYPE_ARRAY:
			return value.slice(0, 200).map(func(v): return to_json(v, depth - 1))
		TYPE_DICTIONARY:
			var out := {}
			for key in value:
				out[str(to_json(key))] = to_json(value[key], depth - 1)
			return out
		TYPE_OBJECT:
			return _object_to_json(value, depth)
	if PACKED_ELEMENTS.has(typeof(value)):
		if value.size() > 200:
			return "<%s with %d items>" % [type_string(typeof(value)), value.size()]
		return Array(value).map(func(v): return to_json(v))
	return var_to_str(value) if not value is Callable and not value is Signal and not value is RID else str(value)


static func _object_to_json(object: Object, depth: int) -> Variant:
	if not is_instance_valid(object):
		return null
	if object is Resource:
		if object.resource_path != "" and not object.resource_path.contains("::"):
			return object.resource_path
		if depth <= 0:
			return "<%s>" % object.get_class()
		var out := {"type": object.get_class()}
		out.merge(changed_properties(object, depth - 1))
		return out
	if object is Node and object.is_inside_tree():
		return "<%s %s>" % [object.get_class(), object.get_path()]
	return "<%s>" % object.get_class()


## Stored properties that differ from the class defaults, as JSON values.
static func changed_properties(object: Object, depth := 2) -> Dictionary:
	var out := {}
	for property in object.get_property_list():
		if not property.usage & PROPERTY_USAGE_STORAGE or property.name in ["script", "resource_local_to_scene", "resource_name", "resource_path"]:
			continue
		var value: Variant = object.get(property.name)
		var default: Variant = ClassDB.class_get_property_default_value(object.get_class(), property.name)
		if default == null and object.get_script() is Script:
			default = object.get_script().get_property_default_value(property.name)
		if value == null or typeof(value) == typeof(default) and value == default:
			continue
		if default == null and (value is Array or value is Dictionary or value is String) and value.is_empty():
			continue
		out[property.name] = to_json(value, depth)
	return out


## Works out what must be assigned to set [param path] (e.g. "position", "position:x",
## "shape:size", "metadata/tag") on [param object].
## Returns {object, property, value, error}.
static func resolve(object: Object, path: String, json: Variant, scene_root: Node = null) -> Dictionary:
	var result := {"object": object, "property": "", "value": null, "error": ""}
	var parts := path.split(":", false)
	if parts.is_empty():
		result.error = "The property name is empty."
		return result
	for i in parts.size():
		var name := parts[i]
		var info := find_property(object, name)
		if info.is_empty():
			if name.begins_with("metadata/"):
				info = {"name": name, "type": TYPE_NIL, "hint": 0, "hint_string": "", "class_name": &""}
			else:
				result.error = _unknown_property(object, name)
				return result
		result.object = object
		result.property = name
		if i == parts.size() - 1:
			var converted := from_json(json, info, object.get(name) if not name.begins_with("metadata/") else null, object, scene_root)
			result.value = converted.value
			result.error = ("%s: %s" % [path, converted.error]) if converted.error != "" else ""
			return result
		var current: Variant = object.get(name)
		if current is Object:
			object = current
			continue
		if current == null:
			result.error = "%s is empty, so '%s' cannot be set. Assign it first." % [name, path]
			return result
		# A component of a built-in value, such as position:x.
		var changed := _set_component(current, parts.slice(i + 1), json, scene_root)
		result.value = changed.value
		result.error = ("%s: %s" % [path, changed.error]) if changed.error != "" else ""
		return result
	return result


## Returns a copy of [param value] with the nested component at [param keys] replaced.
static func _set_component(value: Variant, keys: PackedStringArray, json: Variant, scene_root: Node) -> Dictionary:
	if keys.is_empty():
		return from_json(json, {"type": typeof(value)}, value, null, scene_root)
	var key: Variant = keys[0]
	var copy: Variant = value.duplicate() if value is Dictionary or value is Array else value
	if value is Array:
		if not key.is_valid_int() or int(key) < 0 or int(key) >= value.size():
			return _err("index '%s' is out of range." % key)
		key = int(key)
	elif value is Dictionary:
		if keys.size() == 1 and not value.has(key):
			copy[key] = _plain(json)
			return _ok(copy)
		if not value.has(key):
			return _err("there is no key '%s'." % key)
	elif not key in COMPONENTS.get(typeof(value), []):
		return _err("%s has no component '%s'." % [type_string(typeof(value)), key])
	var inner := _set_component(copy[key], keys.slice(1), json, scene_root)
	if inner.error != "":
		return inner
	copy[key] = inner.value
	return _ok(copy)


static func find_property(object: Object, name: String) -> Dictionary:
	for property in object.get_property_list():
		if property.name == name and not property.usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			return property
	return {}


static func _unknown_property(object: Object, name: String) -> String:
	var candidates := []
	for property in object.get_property_list():
		if property.usage & (PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_STORAGE | PROPERTY_USAGE_SCRIPT_VARIABLE):
			var score: float = property.name.similarity(name)
			if property.name.get_file() == name or property.name.contains(name):
				score += 0.5
			if score > 0.35:
				candidates.append([score, property.name])
	candidates.sort_custom(func(a, b): return a[0] > b[0])
	var text := "%s has no property '%s'." % [object.get_class(), name]
	if not candidates.is_empty():
		text += " Similar: %s." % ", ".join(candidates.slice(0, 5).map(func(c): return c[1]))
	if name in ["shape", "shapes", "collision_shape"] and (object is CollisionObject2D or object is CollisionObject3D):
		return text + " Add a %s child and set its shape property." % ("CollisionShape2D" if object is CollisionObject2D else "CollisionShape3D")
	if object.get_script() == null:
		text += " If it is an exported script variable, attach the script first."
	return text


## Converts a JSON value to the type described by [param info] (a property list entry).
## Returns {value, error}.
static func from_json(json: Variant, info: Dictionary, current: Variant = null, owner: Object = null, scene_root: Node = null) -> Dictionary:
	var type: int = info.get("type", TYPE_NIL)
	var hint: int = info.get("hint", 0)
	var hint_string: String = info.get("hint_string", "")
	if type == TYPE_NIL:
		return _ok(_plain(json))
	if type != TYPE_OBJECT and type != TYPE_STRING and type != TYPE_STRING_NAME and type != TYPE_NODE_PATH and json is String:
		# Godot literals such as "Vector2(1, 2)" are accepted anywhere.
		if json.contains("(") or json.contains("["):
			var literal: Variant = _parse_literal(json)
			if typeof(literal) == type:
				return _ok(literal)
			if literal is Array:
				json = literal
	match type:
		TYPE_BOOL:
			if json is bool:
				return _ok(json)
			if json is float or json is int:
				return _ok(json != 0)
			if json is String and json.to_lower() in ["true", "false"]:
				return _ok(json.to_lower() == "true")
		TYPE_INT:
			if json is float or json is int:
				return _ok(int(json))
			if json is bool:
				return _ok(1 if json else 0)
			if json is String and json.is_valid_float():
				return _ok(int(json.to_float()))
			if hint == PROPERTY_HINT_FLAGS:
				return _flags(json, hint_string)
			if hint == PROPERTY_HINT_ENUM and json is String:
				return _enum_value(json, hint_string)
		TYPE_FLOAT:
			if json is float or json is int:
				return _ok(float(json))
			if json is String and json.is_valid_float():
				return _ok(json.to_float())
		TYPE_STRING:
			return _ok(json if json is String else JsonUtil.stringify(json))
		TYPE_STRING_NAME:
			return _ok(StringName(str(json)))
		TYPE_NODE_PATH:
			return _ok(NodePath(str(json) if json != null else ""))
		TYPE_COLOR:
			return _color(json)
		TYPE_TRANSFORM2D, TYPE_TRANSFORM3D, TYPE_BASIS:
			return _transform(json, type)
		TYPE_OBJECT:
			return _object(json, info, owner, scene_root)
		TYPE_DICTIONARY:
			if json is Dictionary:
				var dict := {}
				if current is Dictionary and current.is_typed():
					dict = current.duplicate()
					dict.clear()
				for key in json:
					var typed_key: Variant = key
					if dict.is_typed_key():
						var k := from_json(key, {"type": dict.get_typed_key_builtin()})
						if k.error != "":
							return k
						typed_key = k.value
					if dict.is_typed_value():
						var v := from_json(json[key], {"type": dict.get_typed_value_builtin(), "hint_string": str(dict.get_typed_value_class_name())}, null, owner, scene_root)
						if v.error != "":
							return v
						dict[typed_key] = v.value
					else:
						dict[typed_key] = _plain(json[key])
				return _ok(dict)
		TYPE_ARRAY:
			if json is Array:
				return _array(json, current, owner, scene_root)
	if BUILTIN_SIZES.has(type):
		return _vector(json, type)
	if PACKED_ELEMENTS.has(type):
		if json is Array:
			var items := []
			for item in json:
				var element := from_json(item, {"type": PACKED_ELEMENTS[type]})
				if element.error != "":
					return element
				items.append(element.value)
			return _ok(type_convert(items, type))
	return _err("expected %s, got %s." % [type_string(type), JsonUtil.stringify(json).left(80)])


static func _ok(value: Variant) -> Dictionary:
	return {"value": value, "error": ""}


static func _err(message: String) -> Dictionary:
	return {"value": null, "error": message}


## Untyped destination: keep JSON values, but use ints for whole numbers.
static func _plain(json: Variant) -> Variant:
	return JsonUtil.normalize(json)


## Evaluates a Godot literal without instantiating objects.
static func _parse_literal(text: String) -> Variant:
	if text.contains("Object") or text.contains("Resource"):
		return null
	var expression := Expression.new()
	if not RegEx.create_from_string("^\\s*[A-Za-z0-9_]*\\s*[(\\[][-+0-9eE.,\\s()\\[\\]A-Za-z\"']*[)\\]]\\s*$").search(text):
		return null
	return str_to_var(text) if RegEx.create_from_string("^\\s*(\\[|(Vector|Rect|Transform|Color|Basis|Quaternion|Plane|AABB|Projection|Packed))").search(text) else null


static func _vector(json: Variant, type: int) -> Dictionary:
	var size: int = BUILTIN_SIZES[type]
	var numbers := []
	if json is Array:
		for item in json: # Rects may be written [[x, y], [w, h]].
			if item is Array:
				numbers.append_array(item)
			else:
				numbers.append(item)
	elif json is Dictionary:
		if json.has("position") and json.has("size"):
			return _vector([json.position, json.size], type)
		for key in ["x", "y", "z", "w"] if size <= 4 and not type in [TYPE_RECT2, TYPE_RECT2I] else ["x", "y", "w", "h"]:
			if json.has(key):
				numbers.append(json[key])
			elif json.has({"w": "width", "h": "height"}.get(key, "")):
				numbers.append(json[{"w": "width", "h": "height"}[key]])
	elif json is float or json is int:
		if size <= 3:
			for i in size:
				numbers.append(json)
	elif json is String:
		var cleaned: String = json.strip_edges().trim_prefix("(").trim_suffix(")")
		numbers = Array(cleaned.split_floats(",")) if cleaned.contains(",") else []
	if numbers.size() != size or not numbers.all(func(n): return n is float or n is int):
		return _err("expected an array of %d numbers for %s, got %s." % [size, type_string(type), JsonUtil.stringify(json).left(80)])
	var n := numbers
	match type:
		TYPE_VECTOR2: return _ok(Vector2(n[0], n[1]))
		TYPE_VECTOR2I: return _ok(Vector2i(int(n[0]), int(n[1])))
		TYPE_VECTOR3: return _ok(Vector3(n[0], n[1], n[2]))
		TYPE_VECTOR3I: return _ok(Vector3i(int(n[0]), int(n[1]), int(n[2])))
		TYPE_VECTOR4: return _ok(Vector4(n[0], n[1], n[2], n[3]))
		TYPE_VECTOR4I: return _ok(Vector4i(int(n[0]), int(n[1]), int(n[2]), int(n[3])))
		TYPE_RECT2: return _ok(Rect2(n[0], n[1], n[2], n[3]))
		TYPE_RECT2I: return _ok(Rect2i(int(n[0]), int(n[1]), int(n[2]), int(n[3])))
		TYPE_PLANE: return _ok(Plane(n[0], n[1], n[2], n[3]))
		TYPE_QUATERNION: return _ok(Quaternion(n[0], n[1], n[2], n[3]).normalized())
	return _ok(AABB(Vector3(n[0], n[1], n[2]), Vector3(n[3], n[4], n[5])))


static func _color(json: Variant) -> Dictionary:
	if json is String:
		var text: String = json.strip_edges()
		var marker := Color(-1, -1, -1, -1)
		var color := Color.from_string(text, marker)
		if color != marker:
			return _ok(color)
	elif json is Array and json.size() in [3, 4] and json.all(func(n): return n is float or n is int):
		return _ok(Color(json[0], json[1], json[2], json[3] if json.size() == 4 else 1.0))
	elif json is Dictionary and json.has("r"):
		return _ok(Color(json.r, json.get("g", 0), json.get("b", 0), json.get("a", 1)))
	return _err("expected a color such as \"#ff8800\", \"red\" or [1, 0.5, 0], got %s." % JsonUtil.stringify(json).left(80))


## Accepts {origin, rotation (degrees), scale} or the flat component list.
static func _transform(json: Variant, type: int) -> Dictionary:
	if json is Dictionary:
		if type == TYPE_TRANSFORM2D:
			var origin := _vector(json.get("origin", json.get("position", [0, 0])), TYPE_VECTOR2)
			var scale := _vector(json.get("scale", [1, 1]), TYPE_VECTOR2)
			if origin.error == "" and scale.error == "":
				return _ok(Transform2D(deg_to_rad(float(json.get("rotation", 0))), scale.value, 0.0, origin.value))
		else:
			var angles := _vector(json.get("rotation", [0, 0, 0]), TYPE_VECTOR3)
			var scale3 := _vector(json.get("scale", [1, 1, 1]), TYPE_VECTOR3)
			var origin3 := _vector(json.get("origin", json.get("position", [0, 0, 0])), TYPE_VECTOR3)
			if angles.error == "" and scale3.error == "" and origin3.error == "":
				var rad: Vector3 = angles.value * (PI / 180.0)
				var basis := Basis.from_euler(rad) * Basis.from_scale(scale3.value)
				return _ok(basis if type == TYPE_BASIS else Transform3D(basis, origin3.value))
	elif json is Array and json.all(func(n): return n is float or n is int):
		var n: Array = json
		if type == TYPE_TRANSFORM2D and n.size() == 6:
			return _ok(Transform2D(Vector2(n[0], n[1]), Vector2(n[2], n[3]), Vector2(n[4], n[5])))
		if type == TYPE_TRANSFORM3D and n.size() == 12 or type == TYPE_BASIS and n.size() == 9:
			var b := Basis(Vector3(n[0], n[3], n[6]), Vector3(n[1], n[4], n[7]), Vector3(n[2], n[5], n[8]))
			return _ok(b if type == TYPE_BASIS else Transform3D(b, Vector3(n[9], n[10], n[11])))
	return _err("expected {\"origin\": ..., \"rotation\": degrees, \"scale\": ...} for %s." % type_string(type))


static func _normalize_name(text: String) -> String:
	return text.to_lower().replace(" ", "").replace("_", "").replace("-", "")


static func _enum_value(name: String, hint_string: String) -> Dictionary:
	var next := 0
	var names := PackedStringArray()
	var wanted := _normalize_name(name.get_slice(".", name.get_slice_count(".") - 1))
	var partial := []
	for option in hint_string.split(","):
		var label := option.get_slice(":", 0)
		if option.contains(":"):
			next = int(option.get_slice(":", 1))
		var normalized := _normalize_name(label)
		if normalized == wanted:
			return _ok(next)
		# Constants carry a prefix: HORIZONTAL_ALIGNMENT_CENTER is labelled "Center".
		if wanted.ends_with(normalized) and normalized != "":
			partial.append([normalized.length(), next])
		names.append(label)
		next += 1
	if not partial.is_empty():
		partial.sort_custom(func(a, b): return a[0] > b[0])
		return _ok(partial[0][1])
	return _err("unknown option '%s'. Options: %s." % [name, ", ".join(names)])


static func _flags(json: Variant, hint_string: String) -> Dictionary:
	var names: Array = json if json is Array else Array(str(json).split(","))
	var total := 0
	for name in names:
		if name is float or name is int:
			total |= int(name)
			continue
		var found := false
		var options := hint_string.split(",")
		for i in options.size():
			if _normalize_name(options[i].get_slice(":", 0)) == _normalize_name(str(name)):
				total |= int(options[i].get_slice(":", 1)) if options[i].contains(":") else 1 << i
				found = true
		if not found:
			return _err("unknown flag '%s'. Flags: %s." % [name, hint_string])
	return _ok(total)


static func _array(json: Array, current: Variant, owner: Object, scene_root: Node) -> Dictionary:
	if not current is Array or not current.is_typed():
		return _ok(json.map(_plain))
	var element_info := {
		"type": current.get_typed_builtin(), "hint": 0,
		"hint_string": str(current.get_typed_class_name()), "class_name": current.get_typed_class_name(),
	}
	if element_info.type == TYPE_OBJECT and current.get_typed_script() is Script:
		element_info.hint_string = current.get_typed_script().get_global_name()
	var out := []
	for item in json:
		var element := from_json(item, element_info, null, owner, scene_root)
		if element.error != "":
			return element
		out.append(element.value)
	return _ok(Array(out, current.get_typed_builtin(), current.get_typed_class_name(), current.get_typed_script()))


static func _object(json: Variant, info: Dictionary, owner: Object, scene_root: Node) -> Dictionary:
	if json == null or json is String and json == "":
		return _ok(null)
	var expected: String = info.get("hint_string", "")
	if expected == "" or expected.contains("/"):
		expected = str(info.get("class_name", ""))
	if info.get("hint", 0) == PROPERTY_HINT_NODE_TYPE or ClassDB.is_parent_class(expected.get_slice(",", 0), "Node"):
		var node: Node = null
		if json is String:
			if scene_root:
				node = scene_root if json == "." else scene_root.get_node_or_null(json)
			if node == null and owner is Node:
				node = owner.get_node_or_null(json)
		return _ok(node) if node else _err("no node at path '%s'." % str(json))
	var made := make_resource(json, scene_root)
	if made.error != "":
		return made
	if expected != "" and made.value is Resource and not _matches(made.value, expected):
		return _err("expects %s, got %s." % [expected.replace(",", " or "), made.value.get_class()])
	return made


static func _matches(resource: Resource, expected: String) -> bool:
	for option in expected.split(","):
		option = option.strip_edges()
		if option.begins_with("-"):
			continue
		if not ClassDB.class_exists(option):
			var script: Script = resource.get_script()
			while script:
				if script.get_global_name() == option:
					return true
				script = script.get_base_script()
		elif resource.is_class(option):
			return true
	return false


## Loads "res://..." or builds {"type": "ClassName", property: value, ...}.
static func make_resource(json: Variant, scene_root: Node = null) -> Dictionary:
	if json is String:
		if json.begins_with("res://") or json.begins_with("uid://") or json.begins_with("user://"):
			if not ResourceLoader.exists(json):
				return _err("resource '%s' does not exist." % json)
			var loaded := load(json)
			return _ok(loaded) if loaded else _err("resource '%s' could not be loaded." % json)
		json = {"type": json.trim_suffix(".new()")}
	if not json is Dictionary:
		return _err("expected \"res://path\" or {\"type\": \"ClassName\", ...}.")
	if json.has("path") and not json.has("type"):
		return make_resource(json.path)
	var type := Renames.current(str(json.get("type", "")))
	var resource: Resource = null
	if ClassDB.class_exists(type):
		if not ClassDB.is_parent_class(type, "Resource") or not ClassDB.can_instantiate(type):
			return _err("'%s' is not a resource that can be created." % type)
		resource = ClassDB.instantiate(type)
	else:
		for entry in ProjectSettings.get_global_class_list():
			if entry["class"] == type:
				var instance: Variant = load(entry.path).new()
				if instance is Resource:
					resource = instance
	if resource == null:
		return _err("unknown resource type '%s'. Use \"res://path\" or {\"type\": \"ClassName\", ...}." % type)
	for key in json:
		if key == "type":
			continue
		var error := assign(resource, str(key), json[key], scene_root)
		if error != "":
			return _err("%s: %s" % [type, error])
	return _ok(resource)


## Sets a property immediately. Returns an error message or "".
static func assign(object: Object, path: String, json: Variant, scene_root: Node = null) -> String:
	var target := resolve(object, path, json, scene_root)
	if target.error != "":
		return target.error
	target.object.set(target.property, target.value)
	return ""
