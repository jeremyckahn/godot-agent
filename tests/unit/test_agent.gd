extends "../support/test_case.gd"

const Agent := preload("res://addons/godot_agent/core/agent.gd")
const Config := preload("res://addons/godot_agent/core/config.gd")
const SessionStore := preload("res://addons/godot_agent/core/session_store.gd")
const Checkpoints := preload("res://addons/godot_agent/core/checkpoints.gd")
const Registry := preload("res://addons/godot_agent/tools/tool_registry.gd")
const MockServer := preload("../support/mock_server.gd")

var server: MockServer
var config: Config
var registry: Registry
var agent: Agent
var executed := []
var notices := []
var root := OS.get_cache_dir().path_join("godot_agent_test_%d" % OS.get_process_id())


func before_each() -> void:
	server = MockServer.new()
	server.start()
	config = Config.new()
	config.add_profile({"base_url": server.url("/v1"), "model": "m", "context_window": 100000, "max_retries": 0})
	config.general.permission_mode = Config.MODE_FULL_AUTO
	registry = Registry.new()
	executed = []
	notices = []
	registry.add("look", "read", "", {"path": {"type": "string"}}, func(a): executed.append(["look", a]); return Registry.success("seen"))
	registry.add("change", "edit", "", {"path*": {"type": "string"}, "count": {"type": "integer"}}, _change, {"core": true})
	registry.add("shell", "execute", "", {}, func(a): executed.append(["shell", a]); return Registry.success("ran"))
	agent = Agent.new(config, registry, SessionStore.new(root.path_join("s")), Checkpoints.new(root.path_join("c")))
	agent.system_prompt_provider = func(): return "SYSTEM"
	agent.notice.connect(func(t, _e): notices.append(t))


func after_each() -> void:
	server.stop()


func _change(args: Dictionary) -> Dictionary:
	executed.append(["change", args])
	await frames(2)
	return Registry.success("changed")


func _roles() -> Array:
	return agent.session.messages.map(func(m): return m.role)


func test_multi_step_turn() -> void:
	server.responses.append(MockServer.openai("Looking", [["look", {"path": "a"}], ["change", {"path": "b", "count": "3"}]]))
	server.responses.append(MockServer.openai("All done"))
	var finished := []
	agent.turn_finished.connect(func(r): finished.append(r))
	await agent.send("do it")
	eq(finished, ["done"])
	eq(executed, [["look", {"path": "a"}], ["change", {"path": "b", "count": 3}]])
	eq(_roles(), ["user", "assistant", "tool", "tool", "assistant"])
	eq(server.requests[1].json.messages.size(), 5)
	eq(server.requests[0].json.messages[0].content, "SYSTEM")
	eq(agent.session.usage.input, 200)
	eq(agent.session.title, "do it")
	ok(not agent.running)


func test_editor_state_is_sent_but_not_displayed() -> void:
	agent.state_provider = func(): return "Open scene: x"
	server.responses.append(MockServer.openai("ok"))
	await agent.send("hi", [], "- file res://a")
	contains(server.requests[0].json.messages[1].content, "Open scene: x")
	contains(server.requests[0].json.messages[1].content, "- file res://a")
	eq(agent.session.messages[0].display, "hi")


func test_bad_calls_are_reported_to_the_model() -> void:
	server.responses.append(MockServer.openai("", [["nope", {}], ["change", {}], ["change", {"path": "a", "colour": 1}], ["change", "{\"path\": \"unfinished"]]))
	server.responses.append(MockServer.openai("sorry"))
	await agent.send("x")
	var results: Array = agent.session.messages.filter(func(m): return m.role == "tool")
	eq(results.size(), 4)
	contains(results[0].content, "Unknown tool 'nope'")
	contains(results[1].content, "Missing required argument 'path'")
	contains(results[2].content, "Unknown argument 'colour'")
	contains(results[3].content, "not valid JSON")
	ok(results.all(func(m): return m.is_error))
	eq(executed, [])


func test_truncated_call_is_not_executed() -> void:
	server.responses.append(MockServer.openai("", [["change", {"path": "a"}]], "length"))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	eq(executed, [])
	contains(agent.session.messages[2].content, "cut off")


func test_truncated_text_continues() -> void:
	server.responses.append(MockServer.openai("part one", [], "length"))
	server.responses.append(MockServer.openai("part two"))
	await agent.send("x")
	eq(server.requests.size(), 2)


func test_approvals() -> void:
	config.general.permission_mode = Config.MODE_ASK
	var asked := []
	agent.approval_requested.connect(func(a):
		asked.append(a.call.name)
		var decision: Array = [["allow", ""], ["deny", "use blue"], ["always", ""]][asked.size() - 1]
		a.resolve.call_deferred(decision[0], decision[1]))
	server.responses.append(MockServer.openai("", [["look", {}], ["change", {"path": "1"}], ["change", {"path": "2"}], ["change", {"path": "3"}], ["change", {"path": "4"}]]))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	eq(asked, ["change", "change", "change"], "reading never asks, 'always' stops asking")
	eq(executed.map(func(e): return e[1].get("path", "")), ["", "1", "3", "4"])
	contains(agent.session.messages[4].content, "use blue")
	eq(config.general.always_allow, ["change"])


func test_auto_edit_still_asks_for_commands() -> void:
	config.general.permission_mode = Config.MODE_AUTO_EDIT
	ok(config.is_allowed("change", "edit"))
	ok(config.is_allowed("x", "run"))
	ok(not config.is_allowed("shell", "execute"))


func test_cancel_while_waiting_for_approval() -> void:
	config.general.permission_mode = Config.MODE_ASK
	agent.approval_requested.connect(func(_a): agent.cancel.call_deferred())
	server.responses.append(MockServer.openai("", [["change", {"path": "1"}], ["change", {"path": "2"}]]))
	await agent.send("x")
	eq(executed, [])
	eq(_roles(), ["user", "assistant", "tool", "tool"], "every call is answered, so the chat can continue")
	server.responses.append(MockServer.openai("fine"))
	await agent.send("go on")
	eq(server.requests.size(), 2)
	eq(agent.session.messages[-1].content, "fine")


## Some servers never close the connection after a reply.
func test_connection_left_open_after_reply() -> void:
	var text := "data: {\"choices\":[{\"delta\":{\"content\":\"abc\"}%s}]}\n\n"
	var notices := []
	agent.notice.connect(func(t, _e): notices.append(t))
	for body: String in [text % "" + "data: [DONE]\n\n", text % ",\"finish_reason\":\"stop\""]:
		server.responses.append({"chunks": [body], "hang": true})
		var start := Time.get_ticks_msec()
		await agent.send("x")
		ok(Time.get_ticks_msec() - start < 10000)
		eq(agent.session.messages[-1].content, "abc")
	eq(notices, [])


func test_reply_without_end_marker_is_pointed_out() -> void:
	var notices := []
	agent.notice.connect(func(t, _e): notices.append(t))
	server.responses.append({"chunks": ["data: {\"choices\":[{\"delta\":{\"content\":\"abc\"}}]}\n\n"]})
	await agent.send("x")
	eq(agent.session.messages[-1].content, "abc")
	eq(notices.size(), 1)
	contains(notices[0], "may be cut off")


func test_cancel_while_streaming() -> void:
	server.responses.append({"chunks": ["data: {\"choices\":[{\"delta\":{\"content\":\"abc\"}}]}\n\n"], "hang": true})
	agent.text_delta.connect(func(_t): agent.cancel())
	await agent.send("x")
	ok(not agent.running)
	eq(_roles(), ["user"])


func test_messages_queued_while_running() -> void:
	server.responses.append(func(_r):
		agent.send("also this")
		return MockServer.openai("", [["look", {}]]))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	eq(_roles(), ["user", "assistant", "tool", "user", "assistant"])
	eq(server.requests[1].json.messages[-1].content, "also this")


func test_going_in_circles_gets_a_hint() -> void:
	for path in ["a", "b", "a"]:
		server.responses.append(MockServer.openai("", [["missing_tool", {"path": path}]]))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	lacks(agent.session.messages[4].content, "already failed")
	contains(agent.session.messages[6].content, "already failed")


func test_repeated_calls_get_a_hint() -> void:
	for i in 3:
		server.responses.append(MockServer.openai("", [["look", {"path": "same"}]]))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	lacks(agent.session.messages[4].content, "identical call")
	contains(agent.session.messages[6].content, "identical call 3 times")


func test_step_limit() -> void:
	config.general.max_steps = 2
	for i in 3:
		server.responses.append(MockServer.openai("", [["look", {"path": str(i)}]]))
	await agent.send("x")
	eq(server.requests.size(), 2)
	contains(notices[-1], "2 steps")


func test_error_keeps_the_conversation_usable() -> void:
	server.json({"error": {"message": "boom"}}, 400)
	await agent.send("x")
	contains(notices[-1], "boom")
	server.responses.append(MockServer.openai("ok"))
	await agent.send("again")
	eq(_roles(), ["user", "user", "assistant"])
	eq(server.requests[1].json.messages.size(), 2, "adjacent user messages are merged for strict templates")


func test_unconfigured_profile() -> void:
	config.profiles[0].model = ""
	await agent.send("x")
	contains(notices[0], "Choose a model")
	eq(agent.session.messages.size(), 0)


func test_compaction_when_context_fills() -> void:
	# The mock always reports 120 tokens, so growth comes from the estimate.
	config.profiles[0].context_window = 700
	registry.add("big", "read", "", {}, func(_a): return Registry.success("x".repeat(9000)))
	server.responses.append(MockServer.openai("", [["big", {}]]))
	server.responses.append(func(r):
		contains(r.json.messages[-1].content, "Write a summary")
		return MockServer.openai("SUMMARY TEXT"))
	server.responses.append(MockServer.openai("finished"))
	await agent.send("original request")
	var summaries: Array = agent.session.messages.filter(func(m): return m.get("kind", "") == "summary")
	ok(summaries.size() >= 1, "should have compacted")
	contains(summaries[0].content, "SUMMARY TEXT")
	contains(summaries[0].content, "original request")
	var after: Array = agent.active_messages()
	eq(after[0].get("kind"), "summary")
	ok(agent.session.messages.size() > after.size(), "the full transcript is kept for display")


func test_recovers_from_context_overflow() -> void:
	server.responses.append(MockServer.openai("", [["look", {}]]))
	server.json({"error": {"message": "This model's maximum context length is 10 tokens"}}, 400)
	server.responses.append(MockServer.openai("ok"))
	await agent.send("remember me")
	eq(agent.session.messages[-1].content, "ok")
	contains(server.requests[2].json.messages[1].content, "remember me")


func test_images_only_with_vision() -> void:
	registry.add("shot", "read", "", {}, func(_a): return Registry.success("pic", [{"mime": "image/png", "data": "QQ=="}]))
	server.responses.append(MockServer.openai("", [["shot", {}]]))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	ok(not agent.session.messages[2].has("images"))
	contains(agent.session.messages[2].content, "no vision")
	config.profiles[0].vision = true
	server.responses.append(MockServer.openai("", [["shot", {}]]))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	contains(server.requests[-1].body, "data:image/png;base64,QQ==")


func test_crashing_tool_does_not_hang() -> void:
	registry.add("crash", "read", "", {}, func(_a): return null)
	server.responses.append(MockServer.openai("", [["crash", {}]]))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	contains(agent.session.messages[2].content, "internal error")


func test_sessions_persist_and_repair() -> void:
	server.responses.append(MockServer.openai("reply"))
	await agent.send("saved chat")
	var id: String = agent.session.id
	# Simulate the editor closing in the middle of a tool call.
	agent.session.messages.append({"role": "assistant", "content": "", "tool_calls": [{"id": "z", "name": "look", "raw": "{}"}]})
	agent.store.save(agent.session)
	var store := SessionStore.new(root.path_join("s"))
	ok(store.list_sessions().any(func(s): return s.id == id and s.title == "saved chat"))
	agent.new_session()
	eq(agent.session.messages.size(), 0)
	ok(agent.open_session(id))
	eq(agent.session.messages[-1].tool_call_id, "z")
	contains(agent.session.messages[-1].content, "Interrupted")
	store.delete_session(id)
	ok(not agent.open_session(id))


func test_revert() -> void:
	var file := root.path_join("file.txt")
	var made := root.path_join("sub/new.txt")
	DirAccess.make_dir_recursive_absolute(made.get_base_dir())
	FileAccess.open(file, FileAccess.WRITE).store_string("original")
	registry.add("write", "edit", "", {"text*": {"type": "string"}}, func(a):
		agent.checkpoints.record(file)
		agent.checkpoints.record(made)
		FileAccess.open(file, FileAccess.WRITE).store_string(a.text)
		FileAccess.open(made, FileAccess.WRITE).store_string(a.text)
		return Registry.success("ok"))
	for text in ["first", "second"]:
		server.responses.append(MockServer.openai("", [["write", {"text": text}]]))
		server.responses.append(MockServer.openai("ok"))
		await agent.send(text)
	var turns: Array = agent.session.messages.filter(func(m): return m.has("turn")).map(func(m): return m.turn)
	eq(agent.revert_from(turns[1]).size(), 2)
	eq(FileAccess.get_file_as_string(file), "first")
	eq(agent.revert_from(turns[0]).size(), 2)
	eq(FileAccess.get_file_as_string(file), "original")
	ok(not FileAccess.file_exists(made))
	server.responses.append(MockServer.openai("ok"))
	await agent.send("continue")
	contains(server.requests[-1].json.messages[-1].content, "reverted your file changes")


func test_compact_toolset() -> void:
	config.profiles[0].compact_tools = true
	server.responses.append(MockServer.openai("ok"))
	await agent.send("x")
	eq(server.requests[0].json.tools.map(func(t): return t.function.name), ["change"])
