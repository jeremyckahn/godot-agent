@tool
extends "toolset.gd"
## Resources and generated assets.

const WAVES := ["sine", "square", "triangle", "saw", "noise"]
const MIX_RATE := 44100
const MAX_IMAGE_SIZE := 4096


func register(r: Registry) -> void:
	r.add("create_resource", "edit", "Create a .tres resource: material, theme, shape, curve, custom Resource class, etc.", {
		"path*": S, "type*": str_arg("Engine or script class"), "properties": obj_arg("Property values"), "overwrite": B,
	}, create_resource, {"core": true})
	r.add("get_resource", "read", "Inspect a resource or imported asset: type, properties, size, duration.", {"path*": S}, get_resource)
	r.add("set_resource_properties", "edit", "Change properties of a saved resource.", {"path*": S, "properties*": {"type": "object"}}, set_resource_properties)
	r.add("create_image", "edit", "Create a .png from SVG markup, or from pixel art rows with a palette.", {
		"path*": S, "svg": str_arg("Complete <svg> document with width and height"), "scale": num_arg("SVG scale; default 1"),
		"rows": list_arg("Pixel art: one string per row, one character per pixel"),
		"palette": obj_arg("Character to color, e.g. {\"#\": \"#222034\", \".\": \"transparent\"}"),
		"pixel_size": int_arg("Upscale factor for pixel art; default 1"),
	}, create_image, {"core": true})
	r.add("create_sound", "edit", "Synthesize a .wav sound effect or simple tune from layered tones.", {
		"path*": S,
		"tones*": list_arg("Each tone: {wave: sine|square|triangle|saw|noise, frequency: Hz or note like \"C4\", frequency_end: glide target, start: s, duration: s, volume: 0-1, attack: s, release: s, duty: 0-1}", {"type": "object"}),
		"loop": bool_arg("Loop on playback, for music"),
	}, create_sound, {"core": true})
	r.add("create_sprite_frames", "edit", "Create a SpriteFrames resource for AnimatedSprite2D.", {
		"path*": S, "animations*": list_arg("{name, fps, loop, frames: [\"res://a.png\", ...]} or {name, fps, loop, sheet: \"res://sheet.png\", frame_size: [w, h], frames: [0, 1, 2]} with frame indices counted row by row", {"type": "object"}),
	}, create_sprite_frames)
	r.add("create_tileset", "edit", "Create a TileSet from tile sheets. Each sheet becomes a source, numbered from 0.", {
		"path*": S, "tile_size*": list_arg("[w, h]", I),
		"sources*": list_arg("{texture: path, solid: \"all\" or [[x, y], ...] for tiles with full collision, one_way: [[x, y], ...]}", {"type": "object"}),
	}, create_tileset)
	r.add("set_import_settings", "edit", "Change import settings of an asset and reimport it. Without settings, lists the current ones.", {
		"path*": S, "settings": obj_arg("e.g. {\"edit/loop_mode\": 1} or {\"mipmaps/generate\": true}"),
	}, set_import_settings)
	r.add("download_file", "execute", "Download a file from the internet into the project.", {
		"url*": S, "path*": S,
	}, download_file, {"preview": func(a): return {"title": "Download", "code": "%s\n→ %s" % [a.url, a.path]}})


func _target(raw: String, extensions: Array) -> Dictionary:
	var target := ctx.resolve_path(raw, true)
	if target.error == "" and not target.path.get_extension().to_lower() in extensions:
		target.error = "The path must end in .%s." % " or .".join(extensions)
	return target


# --- Resources ---

func create_resource(args: Dictionary) -> Dictionary:
	var target := _target(args.path, ["tres", "res", "material", "theme"])
	if target.error != "":
		return fail(target.error)
	if FileAccess.file_exists(target.path) and not args.get("overwrite", false):
		return fail("%s already exists. Use set_resource_properties, or pass overwrite." % target.path)
	var spec: Dictionary = args.get("properties", {}).duplicate()
	spec["type"] = args.type
	var made := Codec.make_resource(spec)
	if made.error != "":
		return fail(made.error)
	var error := ctx.save_resource(made.value, target.path)
	if error != "":
		return fail(error)
	await ctx.sync_files([target.path])
	return ok("Created %s (%s)." % [target.path, args.type])


func get_resource(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path)
	if target.error != "" or not ResourceLoader.exists(target.path):
		return fail("Resource '%s' does not exist." % args.path)
	var resource := load(target.path)
	if resource == null:
		return fail("'%s' could not be loaded." % args.path)
	var out := {"type": resource.get_class()}
	if resource is Texture2D:
		out["size"] = [resource.get_width(), resource.get_height()]
	elif resource is AudioStream:
		out["seconds"] = snappedf(resource.get_length(), 0.01)
	elif resource is PackedScene:
		return fail("Use get_scene_tree for scenes.")
	elif resource is TileSet:
		out["tile_size"] = Codec.to_json(resource.tile_size)
		out["sources"] = []
		for i in resource.get_source_count():
			var id: int = resource.get_source_id(i)
			var source: TileSetSource = resource.get_source(id)
			var tiles := []
			for t in mini(source.get_tiles_count(), 100):
				tiles.append(Codec.to_json(source.get_tile_id(t)))
			out.sources.append({"id": id, "texture": source.texture.resource_path if source is TileSetAtlasSource and source.texture else "", "tiles": tiles})
	elif resource is SpriteFrames:
		out["animations"] = {}
		for name in resource.get_animation_names():
			out.animations[name] = "%d frames at %s fps" % [resource.get_frame_count(name), resource.get_animation_speed(name)]
	else:
		out["properties"] = Codec.changed_properties(resource)
	return ok("%s %s" % [target.path, pretty(out)])


func set_resource_properties(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path, true)
	if target.error != "":
		return fail(target.error)
	if not ResourceLoader.exists(target.path):
		return fail("%s does not exist." % target.path)
	if FileAccess.file_exists(target.path + ".import"):
		return fail("%s is an imported asset. Use set_import_settings." % target.path)
	var resource := load(target.path)
	for key in args.properties:
		var error := Codec.assign(resource, key, args.properties[key])
		if error != "":
			return fail(error)
	var save_error := ctx.save_resource(resource, target.path)
	if save_error != "":
		return fail(save_error)
	await ctx.sync_files([target.path])
	return ok("Updated %s: %s" % [target.path, pretty(Codec.changed_properties(resource))])


# --- Images ---

func create_image(args: Dictionary) -> Dictionary:
	var target := _target(args.path, ["png"])
	if target.error != "":
		return fail(target.error)
	var image: Image
	if str(args.get("svg", "")) != "":
		image = Image.new()
		if image.load_svg_from_string(args.svg, clampf(args.get("scale", 1.0), 0.05, 20.0)) != OK or image.is_empty():
			return fail("The SVG could not be rendered. It must be a complete <svg> element with width, height and valid XML; <text> is not supported.")
	elif not args.get("rows", []).is_empty():
		var drawn := draw_pixels(args.rows, args.get("palette", {}))
		if drawn.error != "":
			return fail(drawn.error)
		image = drawn.image
		var factor := clampi(args.get("pixel_size", 1), 1, 64)
		image.resize(image.get_width() * factor, image.get_height() * factor, Image.INTERPOLATE_NEAREST)
	else:
		return fail("Pass either svg, or rows with a palette.")
	if image.get_width() > MAX_IMAGE_SIZE or image.get_height() > MAX_IMAGE_SIZE:
		return fail("The image is larger than %d pixels." % MAX_IMAGE_SIZE)
	var error := ctx.write_bytes(target.path, image.save_png_to_buffer())
	if error != "":
		return fail(error)
	await ctx.sync_files([target.path])
	return ok("Created %s (%dx%d)." % [target.path, image.get_width(), image.get_height()], [encode_image(image)])


## Returns {image, error}.
static func draw_pixels(rows: Array, palette: Dictionary) -> Dictionary:
	var width := 0
	for row: String in rows:
		width = maxi(width, row.length())
	if width == 0 or width > MAX_IMAGE_SIZE or rows.size() > MAX_IMAGE_SIZE:
		return {"image": null, "error": "The image size %dx%d is not valid." % [width, rows.size()]}
	var colors := {" ": Color.TRANSPARENT}
	for symbol: String in palette:
		var color := Codec.from_json(palette[symbol], {"type": TYPE_COLOR})
		if symbol.length() != 1 or color.error != "":
			return {"image": null, "error": "Palette entry '%s' is not valid. %s" % [symbol, color.error]}
		colors[symbol] = color.value
	if not colors.has("."):
		colors["."] = Color.TRANSPARENT
	var image := Image.create_empty(width, rows.size(), false, Image.FORMAT_RGBA8)
	for y in rows.size():
		var row: String = rows[y]
		for x in row.length():
			if not colors.has(row[x]):
				return {"image": null, "error": "Row %d uses '%s', which is not in the palette." % [y, row[x]]}
			image.set_pixel(x, y, colors[row[x]])
	return {"image": image, "error": ""}


## PNG payload for vision models, downscaled to keep requests small.
static func encode_image(source: Image, max_side := 1024) -> Dictionary:
	var image: Image = source.duplicate()
	if image.is_compressed():
		image.decompress()
	var side := maxi(image.get_width(), image.get_height())
	if side > max_side:
		image.resize(maxi(1, image.get_width() * max_side / side), maxi(1, image.get_height() * max_side / side), Image.INTERPOLATE_LANCZOS)
	return {"mime": "image/png", "data": Marshalls.raw_to_base64(image.save_png_to_buffer())}


# --- Sound ---

func create_sound(args: Dictionary) -> Dictionary:
	var target := _target(args.path, ["wav"])
	if target.error != "":
		return fail(target.error)
	var made := synthesize(args.tones)
	if made.error != "":
		return fail(made.error)
	ctx.record(target.path)
	DirAccess.make_dir_recursive_absolute(target.path.get_base_dir())
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = MIX_RATE
	stream.data = made.data
	if stream.save_to_wav(target.path) != OK:
		return fail("Could not write %s." % target.path)
	await ctx.sync_files([target.path])
	if args.get("loop", false):
		var error := await _apply_import(target.path, {"edit/loop_mode": 2})
		if error != "":
			return fail(error)
	return ok("Created %s (%.2f s)." % [target.path, made.data.size() / 2.0 / MIX_RATE])


## Mixes tones to 16-bit mono PCM. Returns {data, error}.
static func synthesize(tones: Array) -> Dictionary:
	if tones.is_empty():
		return {"data": null, "error": "Pass at least one tone."}
	var total := 0.0
	var parsed := []
	for tone: Dictionary in tones:
		var wave := str(tone.get("wave", "sine"))
		if not wave in WAVES:
			return {"data": null, "error": "Unknown wave '%s'. Options: %s." % [wave, ", ".join(WAVES)]}
		var from := note_frequency(tone.get("frequency", 440.0))
		var to := note_frequency(tone.get("frequency_end", tone.get("frequency", 440.0)))
		if wave != "noise" and (from <= 0.0 or to <= 0.0):
			return {"data": null, "error": "Invalid frequency '%s'. Use Hz or a note such as C4 or F#5." % str(tone.get("frequency"))}
		var duration := clampf(float(tone.get("duration", 0.2)), 0.001, 120.0)
		var start := maxf(float(tone.get("start", 0.0)), 0.0)
		parsed.append({
			"wave": wave, "from": maxf(from, 1.0), "to": maxf(to, 1.0), "duration": duration, "start": start,
			"volume": clampf(float(tone.get("volume", 0.5)), 0.0, 1.0),
			"attack": maxf(float(tone.get("attack", 0.005)), 0.0005),
			"release": clampf(float(tone.get("release", duration * 0.5)), 0.002, duration),
			"duty": clampf(float(tone.get("duty", 0.5)), 0.05, 0.95),
		})
		total = maxf(total, start + duration)
	if total > 120.0:
		return {"data": null, "error": "Sounds are limited to 120 seconds."}
	var mix := PackedFloat32Array()
	mix.resize(int(ceil(total * MIX_RATE)))
	var random := RandomNumberGenerator.new()
	random.seed = 1 # Same input, same sound.
	for tone in parsed:
		var phase := 0.0
		var held := 0.0
		var count := int(tone.duration * MIX_RATE)
		var offset := int(tone.start * MIX_RATE)
		for i in mini(count, mix.size() - offset):
			var t := float(i) / MIX_RATE
			var frequency: float = tone.from * pow(tone.to / tone.from, t / tone.duration)
			var previous := phase
			phase = fmod(phase + frequency / MIX_RATE, 1.0)
			var sample := 0.0
			match tone.wave:
				"sine": sample = sin(phase * TAU)
				"square": sample = 1.0 if phase < tone.duty else -1.0
				"triangle": sample = 4.0 * absf(phase - 0.5) - 1.0
				"saw": sample = 2.0 * phase - 1.0
				"noise":
					# Sample-and-hold, so that frequency controls how bright the noise is.
					if phase < previous or i == 0 or frequency >= MIX_RATE * 0.5:
						held = random.randf_range(-1.0, 1.0)
					sample = held
			var envelope := minf(t / tone.attack, 1.0) * minf((tone.duration - t) / tone.release, 1.0)
			mix[offset + i] += sample * envelope * tone.volume
	var peak := 1.0
	for value in mix:
		peak = maxf(peak, absf(value))
	var data := PackedByteArray()
	data.resize(mix.size() * 2)
	for i in mix.size():
		data.encode_s16(i * 2, int(mix[i] / peak * 32767.0))
	return {"data": data, "error": ""}


## Converts Hz or a note name such as "A4", "C#5" or "Eb3" to Hz; 0 when invalid.
static func note_frequency(value: Variant) -> float:
	if value is float or value is int:
		return float(value)
	var text := str(value)
	if text.is_valid_float():
		return text.to_float()
	var m := RegEx.create_from_string("^([A-Ga-g])([#b]?)(-?\\d)$").search(text.strip_edges())
	if m == null:
		return 0.0
	var semitone: int = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}[m.get_string(1).to_upper()]
	semitone += {"#": 1, "b": -1, "": 0}[m.get_string(2)]
	return 440.0 * pow(2.0, (semitone - 9) / 12.0 + int(m.get_string(3)) - 4)


# --- Sprite frames, tile sets, imports ---

func create_sprite_frames(args: Dictionary) -> Dictionary:
	var target := _target(args.path, ["tres", "res"])
	if target.error != "":
		return fail(target.error)
	var frames := SpriteFrames.new()
	for spec: Dictionary in args.animations:
		var name := str(spec.get("name", "default"))
		if not frames.has_animation(name):
			frames.add_animation(name)
		frames.set_animation_speed(name, float(spec.get("fps", 8)))
		frames.set_animation_loop(name, bool(spec.get("loop", true)))
		var sheet: Texture2D = null
		var size := Vector2i.ZERO
		if spec.has("sheet"):
			var loaded := Codec.make_resource(spec.sheet)
			var parsed := Codec.from_json(spec.get("frame_size"), {"type": TYPE_VECTOR2I})
			if loaded.error != "" or not loaded.value is Texture2D:
				return fail("Animation '%s': sheet '%s' is not a texture." % [name, spec.sheet])
			if parsed.error != "" or parsed.value.x <= 0 or parsed.value.y <= 0:
				return fail("Animation '%s': frame_size must be [width, height]." % name)
			sheet = loaded.value
			size = parsed.value
		var list: Array = spec.get("frames", [])
		var columns := maxi(1, sheet.get_width() / size.x) if sheet else 0
		if sheet and list.is_empty():
			list = range(columns * maxi(1, sheet.get_height() / size.y))
		if list.is_empty():
			return fail("Animation '%s' has no frames." % name)
		for frame in list:
			if sheet:
				var index := int(frame)
				var region := Rect2(Vector2(index % columns, index / columns) * Vector2(size), size)
				if region.end.x > sheet.get_width() or region.end.y > sheet.get_height() or index < 0:
					return fail("Animation '%s': frame %d is outside the sheet." % [name, index])
				var atlas := AtlasTexture.new()
				atlas.atlas = sheet
				atlas.region = region
				frames.add_frame(name, atlas)
			else:
				var texture := Codec.make_resource(frame)
				if texture.error != "" or not texture.value is Texture2D:
					return fail("Animation '%s': '%s' is not a texture. %s" % [name, frame, texture.error])
				frames.add_frame(name, texture.value)
	if frames.has_animation("default") and frames.get_frame_count("default") == 0 and frames.get_animation_names().size() > 1:
		frames.remove_animation("default")
	var error := ctx.save_resource(frames, target.path)
	if error != "":
		return fail(error)
	await ctx.sync_files([target.path])
	return ok("Created %s with animations: %s." % [target.path, ", ".join(frames.get_animation_names())])


func create_tileset(args: Dictionary) -> Dictionary:
	var target := _target(args.path, ["tres", "res"])
	if target.error != "":
		return fail(target.error)
	var parsed := Codec.from_json(args.tile_size, {"type": TYPE_VECTOR2I})
	if parsed.error != "" or parsed.value.x <= 0 or parsed.value.y <= 0:
		return fail("tile_size must be [width, height].")
	var size: Vector2i = parsed.value
	var tileset := TileSet.new()
	tileset.tile_size = size
	tileset.add_physics_layer()
	var summary := PackedStringArray()
	for spec: Dictionary in args.sources:
		var texture := Codec.make_resource(spec.get("texture", ""))
		if texture.error != "" or not texture.value is Texture2D:
			return fail("Texture '%s' does not exist or is not a texture." % spec.get("texture", ""))
		var source := TileSetAtlasSource.new()
		source.texture = texture.value
		source.texture_region_size = size
		var id := tileset.add_source(source)
		var grid := source.get_atlas_grid_size()
		if grid.x == 0 or grid.y == 0:
			return fail("The texture %s is smaller than one tile." % spec.texture)
		var one_way: Array = spec.get("one_way", []) if spec.get("one_way") is Array else []
		var solid: Variant = spec.get("solid", [])
		var all_solid := str(solid).to_lower() in ["true", "all"]
		if not all_solid and not solid is Array and str(solid).to_lower() != "false":
			return fail("`solid` must be \"all\" or a list of [column, row] tiles.")
		var solid_count := 0
		var half := Vector2(size) / 2.0
		var square := PackedVector2Array([-half, Vector2(half.x, -half.y), half, Vector2(-half.x, half.y)])
		for y in grid.y:
			for x in grid.x:
				var at := Vector2i(x, y)
				source.create_tile(at)
				var is_one_way := one_way.any(func(c): return c is Array and Vector2i(int(c[0]), int(c[1])) == at)
				var is_solid: bool = all_solid or solid is Array and solid.any(func(c): return c is Array and Vector2i(int(c[0]), int(c[1])) == at)
				if is_solid or is_one_way:
					solid_count += 1
					var data := source.get_tile_data(at, 0)
					data.add_collision_polygon(0)
					data.set_collision_polygon_points(0, 0, square)
					data.set_collision_polygon_one_way(0, 0, is_one_way)
		summary.append("source %d: %s, %dx%d tiles, %d with collision" % [id, spec.texture, grid.x, grid.y, solid_count])
	var error := ctx.save_resource(tileset, target.path)
	if error != "":
		return fail(error)
	await ctx.sync_files([target.path])
	return ok("Created %s. %s" % [target.path, "; ".join(summary)])


func set_import_settings(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path, true)
	if target.error != "":
		return fail(target.error)
	if not FileAccess.file_exists(target.path + ".import"):
		return fail("%s is not an imported asset." % target.path)
	if args.get("settings", {}).is_empty():
		var current := ConfigFile.new()
		current.load(target.path + ".import")
		var out := {}
		for key in current.get_section_keys("params"):
			out[key] = Codec.to_json(current.get_value("params", key))
		return ok(pretty(out))
	var error := await _apply_import(target.path, args.settings)
	return fail(error) if error != "" else ok("Reimported %s." % target.path)


func _apply_import(path: String, settings: Dictionary) -> String:
	ctx.record(path)
	var config := ConfigFile.new()
	if config.load(path + ".import") != OK:
		return "%s has no import file." % path
	for key: String in settings:
		if not config.has_section_key("params", key):
			return "Unknown import setting '%s'. Available: %s" % [key, ", ".join(config.get_section_keys("params"))]
		var current: Variant = config.get_value("params", key)
		var converted := Codec.from_json(settings[key], {"type": typeof(current)}, current)
		if converted.error != "":
			return "%s: %s" % [key, converted.error]
		config.set_value("params", key, converted.value)
	if config.save(path + ".import") != OK:
		return "Could not write the import settings."
	await ctx.wait_until_idle()
	EditorInterface.get_resource_filesystem().reimport_files([path])
	await ctx.wait_until_idle()
	return ""


func download_file(args: Dictionary) -> Dictionary:
	var target := ctx.resolve_path(args.path, true)
	if target.error != "":
		return fail(target.error)
	if not (args.url.begins_with("http://") or args.url.begins_with("https://")):
		return fail("Only http and https URLs are supported.")
	var request := HTTPRequest.new()
	request.timeout = 120.0
	request.body_size_limit = 256 * 1024 * 1024
	EditorInterface.get_base_control().add_child(request)
	if request.request(args.url) != OK:
		request.queue_free()
		return fail("Could not start the download.")
	var response: Array = await request.request_completed
	request.queue_free()
	if response[0] != HTTPRequest.RESULT_SUCCESS or response[1] < 200 or response[1] >= 300:
		return fail("Download failed (result %d, HTTP %d)." % [response[0], response[1]])
	var error := ctx.write_bytes(target.path, response[3])
	if error != "":
		return fail(error)
	await ctx.sync_files([target.path])
	return ok("Downloaded %s (%d bytes)." % [target.path, response[3].size()])
