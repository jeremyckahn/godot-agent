@tool
extends "../support/editor_case.gd"
## The whole stack: chat UI, HTTP, agent loop, tools, editor and running game.

const MockServer := preload("../support/mock_server.gd")
var server: MockServer


func before_each() -> void:
	super()
	server = MockServer.new()
	server.start()
	var config = plugin.agent.config
	config.profiles.clear()
	config.add_profile({"name": "Mock", "base_url": server.url("/v1"), "model": "m", "context_window": 200000})
	config.general.permission_mode = "full_auto"
	config.save()
	plugin.dock.new_chat()


func after_each() -> void:
	server.stop()


func _finish() -> void:
	await wait_for(func(): return not plugin.agent.running, 60)


func test_builds_and_plays_a_game() -> void:
	for step in [
		["update_plan", {"steps": [{"step": "Build", "status": "in_progress"}]}],
		["set_input_action", {"name": "move_right", "events": ["key:D", "key:Right"]}],
		["create_image", {"path": "res://e/hero.png", "rows": ["##", "##"], "palette": {"#": "orange"}, "pixel_size": 16}],
		["create_sound", {"path": "res://e/step.wav", "tones": [{"wave": "square", "duration": 0.05}]}],
		["write_file", {"path": "res://e/hero.gd", "content": "extends CharacterBody2D\n\nfunc _physics_process(_delta: float) -> void:\n\tvelocity.x = Input.get_action_strength(\"move_right\") * 200.0\n\tmove_and_slide()\n"}],
		["create_scene", {"path": "res://e/hero.tscn", "root_type": "CharacterBody2D", "root_name": "Hero", "children": [{"type": "Sprite2D", "name": "Sprite", "properties": {"texture": "res://e/hero.png"}}, {"type": "CollisionShape2D", "name": "Shape", "properties": {"shape": {"type": "RectangleShape2D", "size": [32, 32]}}}]}],
		["attach_script", {"scene": "res://e/hero.tscn", "node": ".", "path": "res://e/hero.gd"}],
		["create_scene", {"path": "res://e/main.tscn", "root_type": "Node2D", "root_name": "Main", "children": []}],
		["add_node", {"scene": "res://e/main.tscn", "type": "res://e/hero.tscn", "name": "Hero", "properties": {"position": [100, 100]}}],
		["set_project_settings", {"settings": {"application/run/main_scene": "res://e/main.tscn"}}],
		["run_project", {"wait_seconds": 1}],
		["send_game_input", {"steps": [{"action": "move_right", "duration": 0.5}]}],
		["inspect_game", {"node": "Hero", "properties": ["position"]}],
		["stop_project", {}],
	]:
		server.responses.append(MockServer.openai("", [step]))
	server.responses.append(MockServer.openai("Your game is **ready**."))
	plugin.dock.input.text = "Make a game"
	plugin.dock.submit()
	await _finish()
	var results: Array = plugin.agent.session.messages.filter(func(m): return m.role == "tool")
	eq(results.size(), 14)
	for result in results:
		ok(not result.get("is_error", false), "%s: %s" % [result.name, result.content])
		lacks(result.content, "Problems found")
	var moved: Dictionary = JSON.parse_string(results[12].content)
	ok(moved.properties.position[0] > 150, "the hero moved: %s" % results[12].content)
	eq(plugin.agent.session.messages[-1].content, "Your game is **ready**.")
	contains(server.requests[0].json.messages[0].content, "You are Godot Agent")
	eq(server.requests[0].json.messages[0], server.requests[-1].json.messages[0], "the system prompt is stable")
	# Everything is saved without an explicit save_scene call.
	contains(text("res://e/main.tscn"), "Hero")
	contains(text("res://e/hero.tscn"), "hero.gd")


func test_approval_card_and_deny() -> void:
	plugin.agent.config.general.permission_mode = "ask"
	server.responses.append(MockServer.openai("", [["write_file", {"path": "res://e/secret.txt", "content": "x"}]]))
	server.responses.append(MockServer.openai("Understood."))
	plugin.dock.input.text = "write"
	plugin.dock.submit()
	await wait_for(func(): return plugin.agent.pending_approval != null)
	var card: Control = plugin.dock.transcript.get_child(-1)
	eq(card.approval.preview.title, "res://e/secret.txt")
	eq(card.approval.preview.diff.new, "x")
	card.feedback.text = "not now"
	card.deny.pressed.emit()
	await _finish()
	ok(not FileAccess.file_exists("res://e/secret.txt"))
	contains(plugin.agent.session.messages[2].content, "not now")


func test_revert_restores_files_scenes_and_settings() -> void:
	await run("create_scene", {"path": "res://e/r.tscn", "root_type": "Node2D"})
	var name_before: String = ProjectSettings.get_setting("application/config/name")
	server.responses.append(MockServer.openai("", [["add_node", {"scene": "res://e/r.tscn", "type": "Node", "name": "Extra"}], ["write_file", {"path": "res://e/new.gd", "content": "extends Node\n"}],
		["set_project_settings", {"settings": {"application/config/name": "Changed"}}], ["set_input_action", {"name": "zap", "events": ["key:Z"]}]]))
	server.responses.append(MockServer.openai("Done"))
	plugin.dock.input.text = "change things"
	plugin.dock.submit()
	await _finish()
	contains(text("res://e/r.tscn"), "Extra")
	plugin.dock._revert_turn = plugin.agent.session.messages[0].turn
	plugin.dock._on_revert_confirmed()
	await frames(20)
	lacks(text("res://e/r.tscn"), "Extra")
	ok(not FileAccess.file_exists("res://e/new.gd"))
	eq(ProjectSettings.get_setting("application/config/name"), name_before)
	ok(not ProjectSettings.has_setting("input/zap"))
	ok(ProjectSettings.has_setting("autoload/GodotAgentRuntime"))
	await run("open_scene", {"path": "res://e/r.tscn"})
	ok(not EditorInterface.get_edited_scene_root().has_node("Extra"), "the open scene is reloaded")


func test_history_and_transcript() -> void:
	server.responses.append(MockServer.openai("Look:\n```gdscript\nvar a = 1\n```\n", [["get_project_info", {}]]))
	server.responses.append(MockServer.openai("Bye"))
	plugin.dock.input.text = "first chat"
	plugin.dock.submit()
	await _finish()
	var id: String = plugin.agent.session.id
	var count: int = plugin.dock.transcript.get_child_count()
	plugin.dock.new_chat()
	plugin.dock._fill_history()
	var popup: PopupMenu = plugin.dock.history_menu.get_popup()
	contains(popup.get_item_text(0), "first chat")
	plugin.dock._on_history_selected(0)
	eq(plugin.agent.session.id, id)
	eq(plugin.dock.transcript.get_child_count(), count, "a reopened chat looks the same")


func test_long_waits_are_visible() -> void:
	plugin.dock._set_status("Thinking…")
	eq(plugin.dock._status_text(), "Thinking…")
	plugin.dock._progress_at -= 42000
	contains(plugin.dock._status_text(), "Waiting for the model… 42 s")
	plugin.dock._note_progress()
	eq(plugin.dock._status_text(), "Thinking…")


func test_settings_dialog() -> void:
	var dialog = plugin.dock.settings
	dialog.open()
	dialog.add_preset(dialog.Config.PRESETS[0])
	dialog.fields.model.text = "qwen3"
	dialog.fields.context_window.value = 40000
	dialog.fields.extra_body.text = "{oops"
	dialog._store_form()
	dialog._on_save()
	contains(dialog.status.text, "JSON object")
	dialog.fields.extra_body.text = "{\"options\": {\"top_k\": 5}}"
	dialog.fields.temperature.text = "0.4"
	dialog._store_form()
	dialog._on_save()
	var saved = dialog.Config.new(plugin.agent.config.path)
	eq(saved.profiles.size(), 2)
	var profile: Dictionary = saved.active_profile()
	eq([profile.api, profile.model, profile.context_window, profile.temperature], ["ollama", "qwen3", 40000, 0.4])
	eq(profile.extra_body.options.top_k, 5.0)
	# Connection test against the mock.
	dialog.open()
	dialog._on_select(0)
	server.responses.append(MockServer.openai("", [["report_ready", {"message": "ready"}]]))
	await dialog._on_test()
	contains(dialog.status.text, "Works")
	server.responses.append(MockServer.openai("no tools for you"))
	await dialog._on_test()
	contains(dialog.status.text, "did not call a tool")
	server.json({"data": [{"id": "model-a"}]})
	await dialog._on_fetch_models()
	contains(dialog.status.text, "1 models")
	dialog.hide()


func test_dock_is_visible_by_default() -> void:
	ok(plugin.dock.is_visible_in_tree(), "the chat is not hidden behind another tab")
	ok(plugin.dock.size.x >= 250, "width %s" % plugin.dock.size.x)


func test_editor_state_mentions_scene() -> void:
	await run("open_scene", {"path": "res://e/r.tscn"})
	contains(plugin.describe_editor_state(), "res://e/r.tscn")


func test_missing_profile_opens_settings() -> void:
	plugin.agent.config.profiles.clear()
	plugin.dock.input.text = "hi"
	plugin.dock.submit()
	ok(not plugin.agent.running)
	eq(plugin.dock.input.text, "hi", "the message is not lost")
	plugin.dock.settings.hide()
