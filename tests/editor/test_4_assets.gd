@tool
extends "../support/editor_case.gd"


func test_images() -> void:
	var made := await run("create_image", {"path": "res://a/pix.png", "rows": ["##", "#."], "palette": {"#": "#00ff00"}, "pixel_size": 8})
	eq(made.images.size(), 1)
	var texture: Texture2D = load("res://a/pix.png")
	eq(texture.get_size(), Vector2(16, 16), "the image is imported and usable at once")
	await run("create_image", {"path": "res://a/vec.png", "scale": 2, "svg": "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"20\"><circle cx=\"5\" cy=\"5\" r=\"5\" fill=\"red\"/></svg>"})
	eq(load("res://a/vec.png").get_size(), Vector2(20, 40))
	await fails("create_image", {"path": "res://a/bad.png", "svg": "nonsense"}, "SVG")
	await fails("create_image", {"path": "res://a/bad.png"}, "either")
	await run("write_file", {"path": "res://a/icon.svg", "content": "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"8\" height=\"8\"><rect width=\"8\" height=\"8\"/></svg>"})
	ok(load("res://a/icon.svg") is Texture2D)
	contains((await run("get_resource", {"path": "res://a/pix.png"})).content, "\"size\":[16,16]")
	eq((await run("take_screenshot", {"path": "res://a/pix.png"})).images.size(), 1)


func test_sound_and_import_settings() -> void:
	await run("create_sound", {"path": "res://a/beep.wav", "tones": [{"wave": "square", "frequency": "A4", "duration": 0.25}]})
	var stream: AudioStream = load("res://a/beep.wav")
	ok(absf(stream.get_length() - 0.25) < 0.02, "length %f" % stream.get_length())
	await run("create_sound", {"path": "res://a/loop.wav", "loop": true, "tones": [{"duration": 0.2}]})
	eq(load("res://a/loop.wav").loop_mode, AudioStreamWAV.LOOP_FORWARD)
	contains((await run("set_import_settings", {"path": "res://a/beep.wav"})).content, "edit/loop_mode")
	await fails("set_import_settings", {"path": "res://a/beep.wav", "settings": {"nope": 1}}, "Unknown import setting")


func test_resources() -> void:
	await run("create_resource", {"path": "res://a/mat.tres", "type": "StandardMaterial3D", "properties": {"albedo_color": "blue", "metallic": 0.5}})
	eq(load("res://a/mat.tres").albedo_color, Color.BLUE)
	await run("set_resource_properties", {"path": "res://a/mat.tres", "properties": {"roughness": 0.25}})
	contains(text("res://a/mat.tres"), "roughness = 0.25")
	contains((await run("get_resource", {"path": "res://a/mat.tres"})).content, "#0000ff")
	await fails("create_resource", {"path": "res://a/mat.tres", "type": "StandardMaterial3D"}, "already exists")
	await fails("create_resource", {"path": "res://a/n.tres", "type": "Node2D"}, "not a resource")
	await run("write_file", {"path": "res://a/item.gd", "content": "class_name ItemData\nextends Resource\n\n@export var title := \"\"\n@export var tags: Array[String]\n"})
	await run("create_resource", {"path": "res://a/sword.tres", "type": "ItemData", "properties": {"title": "Sword", "tags": ["sharp"]}})
	eq(load("res://a/sword.tres").title, "Sword")


func test_tiles() -> void:
	await run("create_image", {"path": "res://a/tiles.png", "rows": ["ab"], "palette": {"a": "red", "b": "blue"}, "pixel_size": 16})
	contains((await run("create_tileset", {"path": "res://a/tiles.tres", "tile_size": [16, 16], "sources": [{"texture": "res://a/tiles.png", "solid": [[0, 0]]}]})).content, "2x1 tiles")
	var tileset: TileSet = load("res://a/tiles.tres")
	eq(tileset.get_source(0).get_tile_data(Vector2i(0, 0), 0).get_collision_polygons_count(0), 1)
	eq(tileset.get_source(0).get_tile_data(Vector2i(1, 0), 0).get_collision_polygons_count(0), 0)
	for solid in [true, "all"]:
		var path := "res://a/solid_%s.tres" % solid
		contains((await run("create_tileset", {"path": path, "tile_size": [16, 16], "sources": [{"texture": "res://a/tiles.png", "solid": solid}]})).content, "2 with collision")
	await fails("create_tileset", {"path": "res://a/no.tres", "tile_size": [16, 16], "sources": [{"texture": "res://a/tiles.png", "solid": "some"}]}, "list of [column, row]")
	await run("create_scene", {"path": "res://a/map.tscn", "children": [{"type": "TileMapLayer", "name": "Map", "properties": {"tile_set": "res://a/tiles.tres"}}]})
	await run("set_tilemap_cells", {"node": "Map", "origin": [-1, 2], "rows": ["#.#", " o "], "legend": {"#": {"source": 0, "atlas": [0, 0]}, "o": {"atlas": [1, 0]}}})
	var map: TileMapLayer = EditorInterface.get_edited_scene_root().get_node("Map")
	eq(map.get_used_cells().size(), 3)
	eq(map.get_cell_atlas_coords(Vector2i(0, 3)), Vector2i(1, 0))
	undo()
	eq(map.get_used_cells().size(), 0)
	redo()
	await fails("set_tilemap_cells", {"node": "Map", "rows": ["#"], "legend": {"#": {"atlas": [9, 9]}}}, "no tile")
	await run("save_scene")
	contains(text("res://a/map.tscn"), "tile_map_data")


func test_sprite_frames() -> void:
	await run("create_sprite_frames", {"path": "res://a/f.tres", "animations": [{"name": "walk", "fps": 6, "sheet": "res://a/tiles.png", "frame_size": [16, 16], "frames": [0, 1]}, {"name": "idle", "frames": ["res://a/pix.png"], "loop": false}]})
	var frames: SpriteFrames = load("res://a/f.tres")
	eq(frames.get_frame_count("walk"), 2)
	eq(frames.get_frame_texture("walk", 1).region, Rect2(16, 0, 16, 16))
	ok(not frames.has_animation("default"))
	await fails("create_sprite_frames", {"path": "res://a/g.tres", "animations": [{"name": "w", "sheet": "res://a/tiles.png", "frame_size": [16, 16], "frames": [5]}]}, "outside the sheet")


func test_download() -> void:
	var server = preload("../support/mock_server.gd").new()
	server.start()
	server.responses.append({"chunks": ["hello"]})
	await run("download_file", {"url": server.url("/x"), "path": "res://a/dl.txt"})
	eq(text("res://a/dl.txt"), "hello")
	server.responses.append({"status": 404, "chunks": ["no"]})
	await fails("download_file", {"url": server.url("/x"), "path": "res://a/dl2.txt"}, "HTTP 404")
	server.stop()
