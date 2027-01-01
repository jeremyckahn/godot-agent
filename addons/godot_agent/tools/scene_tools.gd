@tool
extends "toolset.gd"
## Building scenes in the editor. Every change goes through the editor's undo history.

const Renames := preload("class_renames.gd")
const SCENE_ARG := {"type": "string", "description": "Scene file; default is the open scene"}

var _skipped := PackedStringArray()  # parts of the current tree that could not be applied
var _renamed := {}  # outdated class names in the current call -> their new names


func register(r: Registry) -> void:
	r.add("create_scene", "edit", "Create a scene file and open it. root_type is an engine or script class; inherit makes an inherited scene instead.", {
		"path*": str_arg("e.g. res://player/player.tscn"), "root_type": S, "root_name": S, "inherit": str_arg("Base scene path"),
		"properties": obj_arg("Root node properties"), "children": list_arg("Child nodes, same format as add_node", {"type": "object"}),
	}, create_scene, {"core": true})
	r.add("open_scene", "read", "Open a scene in the editor and return its tree.", {"path*": S}, open_scene)
	r.add("get_scene_tree", "read", "Node tree of a scene: names, types, scripts, instances, groups, signal connections.", {
		"scene": SCENE_ARG, "properties": bool_arg("Include changed properties"),
	}, get_scene_tree, {"core": true})
	r.add("add_node", "edit", "Add a node, optionally with nested children. type is an engine class, a script class, or a .tscn path to instance.", {
		"scene": SCENE_ARG, "parent": str_arg("Parent node path; default root"), "type*": S, "name": S,
		"properties": obj_arg("e.g. {\"position\": [100, 50], \"shape\": {\"type\": \"CircleShape2D\", \"radius\": 16}}"),
		"script": str_arg("Script path"), "groups": list_arg("Group names"),
		"children": list_arg("Nested nodes: {type, name, properties, script, groups, children}", {"type": "object"}),
		"index": int_arg("Position among siblings"),
	}, add_node, {"core": true})
	r.add("set_node_properties", "edit", "Set properties of a node, including exported script variables.", {
		"scene": SCENE_ARG, "node*": S, "properties*": obj_arg("Map of property to value"),
	}, set_node_properties, {"core": true})
	r.add("get_node_properties", "read", "Read a node's changed properties, or the named ones.", {
		"scene": SCENE_ARG, "node*": S, "names": list_arg("Property names"),
	}, get_node_properties, {"core": true})
	r.add("delete_node", "edit", "Delete a node and its children.", {"scene": SCENE_ARG, "node*": S}, delete_node, {"core": true})
	r.add("move_node", "edit", "Rename, reparent or reorder a node.", {
		"scene": SCENE_ARG, "node*": S, "new_name": S, "new_parent": S, "index": I,
	}, move_node, {"core": true})
	r.add("duplicate_node", "edit", "Copy a node with its children.", {
		"scene": SCENE_ARG, "node*": S, "new_name": S, "properties": obj_arg("Properties to change on the copy"),
	}, duplicate_node)
	r.add("attach_script", "edit", "Attach a script to a node, or detach it when path is empty.", {
		"scene": SCENE_ARG, "node*": S, "path*": S,
	}, attach_script, {"core": true})
	r.add("connect_signal", "edit", "Connect (or disconnect) a signal to a method, saved in the scene.", {
		"scene": SCENE_ARG, "node*": str_arg("Emitting node"), "signal*": S, "target*": str_arg("Receiving node"), "method*": S, "disconnect": B,
	}, connect_signal, {"core": true})
	r.add("set_node_groups", "edit", "Add a node to groups or remove it from them.", {
		"scene": SCENE_ARG, "node*": S, "add": list_arg(""), "remove": list_arg(""),
	}, set_node_groups)
	r.add("save_scene", "edit", "Save a scene to disk. Edited scenes are also saved before running and when you finish.", {"scene": SCENE_ARG}, save_scene)
	r.add("set_tilemap_cells", "edit", "Paint a TileMapLayer. rows is ASCII art where each character is one cell; legend maps characters to tiles; characters without an entry stay untouched.", {
		"scene": SCENE_ARG, "node*": S, "rows": list_arg("Rows, top to bottom"),
		"legend": obj_arg("e.g. {\"#\": {\"source\": 0, \"atlas\": [0, 0]}, \".\": null} where null erases"),
		"origin": list_arg("Cell of the top-left character; default [0, 0]", I), "clear": bool_arg("Erase everything first"),
	}, set_tilemap_cells)
	r.add("create_animation", "edit", "Create or replace an animation on an AnimationPlayer.", {
		"scene": SCENE_ARG, "node*": str_arg("AnimationPlayer path"), "name*": S, "length*": N,
		"loop": B, "autoplay": B,
		"tracks*": list_arg("{path: \"Sprite2D:position\", keys: [{time, value, transition?}], interpolation?: linear|nearest|cubic}; for method calls {path: \".\", keys: [{time, method, args}]}. Paths are relative to the player's root node (its parent by default).", {"type": "object"}),
	}, create_animation)


# --- Creating nodes ---

## Instantiates a node tree from a description. Returns {node, error}.
## Only a wrong structure stops the tree from being created, and all such errors are reported
## at once. Properties and scripts that do not fit are left out and listed in _skipped.
## Sending a whole tree again is slow with a local model, and small models get stuck on it.
func _build(spec: Dictionary, scene_root: Node) -> Dictionary:
	var errors := PackedStringArray()
	_skipped.clear()
	_renamed.clear()
	var node := _build_node(spec, scene_root, errors)
	if errors.is_empty():
		return {"node": node, "error": ""}
	if node:
		node.free()
	return {"node": null, "error": errors[0] if errors.size() == 1 else "Nothing was created. Fix all of these:\n- " + "\n- ".join(errors)}


func _build_node(spec: Dictionary, scene_root: Node, errors: PackedStringArray) -> Node:
	# Models sometimes put these among the properties. No node has properties of these names.
	if spec.get("properties") is Dictionary:
		for key in ["children", "groups"]:
			if spec.properties.has(key) and not spec.has(key):
				spec = spec.duplicate()
				spec.properties = spec.properties.duplicate()
				spec[key] = spec.properties[key]
				spec.properties.erase(key)
	var allowed := ["type", "name", "properties", "script", "groups", "children", "scene", "parent", "index"]
	for key in spec:
		if not key in allowed:
			_add_error(errors, "Unknown key '%s' in a node description. Valid keys: type, name, properties, script, groups, children." % key)
	var made := _instantiate(str(spec.get("type", "")))
	var node: Node = made.node
	if node == null:
		_add_error(errors, made.error)
	else:
		if str(spec.get("name", "")) != "":
			node.name = str(spec.name).validate_node_name()
		elif node.name == &"":
			node.name = str(spec.type).get_file().get_basename()
		if str(spec.get("script", "")) != "":
			var script_error := _assign_script(node, str(spec.script))
			_add_error(_skipped, "%s: %s" % [node.name, script_error] if script_error != "" else "")
	var children: Variant = spec.get("children", [])
	for child_spec in children if children is Array else []:
		if not child_spec is Dictionary:
			_add_error(errors, "Each child must be an object.")
			continue
		var child := _build_node(child_spec, scene_root, errors)
		if child and node:
			node.add_child(child, true)
			child.set_meta(&"_agent_new", true)
		elif child:
			child.free()
	if node == null:
		return null
	# After the children, so that node paths among them resolve.
	var properties: Variant = spec.get("properties", {})
	for key in properties if properties is Dictionary else {}:
		var error := Codec.assign(node, str(key), properties[key], scene_root)
		if error != "":
			_add_error(_skipped, "%s: %s" % [node.name, error])
	for group in spec.get("groups", []) if spec.get("groups") is Array else []:
		node.add_to_group(str(group), true)
	return node


static func _add_error(errors: PackedStringArray, error: String) -> void:
	if error != "" and not error in errors:
		errors.append(error)


func _instantiate(type: String) -> Dictionary:
	if type.ends_with(".tscn") or type.ends_with(".scn") or type.ends_with(".glb") or type.ends_with(".gltf"):
		var target := ctx.resolve_path(type)
		if target.error != "" or not ResourceLoader.exists(target.path):
			return {"node": null, "error": "Scene '%s' does not exist." % type}
		var scene := load(target.path) as PackedScene
		var instance := scene.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE) if scene and scene.can_instantiate() else null
		return {"node": instance, "error": "" if instance else "Scene '%s' could not be instantiated." % type}
	var requested := type
	type = Renames.current(type)
	if type != requested:
		_renamed[requested] = type
	if ClassDB.class_exists(type):
		if not ClassDB.is_parent_class(type, "Node") or not ClassDB.can_instantiate(type):
			return {"node": null, "error": "'%s' is not a node type that can be created." % type}
		return {"node": ClassDB.instantiate(type), "error": ""}
	for entry in ProjectSettings.get_global_class_list():
		if entry["class"] == type:
			var script := load(entry.path) as Script
			if script == null or not ClassDB.is_parent_class(script.get_instance_base_type(), "Node"):
				return {"node": null, "error": "Script class '%s' does not extend Node." % type}
			var node: Node = ClassDB.instantiate(script.get_instance_base_type())
			node.set_script(script)
			node.name = type
			return {"node": node, "error": ""}
	var similar := Array(ClassDB.get_inheriters_from_class("Node")).filter(func(c): return c.similarity(type) > 0.6)
	return {"node": null, "error": "Unknown node type '%s'.%s type must be an engine class, an existing class_name or a .tscn path. For a game object of your own, use an engine class (CharacterBody2D for a player, Area2D for a pickup), set name to '%s' and give it a script." % [type, " Similar: %s." % ", ".join(similar.slice(0, 6)) if not similar.is_empty() else "", type]}


## Remarks about a new node tree that the model should know about.
func _notes(root: Node) -> String:
	var out := PackedStringArray()
	for old: String in _renamed:
		out.append("%s is called %s in Godot 4; that was used." % [old, _renamed[old]])
	for node: Node in [root] + root.find_children("*", "", true, false):
		var is_shape := node is CollisionShape2D or node is CollisionPolygon2D or node is CollisionShape3D or node is CollisionPolygon3D
		var parent := node.get_parent()
		if is_shape and node != EditorInterface.get_edited_scene_root() and not (parent is CollisionObject2D or parent is CollisionObject3D):
			out.append("%s has no effect here: a collision shape must be a direct child of a physics body or an Area." % node.name)
		elif (node is CollisionObject2D or node is CollisionObject3D) and node.scene_file_path == "" and (node == root or node.owner == null or node.owner.scene_file_path == root.scene_file_path or node.owner == root.owner):
			if not node.get_children().any(func(c): return c is CollisionShape2D or c is CollisionPolygon2D or c is CollisionShape3D or c is CollisionPolygon3D):
				out.append("%s still needs a collision shape child." % node.name)
	var text := "" if out.is_empty() else "\nNote: " + "\nNote: ".join(out)
	if not _skipped.is_empty():
		text += "\nThe nodes exist now, but these parts were NOT applied. Fix them with set_node_properties or attach_script; do not create the nodes again:\n- " + "\n- ".join(_skipped)
	return text


func _assign_script(node: Node, raw: String) -> String:
	var loaded := _load_script(node, raw)
	if loaded.error == "":
		node.set_script(loaded.script)
	return loaded.error


func _load_script(node: Node, raw: String) -> Dictionary:
	var target := ctx.resolve_path(raw)
	if target.error != "" or not ResourceLoader.exists(target.path):
		return {"script": null, "error": "Script '%s' does not exist. Create it with write_file first." % raw}
	var script := load(target.path) as Script
	if script == null:
		return {"script": null, "error": "'%s' is not a script." % raw}
	var base := script.get_instance_base_type()
	if base == &"":
		return {"script": null, "error": "Script '%s' has errors. Run check_project on it." % raw}
	if not node.is_class(base):
		return {"script": null, "error": "Script '%s' extends %s, but the node is a %s." % [raw, base, node.get_class()]}
	return {"script": script, "error": ""}


## Nodes that must be owned by the scene to be saved: everything we created, but not the
## contents of instanced scenes.
static func _collect_owned(node: Node, out: Array) -> void:
	out.append(node)
	for child in node.get_children():
		if child.has_meta(&"_agent_new"):
			child.remove_meta(&"_agent_new")
			_collect_owned(child, out)


func create_scene(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path, true)
	if target.error != "":
		return fail(target.error)
	if target.path.get_extension() != "tscn":
		return fail("Scene files must end in .tscn.")
	if ResourceLoader.exists(target.path):
		return fail("%s already exists. Open it with open_scene, or delete it first." % target.path)
	_renamed.clear()
	_skipped.clear()
	var built: Dictionary
	if str(args.get("inherit", "")) != "":
		var base := ctx.resolve_path(args.inherit)
		if base.error != "" or not ResourceLoader.exists(base.path):
			return fail("Base scene '%s' does not exist." % args.inherit)
		# The inheritance link cannot be set from a script, so load it from a minimal file.
		var original: Node = load(base.path).instantiate()
		var header := "[gd_scene format=3]\n\n[ext_resource type=\"PackedScene\" path=\"%s\" id=\"1\"]\n\n[node name=\"%s\" instance=ExtResource(\"1\")]\n" % [base.path, original.name]
		original.free()
		var write_error := ctx.write_bytes(target.path, header.to_utf8_buffer())
		if write_error != "":
			return fail(write_error)
		var instance: Node = ResourceLoader.load(target.path, "", ResourceLoader.CACHE_MODE_IGNORE).instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
		for key in args.get("properties", {}):
			var error := Codec.assign(instance, key, args.properties[key], instance)
			if error != "":
				instance.free()
				DirAccess.remove_absolute(target.path)
				return fail(error)
		built = {"node": instance, "error": ""}
	else:
		built = _build({
			"type": args.get("root_type", "Node2D"), "name": args.get("root_name", target.path.get_file().get_basename().to_pascal_case()),
			"properties": args.get("properties", {}), "children": args.get("children", []),
		}, null)
	if built.error != "":
		return fail(built.error)
	var root: Node = built.node
	if str(args.get("root_name", "")) != "":
		root.name = args.root_name.validate_node_name()
	var owned := []
	_collect_owned(root, owned)
	for node in owned:
		if node != root:
			node.owner = root
	var packed := PackedScene.new()
	var err := packed.pack(root)
	root.free()
	if err != OK:
		return fail("Could not pack the scene: %s" % error_string(err))
	var save_error := ctx.save_resource(packed, target.path)
	if save_error != "":
		return fail(save_error)
	await ctx.sync_files([target.path])
	var opened := await ctx.edited_root(target.path)
	if opened.error != "":
		return fail(opened.error)
	return ok("Created %s:\n%s%s" % [target.path, _format_tree(opened.root), _notes(opened.root)])


func open_scene(args: Dictionary) -> Dictionary:
	var opened := await ctx.edited_root(args.path)
	return fail(opened.error) if opened.error != "" else ok(_format_tree(opened.root))


func save_scene(args: Dictionary) -> Dictionary:
	var error := await ctx.save_scene(args.get("scene", ""))
	return fail(error) if error != "" else ok("Saved %s." % EditorInterface.get_edited_scene_root().scene_file_path)


# --- Inspection ---

func get_scene_tree(args: Dictionary) -> Dictionary:
	var opened := await ctx.edited_root(args.get("scene", ""))
	if opened.error != "":
		return fail(opened.error)
	return ok("%s\n%s" % [opened.root.scene_file_path, _format_tree(opened.root, args.get("properties", false))])


static func _format_tree(root: Node, with_properties := false) -> String:
	var lines := PackedStringArray()
	_format_node(root, root, 0, with_properties, lines)
	return "\n".join(lines)


static func _format_node(node: Node, root: Node, depth: int, with_properties: bool, lines: PackedStringArray) -> void:
	if lines.size() > 600:
		return
	var line := "%s%s (%s)" % ["  ".repeat(depth), node.name, node.get_class()]
	if node != root and node.scene_file_path != "":
		line += " instance=%s" % node.scene_file_path
	if node.get_script() is Script:
		line += " script=%s" % node.get_script().resource_path
	var groups := node.get_groups().filter(func(g): return not str(g).begins_with("_"))
	if not groups.is_empty():
		line += " groups=[%s]" % ", ".join(groups)
	for info in node.get_signal_list():
		for connection in node.get_signal_connection_list(info.name):
			if connection.flags & CONNECT_PERSIST and connection.callable.get_object() is Node:
				line += " %s->%s.%s" % [info.name, root.get_path_to(connection.callable.get_object()), connection.callable.get_method()]
	if with_properties:
		var changed := Codec.changed_properties(node, 2)
		if not changed.is_empty():
			line += " " + pretty(changed)
	lines.append(line)
	for child in node.get_children():
		# The inside of an instance is not saved here, unless its children are editable.
		if child.owner == root or root.is_editable_instance(node):
			_format_node(child, root, depth + 1, with_properties, lines)


func get_node_properties(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var out := {}
	if args.get("names", []).is_empty():
		out = Codec.changed_properties(found.node)
	else:
		for name: String in args.names:
			if Codec.find_property(found.node, name.get_slice(":", 0)).is_empty() and not name.begins_with("metadata/"):
				return fail(Codec._unknown_property(found.node, name))
			out[name] = Codec.to_json(found.node.get_indexed(NodePath(name) if name.contains(":") else NodePath(name).get_as_property_path()))
	return ok("%s (%s) %s" % [args.node, found.node.get_class(), pretty(out)])


## Resolves the scene and node arguments. Returns {root, node, error}.
func _find(args: Dictionary, key := "node") -> Dictionary:
	var opened := await ctx.edited_root(args.get("scene", ""))
	if opened.error != "":
		return {"root": null, "node": null, "error": opened.error}
	var found := ctx.find_node(opened.root, args.get(key, "."))
	return {"root": opened.root, "node": found.node, "error": found.error}


func _is_foreign(node: Node, root: Node) -> bool:
	return node != root and node.owner != root


# --- Editing ---

func _begin(name: String, root: Node) -> EditorUndoRedoManager:
	var undo := ctx.undo()
	undo.create_action("Agent: " + name, UndoRedo.MERGE_DISABLE, root)
	return undo


func _commit(undo: EditorUndoRedoManager, root: Node) -> void:
	undo.commit_action()
	ctx.touch_scene(root)


## Undo helpers. Ownership must be restored together with the node, or it is not saved.
func _attach(parent: Node, node: Node, index: int, owned: Array, root: Node) -> void:
	parent.add_child(node, true)
	if index >= 0:
		parent.move_child(node, clampi(index, 0, parent.get_child_count() - 1))
	for item in owned:
		item.owner = root


func add_node(args: Dictionary) -> Dictionary:
	var found := await _find({"scene": args.get("scene", ""), "node": args.get("parent", ".")})
	if found.error != "":
		return fail(found.error)
	var root: Node = found.root
	if _is_foreign(found.node, root) and not root.is_editable_instance(found.node.owner):
		return fail("'%s' belongs to an instanced scene. Edit that scene instead." % args.parent)
	var spec := args.duplicate()
	spec.erase("scene")
	spec.erase("parent")
	if str(args.type).ends_with(".tscn") and ctx.resolve_path(args.type).path == root.scene_file_path:
		return fail("A scene cannot contain itself.")
	var built := _build(spec, root)
	if built.error != "":
		return fail(built.error)
	var node: Node = built.node
	var owned := []
	_collect_owned(node, owned)
	var undo := _begin("Add " + node.name, root)
	undo.add_do_method(self, "_attach", found.node, node, int(args.get("index", -1)), owned, root)
	undo.add_do_reference(node)
	undo.add_undo_method(found.node, "remove_child", node)
	_commit(undo, root)
	var message := "Added %s (%s)." % [root.get_path_to(node), node.get_class()]
	if owned.size() > 1:
		message += "\n" + _format_tree_from(node, root)
	return ok(message + _notes(node))


static func _format_tree_from(node: Node, root: Node) -> String:
	var lines := PackedStringArray()
	_format_node(node, root, 0, false, lines)
	return "\n".join(lines)


func set_node_properties(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var node: Node = found.node
	var errors := PackedStringArray()
	# Apply directly first, so that later entries see earlier ones ("shape", then
	# "shape:size:x"), then roll back and replay the net effect as one undoable action.
	var changes := []
	for key: String in args.properties:
		if key == "name" or key == "script":
			errors.append("%s: use %s." % [key, "move_node with new_name" if key == "name" else "attach_script"])
			continue
		var target := Codec.resolve(node, key, args.properties[key], found.root)
		if target.error != "":
			errors.append(target.error)
			continue
		if not changes.any(func(c): return c.object == target.object and c.property == target.property):
			changes.append({"object": target.object, "property": target.property, "old": target.object.get(target.property)})
		target.object.set(target.property, target.value)
	for change in changes:
		change["new"] = change.object.get(change.property)
	for i in range(changes.size() - 1, -1, -1):
		changes[i].object.set(changes[i].property, changes[i].old)
	if not changes.is_empty():
		var undo := _begin("Set properties of " + node.name, found.root)
		for change in changes:
			undo.add_do_property(change.object, change.property, change.new)
			undo.add_undo_property(change.object, change.property, change.old)
		_commit(undo, found.root)
		# Shared resources live in their own file and are not saved with the scene.
		for change in changes:
			if change.object is Resource and change.object.resource_path != "" and not change.object.resource_path.contains("::"):
				var save_error := ctx.save_resource(change.object, change.object.resource_path)
				if save_error != "":
					errors.append(save_error)
	var applied := PackedStringArray()
	for change in changes:
		var value: Variant = change.object.get(change.property)
		applied.append("%s = %s" % [change.property, pretty(Codec.to_json(value, 1))])
	var text := "Set on %s: %s" % [args.node, "; ".join(applied)] if not applied.is_empty() else "Nothing was changed."
	if not errors.is_empty():
		return fail(text + "\nFailed:\n" + "\n".join(errors))
	return ok(text)


func delete_node(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var node: Node = found.node
	var root: Node = found.root
	if node == root:
		return fail("The root node cannot be deleted. Delete the scene file instead.")
	if _is_foreign(node, root):
		return fail("'%s' belongs to an instanced scene. Edit that scene instead." % args.node)
	var owned := []
	_owned_by(node, root, owned)
	EditorInterface.get_selection().clear()
	EditorInterface.inspect_object(root)
	var undo := _begin("Delete " + node.name, root)
	undo.add_do_method(node.get_parent(), "remove_child", node)
	undo.add_undo_method(self, "_attach", node.get_parent(), node, node.get_index(), owned, root)
	undo.add_undo_reference(node)
	_commit(undo, root)
	return ok("Deleted %s." % args.node)


static func _owned_by(node: Node, root: Node, out: Array) -> void:
	if node.owner == root:
		out.append(node)
	for child in node.get_children():
		_owned_by(child, root, out)


func move_node(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var node: Node = found.node
	var root: Node = found.root
	var reparent := args.has("new_parent")
	if node == root and (reparent or args.has("index")):
		return fail("The root node can only be renamed.")
	if _is_foreign(node, root):
		return fail("'%s' belongs to an instanced scene. Edit that scene instead." % args.node)
	var parent: Node = node.get_parent()
	if reparent:
		var target := ctx.find_node(root, args.new_parent)
		if target.error != "":
			return fail(target.error)
		if target.node == node or node.is_ancestor_of(target.node):
			return fail("A node cannot be moved into itself.")
		parent = target.node
	var undo := _begin("Move " + node.name, root)
	if reparent and parent != node.get_parent() or args.has("index"):
		var owned := []
		_owned_by(node, root, owned)
		undo.add_do_method(self, "_relocate", node, parent, int(args.get("index", -1)), owned, root)
		undo.add_undo_method(self, "_relocate", node, node.get_parent(), node.get_index(), owned, root)
	if str(args.get("new_name", "")) != "":
		undo.add_do_property(node, "name", args.new_name.validate_node_name())
		undo.add_undo_property(node, "name", node.name)
	_commit(undo, root)
	return ok("The node is now at %s. Update any script that refers to its old path." % root.get_path_to(node))


func _relocate(node: Node, parent: Node, index: int, owned: Array, root: Node) -> void:
	if node.get_parent() != parent:
		node.reparent(parent, node is Node2D or node is Node3D)
	if index >= 0:
		parent.move_child(node, clampi(index, 0, parent.get_child_count() - 1))
	for item in owned:
		item.owner = root


func duplicate_node(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var node: Node = found.node
	var root: Node = found.root
	if node == root:
		return fail("The root node cannot be duplicated. Instance the scene instead.")
	var copy := node.duplicate(Node.DUPLICATE_SIGNALS | Node.DUPLICATE_GROUPS | Node.DUPLICATE_SCRIPTS | Node.DUPLICATE_USE_INSTANTIATION)
	if str(args.get("new_name", "")) != "":
		copy.name = args.new_name.validate_node_name()
	for key in args.get("properties", {}):
		var error := Codec.assign(copy, key, args.properties[key], root)
		if error != "":
			copy.free()
			return fail(error)
	var owned := []
	_pair_owned(node, copy, root, owned)
	var undo := _begin("Duplicate " + node.name, root)
	undo.add_do_method(self, "_attach", node.get_parent(), copy, node.get_index() + 1, owned, root)
	undo.add_do_reference(copy)
	undo.add_undo_method(node.get_parent(), "remove_child", copy)
	_commit(undo, root)
	return ok("Created %s." % root.get_path_to(copy))


static func _pair_owned(source: Node, copy: Node, root: Node, out: Array) -> void:
	if source.owner == root:
		out.append(copy)
	for i in mini(source.get_child_count(), copy.get_child_count()):
		_pair_owned(source.get_child(i), copy.get_child(i), root, out)


func attach_script(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var script: Script = null
	if args.path.strip_edges() != "":
		var loaded := _load_script(found.node, args.path)
		if loaded.error != "":
			return fail(loaded.error)
		script = loaded.script
	var undo := _begin("Attach script to " + found.node.name, found.root)
	undo.add_do_method(found.node, "set_script", script)
	undo.add_undo_method(found.node, "set_script", found.node.get_script())
	_commit(undo, found.root)
	if script == null:
		return ok("Detached the script from %s." % args.node)
	var exported := PackedStringArray()
	for property in script.get_script_property_list():
		if property.usage & PROPERTY_USAGE_EDITOR and property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
			exported.append(property.name)
	return ok("Attached %s to %s.%s" % [script.resource_path, found.node.name, " Exported properties: %s." % ", ".join(exported) if not exported.is_empty() else ""])


func connect_signal(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var target := ctx.find_node(found.root, args.target)
	if target.error != "":
		return fail(target.error)
	var source: Node = found.node
	var signal_name: String = args["signal"]
	if not source.has_signal(signal_name):
		return fail("%s has no signal '%s'. Signals: %s." % [args.node, signal_name, ", ".join(source.get_signal_list().map(func(s): return s.name))])
	var callable := Callable(target.node, args.method)
	var connected := source.is_connected(signal_name, callable)
	if args.get("disconnect", false):
		if not connected:
			return fail("That connection does not exist.")
		var undo_disconnect := _begin("Disconnect " + signal_name, found.root)
		undo_disconnect.add_do_method(source, "disconnect", signal_name, callable)
		undo_disconnect.add_undo_method(source, "connect", signal_name, callable, CONNECT_PERSIST)
		_commit(undo_disconnect, found.root)
		return ok("Disconnected %s." % signal_name)
	if connected:
		return ok("Already connected.")
	var undo := _begin("Connect " + signal_name, found.root)
	undo.add_do_method(source, "connect", signal_name, callable, CONNECT_PERSIST)
	undo.add_undo_method(source, "disconnect", signal_name, callable)
	_commit(undo, found.root)
	var message := "Connected %s.%s to %s.%s()." % [args.node, signal_name, args.target, args.method]
	var script: Variant = target.node.get_script()
	if script is Script and script.get_script_method_list().any(func(m): return m.name == args.method) or target.node.has_method(args.method):
		return ok(message)
	var parameters := PackedStringArray()
	for info in source.get_signal_list():
		if info.name == signal_name:
			for a in info.args:
				parameters.append("%s: %s" % [a.name, preload("project_tools.gd")._type_name(a)])
	return ok(message + "\nThe method does not exist yet. Add to the target's script: func %s(%s) -> void:" % [args.method, ", ".join(parameters)])


func set_node_groups(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var node: Node = found.node
	var undo := _begin("Set groups of " + node.name, found.root)
	for group in args.get("add", []):
		if not node.is_in_group(group):
			undo.add_do_method(node, "add_to_group", group, true)
			undo.add_undo_method(node, "remove_from_group", group)
	for group in args.get("remove", []):
		if node.is_in_group(group):
			undo.add_do_method(node, "remove_from_group", group)
			undo.add_undo_method(node, "add_to_group", group, true)
	_commit(undo, found.root)
	return ok("Groups of %s: %s" % [args.node, ", ".join(node.get_groups().filter(func(g): return not str(g).begins_with("_")))])


# --- Tiles and animation ---

func set_tilemap_cells(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var layer := found.node as TileMapLayer
	if layer == null:
		return fail("'%s' is a %s, not a TileMapLayer." % [args.node, found.node.get_class()])
	if layer.tile_set == null:
		return fail("The layer has no tile_set. Create one with create_tileset and assign it first.")
	var legend := {}
	for symbol: String in args.get("legend", {}):
		var tile: Variant = args.legend[symbol]
		if symbol.length() != 1:
			return fail("Legend keys must be single characters, got '%s'." % symbol)
		if tile == null:
			legend[symbol] = null
			continue
		if not tile is Dictionary:
			return fail("Legend entry '%s' must be {\"source\": id, \"atlas\": [x, y]} or null." % symbol)
		var source := int(tile.get("source", layer.tile_set.get_source_id(0) if layer.tile_set.get_source_count() > 0 else 0))
		var atlas: Variant = tile.get("atlas", [0, 0])
		var coords := Vector2i(int(atlas[0]), int(atlas[1])) if atlas is Array and atlas.size() == 2 else Vector2i.ZERO
		if not layer.tile_set.has_source(source):
			return fail("The tile set has no source %d." % source)
		var atlas_source := layer.tile_set.get_source(source) as TileSetAtlasSource
		if atlas_source and not atlas_source.has_tile(coords):
			return fail("Source %d has no tile at %s." % [source, coords])
		legend[symbol] = {"source": source, "atlas": coords, "alternative": int(tile.get("alternative", 0))}
	var origin: Array = args.get("origin", [0, 0])
	if origin.size() != 2:
		return fail("origin must be [x, y].")
	var before := layer.tile_map_data
	if args.get("clear", false):
		layer.clear()
	var painted := 0
	var rows: Array = args.get("rows", [])
	for y in rows.size():
		for x in rows[y].length():
			var symbol: String = rows[y][x]
			if not legend.has(symbol):
				continue
			var cell := Vector2i(int(origin[0]) + x, int(origin[1]) + y)
			if legend[symbol] == null:
				layer.erase_cell(cell)
			else:
				layer.set_cell(cell, legend[symbol].source, legend[symbol].atlas, legend[symbol].alternative)
				painted += 1
	var after := layer.tile_map_data
	layer.tile_map_data = before
	var undo := _begin("Paint " + layer.name, found.root)
	undo.add_do_property(layer, "tile_map_data", after)
	undo.add_undo_property(layer, "tile_map_data", before)
	_commit(undo, found.root)
	return ok("Painted %d cells. The layer now has %d cells in %s." % [painted, layer.get_used_cells().size(), layer.get_used_rect()])


func create_animation(args: Dictionary) -> Dictionary:
	var found := await _find(args)
	if found.error != "":
		return fail(found.error)
	var player := found.node as AnimationPlayer
	if player == null:
		return fail("'%s' is a %s, not an AnimationPlayer." % [args.node, found.node.get_class()])
	var base := player.get_node_or_null(player.root_node)
	if base == null:
		return fail("The player's root_node '%s' does not exist." % player.root_node)
	var animation := Animation.new()
	animation.length = args.length
	animation.loop_mode = Animation.LOOP_LINEAR if args.get("loop", false) else Animation.LOOP_NONE
	for track in args.tracks:
		var path := str(track.get("path", ""))
		var node := base.get_node_or_null(NodePath(path.get_slice(":", 0) if path.get_slice(":", 0) != "" else "."))
		if node == null:
			return fail("Track path '%s': no such node below %s." % [path, base.name])
		var keys: Variant = track.get("keys", [])
		if not keys is Array or keys.is_empty():
			return fail("Track '%s' has no keys." % path)
		if keys[0].has("method"):
			var method_track := animation.add_track(Animation.TYPE_METHOD)
			animation.track_set_path(method_track, NodePath(path.get_slice(":", 0)))
			for key in keys:
				animation.track_insert_key(method_track, float(key.get("time", 0)), {"method": StringName(str(key.method)), "args": JsonUtil.normalize(key.get("args", []))})
			continue
		if not path.contains(":"):
			return fail("Track path '%s' must include a property, e.g. Sprite2D:position." % path)
		var index := animation.add_track(Animation.TYPE_VALUE)
		animation.track_set_path(index, NodePath(path))
		var property := path.substr(path.find(":") + 1)
		var discrete := false
		for key in keys:
			var value := Codec.resolve(node, property, key.get("value"), found.root)
			if value.error != "":
				return fail("Track '%s': %s" % [path, value.error])
			var final: Variant = value.value
			if property.contains(":") and not value.property == property.get_slice(":", property.get_slice_count(":") - 1):
				final = final[property.get_slice(":", property.get_slice_count(":") - 1)]
			discrete = discrete or final is bool or final is int or final is String or final is Object
			animation.track_insert_key(index, float(key.get("time", 0)), final, float(key.get("transition", 1.0)))
		if discrete:
			animation.value_track_set_update_mode(index, Animation.UPDATE_DISCRETE)
		animation.track_set_interpolation_type(index, {"nearest": Animation.INTERPOLATION_NEAREST, "cubic": Animation.INTERPOLATION_CUBIC}.get(track.get("interpolation", "linear"), Animation.INTERPOLATION_LINEAR))
	var has_library := player.has_animation_library("")
	var library := player.get_animation_library("") if has_library else AnimationLibrary.new()
	var previous: Animation = library.get_animation(args.name) if library.has_animation(args.name) else null
	var undo := _begin("Create animation " + args.name, found.root)
	if not has_library:
		undo.add_do_method(player, "add_animation_library", "", library)
		undo.add_undo_method(player, "remove_animation_library", "")
	if previous:
		undo.add_do_method(library, "remove_animation", args.name)
	undo.add_do_method(library, "add_animation", args.name, animation)
	undo.add_undo_method(library, "remove_animation", args.name)
	if previous:
		undo.add_undo_method(library, "add_animation", args.name, previous)
	if args.get("autoplay", false):
		undo.add_do_property(player, "autoplay", args.name)
		undo.add_undo_property(player, "autoplay", player.autoplay)
	_commit(undo, found.root)
	return ok("Animation '%s' has %d tracks. Animations: %s." % [args.name, animation.get_track_count(), ", ".join(player.get_animation_list())])
