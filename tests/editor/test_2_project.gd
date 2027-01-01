@tool
extends "../support/editor_case.gd"


func test_settings() -> void:
	await run("set_project_settings", {"settings": {"display/window/size/viewport_width": 640, "application/config/name": "Demo", "layer_names/2d_physics/layer_1": "world", "rendering/textures/canvas_textures/default_texture_filter": "Nearest"}})
	contains(text("res://project.godot"), "window/size/viewport_width=640")
	contains(text("res://project.godot"), "2d_physics/layer_1=\"world\"")
	eq(ProjectSettings.get_setting("rendering/textures/canvas_textures/default_texture_filter"), 0)
	contains((await run("get_project_settings", {"names": ["display/window/size/viewport_width"]})).content, "640")
	contains((await run("get_project_info")).content, "640x")
	await run("set_project_settings", {"settings": {"display/window/size/viewport_width": null}})
	eq(ProjectSettings.get_setting("display/window/size/viewport_width"), 1152)
	await fails("set_project_settings", {"settings": {"display/window/size/viewport_widht": 1}}, "viewport_width")
	await fails("set_project_settings", {"settings": {"application/run/main_scene": "res://none.tscn"}}, "does not exist")


func test_input_actions() -> void:
	await run("set_input_action", {"name": "jump", "events": ["key:Space", "joy_button:a"]})
	contains(text("res://project.godot"), "jump={")
	contains((await run("get_project_info")).content, "jump [")
	await fails("set_input_action", {"name": "bad", "events": ["key:Foo"]}, "Unknown key")
	await run("set_input_action", {"name": "jump", "remove": true})
	lacks(text("res://project.godot"), "jump={")


func test_autoload_validation() -> void:
	await fails("set_autoload", {"name": "Node", "path": "res://f/hero.gd"}, "not usable")
	await fails("set_autoload", {"name": "Thing", "path": "res://nope.gd"}, "does not exist")
	await fails("set_autoload", {"name": "GodotAgentRuntime", "remove": true}, "belongs to the agent")


func test_class_docs() -> void:
	var docs: String = (await run("get_class_docs", {"class": "CharacterBody2D"})).content
	contains(docs, "func move_and_slide() -> bool")
	contains(docs, "var velocity: Vector2")
	contains(docs, "MOTION_MODE_GROUNDED=0")
	contains((await run("get_class_docs", {"class": "CharacterBody2D", "filter": "position", "inherited": true})).content, "var position: Vector2")
	await fails("get_class_docs", {"class": "CharacterBdy2D"}, "no class")
	contains((await run("get_class_docs", {"class": "KinematicBody2D"})).content, "is called CharacterBody2D in Godot 4")
	contains((await run("search_classes", {"query": "move_and_slide"})).content, "CharacterBody2D.move_and_slide()")


func test_plan() -> void:
	await run("update_plan", {"steps": [{"step": "a", "status": "done"}, {"step": "b", "status": "in_progress"}]})
	eq(plugin.agent.session.plan.size(), 2)
	contains(plugin.dock.plan_header.text, "1 of 2")
	plugin.agent.set_plan([])
