@tool
extends RefCounted
## Holds tool definitions and validates arguments against their schemas.
##
## Categories drive the permission system:
##   read     inspects only, never asks
##   edit     changes project files or scenes (covered by checkpoints)
##   run      starts or controls the game
##   execute  runs arbitrary code or commands, or accesses the network

const JsonUtil := preload("../core/json_util.gd")

var tools := {}


## [param properties] maps argument names to JSON Schema fragments. A trailing "*" on the
## name marks it as required. Options: core (kept in the compact toolset), preview
## (Callable(args) -> {title?, diff?: {path, old, new}, code?}).
func add(name: String, category: String, description: String, properties: Dictionary, handler: Callable, options := {}) -> void:
	var schema := {"type": "object", "properties": {}, "required": []}
	for key: String in properties:
		var clean := key.trim_suffix("*")
		schema.properties[clean] = properties[key]
		if clean != key:
			schema.required.append(clean)
	tools[name] = {
		"name": name, "category": category, "description": description, "parameters": schema,
		"handler": handler, "core": options.get("core", false), "preview": options.get("preview", Callable()),
	}


func definitions(core_only := false) -> Array:
	var out := []
	for tool in tools.values():
		if tool.core or not core_only:
			out.append({"name": tool.name, "description": tool.description, "parameters": tool.parameters})
	return out


## Returns {args, error}. Forgiving about types, because models routinely send "5" for 5
## or a JSON string for an object, but strict about missing and unknown arguments.
func validate(tool: Dictionary, input: Dictionary) -> Dictionary:
	var properties: Dictionary = tool.parameters.properties
	var args := {}
	for key in input:
		if not properties.has(key):
			return {"args": args, "error": "Unknown argument '%s' for %s. Valid arguments: %s." % [key, tool.name, ", ".join(properties.keys())]}
		if input[key] == null and not key in tool.parameters.required:
			continue
		var coerced := coerce(input[key], properties[key])
		if coerced.error != "":
			return {"args": args, "error": "Argument '%s': %s" % [key, coerced.error]}
		args[key] = coerced.value
	for key in tool.parameters.required:
		if not args.has(key):
			return {"args": args, "error": "Missing required argument '%s' for %s." % [key, tool.name]}
	return {"args": args, "error": ""}


static func coerce(value: Variant, schema: Dictionary) -> Dictionary:
	var ok := {"value": value, "error": ""}
	match str(schema.get("type", "")):
		"string":
			if value is String:
				pass
			elif value is Dictionary or value is Array:
				ok.value = JsonUtil.stringify(value, "\t") # e.g. JSON file content sent as an object.
			else:
				ok.value = str(JsonUtil.normalize(value))
			if schema.has("enum") and not ok.value in schema.enum:
				ok.error = "must be one of %s, not '%s'." % [", ".join(schema.enum), ok.value]
		"integer", "number":
			if value is String and value.is_valid_float():
				ok.value = value.to_float()
			elif value is bool or not (value is float or value is int):
				ok.error = "must be a number."
			if ok.error == "" and schema.type == "integer":
				ok.value = roundi(ok.value)
		"boolean":
			if value is String and value.to_lower() in ["true", "false"]:
				ok.value = value.to_lower() == "true"
			elif value is float or value is int:
				ok.value = value != 0
			elif not value is bool:
				ok.error = "must be true or false."
		"object":
			if value is String:
				var parsed := JsonUtil.parse_object_lenient(value)
				ok.value = parsed.value
				if not parsed.ok:
					ok.error = "must be a JSON object."
			elif not value is Dictionary:
				ok.error = "must be a JSON object."
		"array":
			if value is String:
				var parsed_array := JsonUtil.parse(value)
				ok.value = parsed_array.value if parsed_array.ok and parsed_array.value is Array else [value]
			elif not value is Array:
				ok.value = [value]
			var items: Dictionary = schema.get("items", {})
			if items.has("type"):
				var out := []
				for item in ok.value:
					var checked := coerce(item, items)
					if checked.error != "":
						ok.error = "item " + checked.error
						return ok
					out.append(checked.value)
				ok.value = out
	return ok


static func success(content: String, images := []) -> Dictionary:
	return {"content": content, "is_error": false, "images": images}


static func failure(content: String) -> Dictionary:
	return {"content": content, "is_error": true, "images": []}
