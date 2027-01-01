@tool
extends "../support/editor_case.gd"


func _reload(path: String) -> Node:
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE).instantiate()


func test_build_save_and_undo() -> void:
	var created := await run("create_scene", {"path": "res://s/player.tscn", "root_type": "CharacterBody2D", "root_name": "Player", "children": [
		{"type": "CollisionShape2D", "name": "Shape", "properties": {"shape": {"type": "RectangleShape2D", "size": [16, 24]}}},
		{"type": "Node2D", "name": "Visual", "groups": ["fx"], "children": [{"type": "Sprite2D", "name": "Sprite", "properties": {"position": [0, -4], "modulate": "red"}}]},
	]})
	contains(created.content, "Player (CharacterBody2D)")
	var root := EditorInterface.get_edited_scene_root()
	eq(root.scene_file_path, "res://s/player.tscn")

	await run("add_node", {"parent": "Visual", "type": "Label", "name": "Tag", "properties": {"text": "Hi", "horizontal_alignment": "Center"}})
	ok(root.has_node("Visual/Tag"))
	undo()
	ok(not root.has_node("Visual/Tag"), "adding can be undone")
	redo()
	eq(root.get_node("Visual/Tag").owner, root)

	await run("set_node_properties", {"node": "Shape", "properties": {"position:x": 5, "position:y": 6, "shape:size": [20, 30], "disabled": true}})
	eq(root.get_node("Shape").position, Vector2(5, 6))
	eq(root.get_node("Shape").shape.size, Vector2(20, 30))
	undo()
	eq(root.get_node("Shape").position, Vector2.ZERO)
	eq(root.get_node("Shape").shape.size, Vector2(16, 24))
	redo()

	await run("save_scene")
	var saved := _reload("res://s/player.tscn")
	eq(saved.get_node("Shape").shape.size, Vector2(20, 30))
	eq(saved.get_node("Visual/Sprite").modulate, Color.RED)
	ok(saved.get_node("Visual").is_in_group("fx"))
	eq(saved.get_node("Visual/Tag").text, "Hi")
	saved.free()


func test_partial_property_failure() -> void:
	await run("create_scene", {"path": "res://s/p.tscn", "root_type": "Node2D"})
	await fails("set_node_properties", {"node": ".", "properties": {"rotation": 1, "colour": "red"}}, "no property 'colour'")
	eq(EditorInterface.get_edited_scene_root().rotation, 1.0)


func test_structure_changes() -> void:
	await run("create_scene", {"path": "res://s/tree.tscn", "root_type": "Node2D", "children": [
		{"type": "Node2D", "name": "A", "properties": {"position": [10, 0]}, "children": [{"type": "Node2D", "name": "B", "children": [{"type": "Node2D", "name": "C"}]}]}, {"type": "Node2D", "name": "D"}]})
	var root := EditorInterface.get_edited_scene_root()
	await run("move_node", {"node": "A/B", "new_parent": "D", "new_name": "E"})
	ok(root.has_node("D/E/C"))
	eq(root.get_node("D/E").position, Vector2(10, 0), "the global position is kept")
	eq(root.get_node("D/E/C").owner, root)
	undo()
	ok(root.has_node("A/B/C"))
	eq(root.get_node("A/B/C").owner, root)
	await run("move_node", {"node": "D", "index": 0})
	eq(root.get_child(0).name, &"D")
	await run("duplicate_node", {"node": "A", "new_name": "A2", "properties": {"position": [50, 50]}})
	eq(root.get_node("A2/B/C").owner, root)
	eq(root.get_node("A2").position, Vector2(50, 50))
	await run("delete_node", {"node": "A"})
	ok(not root.has_node("A"))
	undo()
	eq(root.get_node("A/B/C").owner, root)
	await fails("delete_node", {"node": "."}, "root")
	await fails("move_node", {"node": "A", "new_parent": "A/B"}, "into itself")
	await fails("get_node_properties", {"node": "Zed"}, "No node at")
	await run("save_scene")
	var saved := _reload("res://s/tree.tscn")
	ok(saved.has_node("A/B/C") and saved.has_node("A2/B/C"))
	saved.free()


func test_scripts_signals_and_groups() -> void:
	await run("write_file", {"path": "res://s/door.gd", "content": "extends Area2D\n\n@export var target: Node2D\n@export var speed := 1.0\n\nfunc _on_enter(body: Node2D) -> void:\n\tprint(body)\n"})
	await run("create_scene", {"path": "res://s/door.tscn", "root_type": "Node2D", "children": [{"type": "Area2D", "name": "Door"}, {"type": "Node2D", "name": "Goal"}]})
	contains((await run("attach_script", {"node": "Door", "path": "res://s/door.gd"})).content, "speed")
	await run("set_node_properties", {"node": "Door", "properties": {"speed": 4, "target": "Goal"}})
	var root := EditorInterface.get_edited_scene_root()
	eq(root.get_node("Door").get("target"), root.get_node("Goal"))
	contains((await run("connect_signal", {"node": "Door", "signal": "body_entered", "target": "Door", "method": "_on_enter"})).content, "Connected")
	contains((await run("connect_signal", {"node": "Door", "signal": "body_exited", "target": "Door", "method": "_on_leave"})).content, "func _on_leave(body: Node2D)")
	await run("connect_signal", {"node": "Door", "signal": "body_exited", "target": "Door", "method": "_on_leave", "disconnect": true})
	await fails("connect_signal", {"node": "Door", "signal": "nope", "target": ".", "method": "x"}, "no signal")
	await run("set_node_groups", {"node": "Door", "add": ["doors"]})
	await fails("attach_script", {"node": "Goal", "path": "res://s/door.gd"}, "extends Area2D")
	await run("save_scene")
	var tree: String = (await run("get_scene_tree")).content
	contains(tree, "body_entered->Door._on_enter")
	contains(tree, "groups=[doors]")
	contains(tree, "script=res://s/door.gd")
	var file := text("res://s/door.tscn")
	contains(file, "[connection signal=\"body_entered\"")
	lacks(file, "body_exited")
	contains(file, "speed = 4.0")


func test_instances_and_inheritance() -> void:
	await run("create_scene", {"path": "res://s/base.tscn", "root_type": "Node2D", "root_name": "Base", "children": [{"type": "Sprite2D", "name": "Inner"}]})
	await run("create_scene", {"path": "res://s/level.tscn", "root_type": "Node2D"})
	await run("add_node", {"type": "res://s/base.tscn", "name": "B1", "properties": {"position": [7, 7]}})
	await fails("delete_node", {"node": "B1/Inner"}, "instanced scene")
	await fails("add_node", {"type": "res://s/level.tscn"}, "itself")
	contains((await run("get_scene_tree")).content, "B1 (Node2D) instance=res://s/base.tscn")
	await run("save_scene")
	contains(text("res://s/level.tscn"), "instance=ExtResource")
	lacks(text("res://s/level.tscn"), "Inner")
	await run("create_scene", {"path": "res://s/child.tscn", "inherit": "res://s/base.tscn", "properties": {"rotation": 1.5}})
	contains(text("res://s/child.tscn"), "instance=ExtResource")
	# Editing a scene that is not in front switches to it.
	await run("add_node", {"scene": "res://s/base.tscn", "type": "Node", "name": "Extra"})
	eq(EditorInterface.get_edited_scene_root().scene_file_path, "res://s/base.tscn")
	eq(plugin.context.touched_scenes.has("res://s/base.tscn"), true)
	eq(await plugin.context.save_touched_scenes(), PackedStringArray())
	contains(text("res://s/base.tscn"), "Extra")


func test_creation_errors() -> void:
	await fails("create_scene", {"path": "res://s/x.tscn", "root_type": "Nod2D"}, "Similar: Node2D")
	await fails("create_scene", {"path": "res://s/x.tscn", "children": [{"type": "Sprite2D", "propertys": {}}]}, "Unknown key 'propertys'")
	await fails("create_scene", {"path": "res://s/x.txt"}, ".tscn")
	ok(not FileAccess.file_exists("res://s/x.tscn"))
	await run("create_scene", {"path": "res://s/y.tscn"})
	await fails("create_scene", {"path": "res://s/y.tscn"}, "already exists")
	await fails("add_node", {"type": "Nod2D"}, "Similar: Node2D")
	eq(EditorInterface.get_edited_scene_root().get_child_count(), 0)
	contains((await run("add_node", {"type": "StaticBody2D"})).content, "collision shape")
	contains((await run("add_node", {"type": "CollisionShape2D", "name": "Lost"})).content, "Lost has no effect here")


func test_all_errors_in_a_tree_are_reported() -> void:
	var made := await try_run("create_scene", {"path": "res://s/many.tscn", "root_type": "Node2D", "children": [
		{"type": "Coin", "children": [{"type": "Hero"}]},
		{"type": "Label", "txt": "0"},
	]})
	ok(made.is_error)
	for part in ["Unknown node type 'Coin'", "Unknown node type 'Hero'", "Unknown key 'txt'"]:
		contains(made.content, part)
	ok(not FileAccess.file_exists("res://s/many.tscn"))
	await run("create_scene", {"path": "res://s/area.tscn"})


func test_parts_that_do_not_fit_are_left_out() -> void:
	# Reduced from what a 4B model really sent. It repeated the call while it was rejected.
	var made := await run("create_scene", {"path": "res://s/partial.tscn", "root_type": "Node2D", "children": [
		{"type": "CharacterBody2D", "name": "Player", "script": "res://s/none.gd", "properties": {"position": [100, 50], "speed": 200}},
		{"type": "Area2D", "name": "Coins", "properties": {"shape": {"type": "CircleShape2D"}, "children": [{"type": "Sprite2D", "name": "Art", "properties": {"texture": "res://none.png"}}]}}]})
	for part in ["NOT applied", "none.gd", "no property 'speed'", "Add a CollisionShape2D child", "Art: texture: resource 'res://none.png' does not exist"]:
		contains(made.content, part)
	var root := EditorInterface.get_edited_scene_root()
	eq(root.get_node("Player").position, Vector2(100, 50))
	ok(root.get_node("Coins/Art") is Sprite2D)
	lacks((await run("add_node", {"type": "Node2D"})).content, "NOT applied", "nothing is left over from the last call")


func test_godot_3_names_are_translated() -> void:
	var made := await run("create_scene", {"path": "res://s/old.tscn", "root_type": "Node2D", "children": [
		{"type": "KinematicBody2D", "name": "Player", "children": [{"type": "Sprite", "name": "Art"}]}]})
	contains(made.content, "KinematicBody2D is called CharacterBody2D in Godot 4")
	contains(made.content, "Player still needs a collision shape")
	var root := EditorInterface.get_edited_scene_root()
	ok(root.get_node("Player") is CharacterBody2D and root.get_node("Player/Art") is Sprite2D)
	contains((await run("get_class_docs", {"class": "KinematicBody2D"})).content, "velocity")
	var renames: Dictionary = load("res://addons/godot_agent/tools/class_renames.gd").NEW_NAMES
	for old: String in renames:
		ok(not ClassDB.class_exists(old) and ClassDB.class_exists(renames[old]), "%s -> %s" % [old, renames[old]])


func test_animation() -> void:
	await run("create_scene", {"path": "res://s/anim.tscn", "root_type": "Node2D", "children": [{"type": "Sprite2D", "name": "S"}, {"type": "AnimationPlayer", "name": "Player"}]})
	await run("create_animation", {"node": "Player", "name": "bob", "length": 1, "loop": true, "autoplay": true, "tracks": [
		{"path": "S:position", "keys": [{"time": 0, "value": [0, 0]}, {"time": 0.5, "value": [0, -10]}]},
		{"path": "S:modulate:a", "keys": [{"time": 0, "value": 1}, {"time": 1, "value": 0}]},
		{"path": "S", "keys": [{"time": 0.2, "method": "hide", "args": []}]}]})
	var player: AnimationPlayer = EditorInterface.get_edited_scene_root().get_node("Player")
	var animation := player.get_animation("bob")
	eq(animation.get_track_count(), 3)
	eq(animation.track_get_key_value(0, 1), Vector2(0, -10))
	eq(animation.track_get_key_value(1, 1), 0.0)
	eq(str(player.autoplay), "bob")
	await run("create_animation", {"node": "Player", "name": "bob", "length": 2, "tracks": [{"path": "S:visible", "keys": [{"value": true}]}]})
	eq(player.get_animation("bob").length, 2.0)
	undo()
	eq(player.get_animation("bob").length, 1.0)
	await fails("create_animation", {"node": "Player", "name": "x", "length": 1, "tracks": [{"path": "Q:position", "keys": [{"value": 1}]}]}, "no such node")
	await run("save_scene")
	contains(text("res://s/anim.tscn"), "bob")
