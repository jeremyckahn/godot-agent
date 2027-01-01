extends "../support/test_case.gd"

const TextParser := preload("res://addons/godot_agent/llm/text_parser.gd")


## Feeds in every chunk size, since tags may be split anywhere.
func _parse(text: String, size: int) -> Dictionary:
	var parser := TextParser.new()
	var shown := ""
	var thought := ""
	for i in range(0, text.length(), size):
		var out := parser.feed(text.substr(i, size))
		shown += out.text
		thought += out.reasoning
	var tail := parser.finish()
	return {"parser": parser, "shown": shown + tail.text, "thought": thought + tail.reasoning}


func test_think_and_tool_call_for_all_chunkings() -> void:
	var source := "<think>plan it</think>Hello <b>x</b>\n<tool_call>\n{\"name\": \"a\", \"arguments\": {}}\n</tool_call> bye"
	for size in range(1, source.length() + 1):
		var result := _parse(source, size)
		eq(result.parser.reasoning, "plan it", "chunk size %d" % size)
		eq(result.parser.text, "Hello <b>x</b>\n bye")
		eq(result.parser.call_bodies.size(), 1)
		lacks(result.shown, "tool_call")
		eq(result.thought, "plan it")


func test_think_tag_in_prose_is_kept() -> void:
	eq(_parse("The <think> tag and </think> work", 3).parser.text, "The <think> tag and </think> work")


func test_orphan_closing_tag_marks_reasoning() -> void:
	var parser: TextParser = _parse("I should check.</think>Done.", 5).parser
	eq(parser.reasoning, "I should check.")
	eq(parser.text, "Done.")


func test_unclosed_blocks_at_end() -> void:
	eq(_parse("ok <tool_call>{\"name\": \"x\"}", 4).parser.call_bodies.size(), 1)
	eq(_parse("<think>still thinking", 4).parser.reasoning, "still thinking")
	eq(_parse("a < b <tool", 1).parser.text, "a < b <tool")


func test_call_body_dialects() -> void:
	eq(TextParser.parse_call_body('{"name": "read_file", "arguments": {"path": "a"}}'), {"name": "read_file", "raw": '{"path":"a"}'})
	eq(TextParser.parse_call_body('{"name": "read_file", "parameters": {"path": "a"}}').raw, '{"path":"a"}')
	eq(TextParser.parse_call_body('{"name": "read_file", "arguments": "{\\"path\\": \\"a\\"}"}').raw, '{"path": "a"}')
	var xml := TextParser.parse_call_body("<function=write_file>\n<parameter=path>\nres://a.gd\n</parameter>\n<parameter=content>\nextends Node\n\nvar x = 1\n</parameter>\n<parameter=limit>\n5\n</parameter>\n</function>")
	eq(xml.name, "write_file")
	eq(JSON.parse_string(xml.raw), {"path": "res://a.gd", "content": "extends Node\n\nvar x = 1", "limit": 5.0})
	eq(TextParser.parse_call_body("nothing here"), {})
