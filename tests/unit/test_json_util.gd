extends "../support/test_case.gd"

const JsonUtil := preload("res://addons/godot_agent/core/json_util.gd")


func test_integral_floats_become_integers() -> void:
	eq(JsonUtil.stringify({"a": 1.0, "b": [2.0, 2.5], "c": {"d": -3.0}}), '{"a":1,"b":[2,2.5],"c":{"d":-3}}')


func test_preserves_key_order_and_rejects_nan() -> void:
	eq(JsonUtil.stringify({"z": 1, "a": NAN, "m": INF}), '{"z":1,"a":null,"m":null}')


func test_control_characters_are_escaped() -> void:
	# A terminal color in a tool result made servers answer "invalid JSON request body".
	eq(JsonUtil.stringify({"a": char(27) + "[90mx"}), '{"a":"\\u001b[90mx"}')
	for code in range(1, 32):
		var text := JsonUtil.stringify({"k" + char(code): "x" + char(code) + "\\v"})
		for i in text.length():
			ok(text.unicode_at(i) >= 32, "character %d is written raw" % code)
		lacks(text.replace("\\\\", ""), "\\v")
		if code != 11:
			eq(JSON.parse_string(text), {"k" + char(code): "x" + char(code) + "\\v"})


func test_strict_parse_reports_errors() -> void:
	ok(JsonUtil.parse('{"a": [1, true, null]}').ok)
	var bad := JsonUtil.parse('{"a": }')
	ok(not bad.ok)
	ok(bad.error != "")


func test_lenient_accepts_empty_and_double_encoded() -> void:
	eq(JsonUtil.parse_object_lenient("").value, {})
	eq(JsonUtil.parse_object_lenient("null").value, {})
	eq(JsonUtil.parse_object_lenient(JSON.stringify('{"path": "x"}')).value, {"path": "x"})


func test_lenient_repairs() -> void:
	for pair in [
		["```json\n{\"a\": 1,}\n```", {"a": 1.0}],
		["Sure! {\"a\": [1, 2, ], \"b\": True} hope this helps {}", {"a": [1.0, 2.0], "b": true}],
		["{\"code\": \"line1\nline2\tx\", \"n\": None}", {"code": "line1\nline2\tx", "n": null}],
		["{\"a\": \"it\\'s\"}", {"a": "it's"}],
		["{\"re\": \"\\d+\"}", {"re": "\\d+"}],
		["{\"s\": \"True, } [\"}", {"s": "True, } ["}],
	]:
		var parsed := JsonUtil.parse_object_lenient(pair[0])
		ok(parsed.ok, "should parse: " + pair[0])
		eq(parsed.value, pair[1])


func test_lenient_never_completes_truncated_input() -> void:
	ok(not JsonUtil.parse_object_lenient('{"path": "res://a.gd", "content": "extends No').ok)
	ok(not JsonUtil.parse_object_lenient('{"path": "res://a.gd"').ok)
	ok(not JsonUtil.parse_object_lenient('[1, 2]').ok)
