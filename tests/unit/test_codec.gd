extends "../support/test_case.gd"

const Codec := preload("res://addons/godot_agent/tools/variant_codec.gd")


func _to(type: int, json: Variant) -> Variant:
	var result := Codec.from_json(json, {"type": type})
	eq(result.error, "", "converting %s" % JSON.stringify(json))
	return result.value


func test_builtin_conversions() -> void:
	eq(_to(TYPE_VECTOR2, [1, 2.5]), Vector2(1, 2.5))
	eq(_to(TYPE_VECTOR2, {"x": 1, "y": 2}), Vector2(1, 2))
	eq(_to(TYPE_VECTOR2, "Vector2(3, 4)"), Vector2(3, 4))
	eq(_to(TYPE_VECTOR2, "(3, 4)"), Vector2(3, 4))
	eq(_to(TYPE_VECTOR2, 2.0), Vector2(2, 2))
	eq(_to(TYPE_VECTOR2I, [1.0, 2.0]), Vector2i(1, 2))
	eq(_to(TYPE_VECTOR3, [1, 2, 3]), Vector3(1, 2, 3))
	eq(_to(TYPE_RECT2, [0, 1, 2, 3]), Rect2(0, 1, 2, 3))
	eq(_to(TYPE_RECT2, [[0, 1], [2, 3]]), Rect2(0, 1, 2, 3))
	eq(_to(TYPE_RECT2, {"x": 0, "y": 1, "width": 2, "height": 3}), Rect2(0, 1, 2, 3))
	eq(_to(TYPE_COLOR, "#ff0000"), Color.RED)
	eq(_to(TYPE_COLOR, "red"), Color.RED)
	eq(_to(TYPE_COLOR, [1, 0, 0, 0.5]), Color(1, 0, 0, 0.5))
	eq(_to(TYPE_BOOL, "true"), true)
	eq(_to(TYPE_INT, 3.0), 3)
	eq(_to(TYPE_STRING, 3.0), "3")
	eq(_to(TYPE_STRING_NAME, "a"), &"a")
	eq(_to(TYPE_NODE_PATH, "../A"), NodePath("../A"))
	eq(_to(TYPE_PACKED_VECTOR2_ARRAY, [[0, 0], [1, 2]]), PackedVector2Array([Vector2.ZERO, Vector2(1, 2)]))
	eq(_to(TYPE_PACKED_STRING_ARRAY, ["a"]), PackedStringArray(["a"]))
	eq(_to(TYPE_TRANSFORM2D, {"origin": [5, 6]}), Transform2D(0, Vector2(5, 6)))
	eq(_to(TYPE_TRANSFORM3D, {"origin": [1, 2, 3], "scale": [2, 2, 2]}), Transform3D(Basis.from_scale(Vector3(2, 2, 2)), Vector3(1, 2, 3)))


func test_conversion_errors() -> void:
	for pair in [[TYPE_VECTOR2, [1]], [TYPE_VECTOR2, "abc"], [TYPE_COLOR, "nocolor"], [TYPE_INT, "x"], [TYPE_FLOAT, []], [TYPE_BOOL, "maybe"], [TYPE_ARRAY, "x"]]:
		ok(Codec.from_json(pair[1], {"type": pair[0]}).error != "", "%s should be rejected" % JSON.stringify(pair[1]))


func test_strings_with_code_are_not_evaluated() -> void:
	ok(Codec.from_json("Object(Node)", {"type": TYPE_VECTOR2}).error != "")
	eq(_to(TYPE_STRING, "Vector2(1, 2)"), "Vector2(1, 2)", "strings stay strings")


func test_enums_and_flags() -> void:
	var label := Label.new()
	eq(Codec.assign(label, "horizontal_alignment", "Center"), "")
	eq(label.horizontal_alignment, HORIZONTAL_ALIGNMENT_CENTER)
	eq(Codec.assign(label, "horizontal_alignment", "HORIZONTAL_ALIGNMENT_RIGHT"), "")
	eq(label.horizontal_alignment, HORIZONTAL_ALIGNMENT_RIGHT)
	contains(Codec.assign(label, "horizontal_alignment", "Middle"), "Options:")
	eq(Codec.assign(label, "size_flags_horizontal", ["Fill", "Expand"]), "")
	eq(label.size_flags_horizontal, Control.SIZE_EXPAND_FILL)
	label.free()


func test_resources_inline_and_nested() -> void:
	var node := CollisionShape2D.new()
	eq(Codec.assign(node, "shape", {"type": "RectangleShape2D", "size": [10, 20]}), "")
	eq(node.shape.size, Vector2(10, 20))
	eq(Codec.assign(node, "shape:size", [5, 5]), "")
	eq(node.shape.size, Vector2(5, 5))
	eq(Codec.assign(node, "shape:size:x", 7), "")
	eq(node.shape.size, Vector2(7, 5))
	contains(Codec.assign(node, "shape", {"type": "SphereShape3D"}), "expects")
	contains(Codec.assign(node, "shape", {"type": "Nope"}), "unknown resource type")
	contains(Codec.assign(node, "shape", "res://missing.tres"), "does not exist")
	eq(Codec.assign(node, "shape", null), "")
	ok(node.shape == null)
	contains(Codec.assign(node, "shape:size", [1, 1]), "is empty")
	node.free()


func test_components_overrides_and_metadata() -> void:
	var label := Label.new()
	eq(Codec.assign(label, "position:x", 12), "")
	eq(label.position.x, 12.0)
	contains(Codec.assign(label, "position:q", 12), "no component 'q'")
	eq(Codec.assign(label, "theme_override_font_sizes/font_size", 30), "")
	eq(label.get_theme_font_size("font_size"), 30)
	eq(Codec.assign(label, "metadata/score", 5.0), "")
	eq(label.get_meta("score"), 5)
	label.free()


func test_unknown_property_suggests() -> void:
	var node := Node2D.new()
	var error := Codec.assign(node, "positon", [0, 0])
	contains(error, "position")
	node.free()


func test_typed_arrays() -> void:
	var script := GDScript.new()
	script.source_code = "extends Resource\n@export var points: Array[Vector2]\n@export var names: Array[String]\n@export var shapes: Array[Shape2D]\n@export var table: Dictionary[String, Vector2]"
	script.reload()
	var resource: Resource = script.new()
	eq(Codec.assign(resource, "points", [[1, 2], [3, 4]]), "")
	eq(resource.points, [Vector2(1, 2), Vector2(3, 4)] as Array[Vector2])
	eq(Codec.assign(resource, "names", ["a"]), "")
	eq(Codec.assign(resource, "shapes", [{"type": "CircleShape2D", "radius": 3}]), "")
	eq(resource.shapes[0].radius, 3.0)
	eq(Codec.assign(resource, "table", {"a": [1, 2]}), "")
	eq(resource.table["a"], Vector2(1, 2))
	ok(Codec.assign(resource, "points", ["x"]) != "")


func test_node_references() -> void:
	var root := Node.new()
	var child := Node2D.new()
	child.name = "Target"
	root.add_child(child)
	var found := Codec.from_json("Target", {"type": TYPE_OBJECT, "hint": PROPERTY_HINT_NODE_TYPE, "hint_string": "Node2D"}, null, null, root)
	eq(found.value, child)
	ok(Codec.from_json("Nope", {"type": TYPE_OBJECT, "hint": PROPERTY_HINT_NODE_TYPE, "hint_string": "Node2D"}, null, null, root).error != "")
	root.free()


func test_to_json() -> void:
	eq(Codec.to_json(Vector2(1, 2.5)), [1.0, 2.5])
	eq(Codec.to_json(Color(1, 0, 0)), "#ff0000")
	eq(Codec.to_json(Rect2(1, 2, 3, 4)), [1.0, 2.0, 3.0, 4.0])
	eq(Codec.to_json({&"k": [Vector2i(1, 2)]}), {"k": [[1, 2]]})
	var shape := CircleShape2D.new()
	shape.radius = 3
	eq(Codec.to_json(shape), {"type": "CircleShape2D", "radius": 3.0})
	ok(JSON.stringify(Codec.to_json([Transform3D(), PackedByteArray([1]), null, NodePath("a")])) != "")


func test_changed_properties() -> void:
	var node := Sprite2D.new()
	node.position = Vector2(3, 0)
	node.centered = false
	eq(Codec.changed_properties(node), {"position": [3.0, 0.0], "centered": false})
	node.free()
