extends RefCounted

## Everything people have made on a baked valley: buildings, road segments and
## cleared ground. The bake stays frozen; a new game copies its starting villages
## and roads in here, and only this changes afterwards. No rendering in here, so
## the economy can drive it headless. ValleyWorldView draws it.
##
## Positions are world units (metres). Change things only through the add/remove
## functions so that views hear about it.

const Bake = preload("res://scripts/valley/valley_bake_data.gd")
const Ribbon = preload("res://scripts/valley/terrain_ribbon_builder.gd")

signal building_added(id: int)
signal building_removed(id: int)
signal road_added(id: String)
signal road_removed(id: String)
## Cleared ground changed somewhere inside `area` (xz), so trees there may differ.
signal ground_changed(area: Rect2)

## Trees keep this far from a road's edge and from a building's footprint.
const ROAD_VERGE := 4.0
const BUILDING_YARD := 2.0
## A settlement keeps this fraction of its flat pad clear.
const PAD_CLEARING := 0.95
const INDEX_CELL := 16.0

## id -> {site, model, pos: Vector2, yaw (degrees), width}
var buildings: Dictionary = {}
## id -> {path: PackedVector3Array (control points), width}
var roads: Dictionary = {}
## id -> {pos: Vector2, radius}
var clearings: Dictionary = {}

var _next_id := 1
## Grid cell -> {owner key -> [[a, b, radius], ...]}: capsules of cleared ground.
var _index: Dictionary = {}
## Owner key -> {cells, area}, to take an owner's ground back.
var _owned: Dictionary = {}

## The starting state of a baked valley.
static func from_bake(bake: Dictionary) -> RefCounted:
	var state := (load("res://scripts/valley/world/valley_world_state.gd") as GDScript).new() as RefCounted
	for site in bake["sites"]:
		state.add_clearing(site["pos"], float(site["pad"]) * PAD_CLEARING)
	var map: ValleyMapDefinition = bake["map"]
	for id in map.roads:
		state.add_road(id, map.road_path(id), float(map.roads[id]["width"]))
	for building in bake["buildings"]:
		state.add_building(building)
	return state

func add_building(building: Dictionary) -> int:
	var id := _take_id()
	buildings[id] = building.duplicate()
	var pos: Vector2 = building["pos"]
	_claim("building:%d" % id, [[pos, pos, float(building["width"]) * 0.5 + BUILDING_YARD]])
	building_added.emit(id)
	return id

func remove_building(id: int) -> void:
	if not buildings.erase(id):
		return
	building_removed.emit(id)
	_release("building:%d" % id)

## Adds or replaces the road segment `id`.
func add_road(id: String, path: PackedVector3Array, width: float) -> void:
	remove_road(id)
	roads[id] = {"path": path, "width": width}
	var samples := Ribbon._sample_catmull_rom(path, INDEX_CELL * 0.5)
	var capsules := []
	for i in range(1, samples.size()):
		capsules.append([Vector2(samples[i - 1].x, samples[i - 1].z), Vector2(samples[i].x, samples[i].z), width * 0.5 + ROAD_VERGE])
	_claim("road:%s" % id, capsules)
	road_added.emit(id)

func remove_road(id: String) -> void:
	if not roads.erase(id):
		return
	road_removed.emit(id)
	_release("road:%s" % id)

func add_clearing(pos: Vector2, radius: float) -> int:
	var id := _take_id()
	clearings[id] = {"pos": pos, "radius": radius}
	_claim("clearing:%d" % id, [[pos, pos, radius]])
	return id

func remove_clearing(id: int) -> void:
	if clearings.erase(id):
		_release("clearing:%d" % id)

## Whether a tree at `point` would stand on made ground.
func is_cleared(point: Vector2) -> bool:
	var owners: Variant = _index.get(Vector2i((point / INDEX_CELL).floor()))
	if owners == null:
		return false
	for capsules in (owners as Dictionary).values():
		for capsule in capsules:
			var near := Geometry2D.get_closest_point_to_segment(point, capsule[0], capsule[1])
			if point.distance_squared_to(near) < capsule[2] * capsule[2]:
				return true
	return false

## Plain data for a save file.
func to_dict() -> Dictionary:
	var saved_buildings := []
	for b in buildings.values():
		saved_buildings.append({"site": b["site"], "model": b["model"], "pos": [b["pos"].x, b["pos"].y], "yaw": b["yaw"], "width": b["width"]})
	var saved_roads := []
	for id in roads:
		var points := []
		for p in roads[id]["path"] as PackedVector3Array:
			points.append([p.x, p.y, p.z])
		saved_roads.append({"id": id, "width": roads[id]["width"], "points": points})
	var saved_clearings := []
	for c in clearings.values():
		saved_clearings.append({"pos": [c["pos"].x, c["pos"].y], "radius": c["radius"]})
	return {"buildings": saved_buildings, "roads": saved_roads, "clearings": saved_clearings}

static func from_dict(data: Dictionary) -> RefCounted:
	var state := (load("res://scripts/valley/world/valley_world_state.gd") as GDScript).new() as RefCounted
	for c in data["clearings"]:
		state.add_clearing(Vector2(c["pos"][0], c["pos"][1]), c["radius"])
	for road in data["roads"]:
		var path := PackedVector3Array()
		for p in road["points"]:
			path.append(Vector3(p[0], p[1], p[2]))
		state.add_road(road["id"], path, road["width"])
	for b in data["buildings"]:
		state.add_building({"site": int(b["site"]), "model": b["model"], "pos": Vector2(b["pos"][0], b["pos"][1]), "yaw": b["yaw"], "width": b["width"]})
	return state

func _take_id() -> int:
	_next_id += 1
	return _next_id - 1

func _claim(key: String, capsules: Array) -> void:
	var cells := {}
	var area := Rect2()
	for capsule in capsules:
		var box := Rect2(capsule[0], Vector2.ZERO).expand(capsule[1]).grow(capsule[2])
		area = box if area.size == Vector2.ZERO else area.merge(box)
		var first := Vector2i((box.position / INDEX_CELL).floor())
		var last := Vector2i((box.end / INDEX_CELL).floor())
		for z in range(first.y, last.y + 1):
			for x in range(first.x, last.x + 1):
				var cell := Vector2i(x, z)
				if not _index.has(cell):
					_index[cell] = {}
				if not _index[cell].has(key):
					_index[cell][key] = []
				_index[cell][key].append(capsule)
				cells[cell] = true
	_owned[key] = {"cells": cells, "area": area}
	ground_changed.emit(area)

func _release(key: String) -> void:
	if not _owned.has(key):
		return
	for cell in _owned[key]["cells"]:
		_index[cell].erase(key)
		if _index[cell].is_empty():
			_index.erase(cell)
	var area: Rect2 = _owned[key]["area"]
	_owned.erase(key)
	ground_changed.emit(area)
