@tool
extends RefCounted
## Minimal test base. Methods named test_* are run by the harness and may await.

var failures := PackedStringArray()
var checks := 0
var host: Node
var _current := ""


func before_each() -> void:
	pass


func after_each() -> void:
	pass


func fail(message: String) -> void:
	failures.append("%s: %s" % [_current, message])


func ok(condition: bool, message := "expected true") -> void:
	checks += 1
	if not condition:
		fail(message)


func eq(actual: Variant, expected: Variant, message := "") -> void:
	checks += 1
	if typeof(actual) != typeof(expected) and not (actual is float and expected is int or actual is int and expected is float) or actual != expected:
		fail("%s\n    expected: %s\n    actual:   %s" % [message, var_to_str(expected).left(1500), var_to_str(actual).left(1500)])


func contains(text: Variant, part: String, message := "") -> void:
	checks += 1
	if not str(text).contains(part):
		fail("%s expected to contain '%s' in: %s" % [message, part, str(text).left(1500)])


func lacks(text: Variant, part: String, message := "") -> void:
	checks += 1
	if str(text).contains(part):
		fail("%s expected not to contain '%s' in: %s" % [message, part, str(text).left(1500)])


func frames(count := 1) -> void:
	for i in count:
		await (Engine.get_main_loop() as SceneTree).process_frame


func wait_for(condition: Callable, seconds := 10.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000)
	while not condition.call():
		if Time.get_ticks_msec() > deadline:
			fail("timed out waiting")
			return false
		await frames()
	return true


## Runs every test in [param directory]; returns the number of failures.
static func run_directory(directory: String, p_host: Node) -> int:
	var filter := OS.get_environment("TEST_FILTER")
	var total := 0
	var failed := 0
	var assertions := 0
	for file in DirAccess.get_files_at(directory):
		if not file.begins_with("test_") or file.get_extension() != "gd":
			continue
		var script: GDScript = load(directory.path_join(file))
		if script == null or not script.can_instantiate():
			print("FAIL %s does not compile" % file)
			failed += 1
			continue
		var suite: RefCounted = script.new()
		suite.host = p_host
		for method in suite.get_method_list():
			if not method.name.begins_with("test_") or filter != "" and not (file + "::" + method.name).contains(filter):
				continue
			suite._current = method.name
			var before: int = suite.failures.size()
			var checks_before: int = suite.checks
			await suite.before_each()
			var state := {"done": false}
			(func():
				await suite.call(method.name)
				state.done = true).call()
			var deadline := Time.get_ticks_msec() + 60000
			while not state.done:
				if Time.get_ticks_msec() > deadline:
					suite.fail("did not finish within 60 seconds")
					break
				await p_host.get_tree().process_frame
			await suite.after_each()
			total += 1
			# A script error aborts a test silently; no assertions means it never got going.
			if suite.checks == checks_before:
				suite.fail("made no assertions")
			if suite.failures.size() > before:
				failed += 1
				print("FAIL %s::%s" % [file, method.name])
				for i in range(before, suite.failures.size()):
					print("  " + suite.failures[i])
			else:
				print("ok   %s::%s" % [file, method.name])
		assertions += suite.checks
	print("\n%d tests, %d failed, %d assertions" % [total, failed, assertions])
	# With a filter, some files legitimately have nothing to run.
	return failed if total > 0 or filter != "" else 1
