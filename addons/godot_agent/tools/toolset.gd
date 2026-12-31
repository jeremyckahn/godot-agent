@tool
extends RefCounted
## Base class for groups of tools.

const Registry := preload("tool_registry.gd")
const Context := preload("tool_context.gd")
const Codec := preload("variant_codec.gd")
const JsonUtil := preload("../core/json_util.gd")

const S := {"type": "string"}
const I := {"type": "integer"}
const N := {"type": "number"}
const B := {"type": "boolean"}

var ctx: Context


func _init(p_ctx: Context) -> void:
	ctx = p_ctx


func register(_registry: Registry) -> void:
	pass


static func str_arg(description: String) -> Dictionary:
	return {"type": "string", "description": description}


static func int_arg(description: String) -> Dictionary:
	return {"type": "integer", "description": description}


static func num_arg(description: String) -> Dictionary:
	return {"type": "number", "description": description}


static func bool_arg(description: String) -> Dictionary:
	return {"type": "boolean", "description": description}


static func obj_arg(description: String) -> Dictionary:
	return {"type": "object", "description": description}


static func list_arg(description: String, items := {"type": "string"}) -> Dictionary:
	return {"type": "array", "items": items, "description": description}


static func enum_arg(values: Array, description := "") -> Dictionary:
	var out := {"type": "string", "enum": values}
	if description != "":
		out["description"] = description
	return out


static func ok(text: String, images := []) -> Dictionary:
	return Registry.success(text, images)


static func fail(text: String) -> Dictionary:
	return Registry.failure(text)


static func pretty(value: Variant) -> String:
	return JsonUtil.stringify(value)
