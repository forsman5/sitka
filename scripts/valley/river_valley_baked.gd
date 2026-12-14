extends "res://scripts/valley/river_valley.gd"

## Game-view adapter for the approved frozen terrain bake. The parent keeps
## owning the household economies, selection panel, clock, and dashboard link;
## this script replaces only the terrain/map presentation.

const Bake = preload("res://scripts/valley/valley_bake_data.gd")
const BakeScene = preload("res://scripts/valley/baked_valley_renderer.gd")
const WorldState = preload("res://scripts/valley/world/valley_world_state.gd")

const BAKE_DIR := "res://data/valley_bakes/coast_6"
const ROLE_TO_SETTLEMENT_ID := {
	"town": ValleySeed.ALDFORD,
	"pasture": ValleySeed.HIGH_FELL,
	"woodland": ValleySeed.OAKMERE,
	"ore": ValleySeed.IRONBANK,
	"port": ValleySeed.STAITHE,
}
## Generated sites without an economy (spare villages) keep ids from here up.
## They are ground for later settlement: no town, buildings or selection.
const EXPANSION_ID_BASE := 100

## Buildings, roads and cleared ground as they are now. The economy changes the
## valley through this; the frozen bake is never written to.
var world_state: WorldState

var _bake: Dictionary = {}
var _baked_world: Node3D
var _bake_status: Label

func _ready() -> void:
	set_process(false)
	set_process_unhandled_input(false)
	_bake = Bake.load_dir(BAKE_DIR)
	if _bake.is_empty():
		_show_bake_error("Could not load the approved valley bake: %s" % Bake.last_load_error)
		return
	map_definition = _map_for_economy(_bake["map"])
	# Create the live HUD and economy before the detailed scene is built. The
	# terrain renderer can take several seconds on the Web export at this scale.
	super._ready()
	_bake_status = Label.new()
	_bake_status.position = Vector2(18.0, 82.0)
	_bake_status.add_theme_font_size_override("font_size", 18)
	_valley_canvas.add_child(_bake_status)
	var builder := BakeScene.new()
	var start := _settled_bake()
	world_state = WorldState.from_bake(start)
	_baked_world = await builder.build(start, get_tree(), Callable(self, "_update_bake_status"), 0.78, self, world_state)
	if _baked_world == null:
		push_error("Could not build the approved valley bake scene")
		_show_bake_error("Could not build the approved valley terrain.")
		return
	# The bake preview uses generator names. The live simulation owns the visible
	# settlement names, so replace those labels when the parent builds its UI.
	for label in _baked_world.find_children("*", "Label3D", true, false):
		label.free()
	if _bake_status != null:
		_bake_status.queue_free()
		_bake_status = null
	_build_landscape()
	set_process(true)
	set_process_unhandled_input(true)

## The bake without the placeholder houses of sites nobody has settled yet.
func _settled_bake() -> Dictionary:
	var settled := {}
	for site in _bake["sites"]:
		if ROLE_TO_SETTLEMENT_ID.has(site["role"]):
			settled[int(site["id"])] = true
	var result := _bake.duplicate()
	var buildings: Array[Dictionary] = []
	for building in _bake["buildings"]:
		if settled.has(int(building["site"])):
			buildings.append(building)
	result["buildings"] = buildings
	return result

func _update_bake_status(fraction: float, message: String) -> void:
	if _bake_status != null:
		_bake_status.text = "%s  %d%%" % [message, roundi(fraction * 100.0)]

func _show_bake_error(message: String) -> void:
	var canvas := _valley_canvas
	if canvas == null:
		canvas = CanvasLayer.new()
		add_child(canvas)
	var label := Label.new()
	label.text = message
	label.position = Vector2(24.0, 24.0)
	label.add_theme_font_size_override("font_size", 22)
	label.add_theme_color_override("font_color", Color("fff0d0"))
	label.add_theme_color_override("font_shadow_color", Color("18212a"))
	label.add_theme_constant_override("shadow_offset_x", 2)
	label.add_theme_constant_override("shadow_offset_y", 2)
	canvas.add_child(label)


func _map_for_economy(source: Resource):
	var source_map := source as MapDefinition
	var result = source_map.duplicate(true)
	var id_map := {}
	var settlements := {}
	for source_id in source_map.settlements:
		var record: Dictionary = source_map.settlements[source_id]
		var role: String = str(record.get("kind", ""))
		var target_id: int = ROLE_TO_SETTLEMENT_ID.get(role, EXPANSION_ID_BASE + int(source_id))
		if settlements.has(target_id):
			target_id = EXPANSION_ID_BASE + int(source_id)
		id_map[int(source_id)] = target_id
		settlements[target_id] = record.duplicate(true)
	result.settlements = settlements
	for collection in [result.rivers, result.roads, result.water_routes]:
		for record in collection.values():
			for point in record.get("points", []):
				_remap_anchor(point, id_map)
	for record in result.vegetation.values():
		_remap_anchor(record.get("center"), id_map)
	return result

func _remap_anchor(point: Variant, id_map: Dictionary) -> void:
	if not point is Dictionary:
		return
	for key in ["settlement", "waterfront"]:
		if point.has(key) and id_map.has(int(point[key])):
			point[key] = id_map[int(point[key])]

func _configure_camera() -> void:
	_camera = $RTSCamera/Camera3D
	var rig: Node3D = $RTSCamera
	var size: Vector2 = _bake["size"]
	rig.pan_limit = size * 0.5
	rig.max_ground_height = float(_bake["height_max"])
	rig.zoom_min = 80.0
	rig.zoom_max = size.x * 1.3
	rig.pan_speed = 12.0
	# High and far enough back that hills and the near edge are never clipped.
	rig.pivot_height = maxf(float(_bake["height_max"]) * 1.5, size.x * 0.75)
	_camera.far = rig.pivot_height * 6.0
	_camera.size = size.x * 0.6
	var sun: DirectionalLight3D = $Sun
	sun.directional_shadow_max_distance = rig.pivot_height * 2.0
	rig._current_tilt = 60.0
	rig._apply_tilt()
	# Open on the settled ground rather than the middle of the map.
	var middle := Vector2.ZERO
	for settlement_id in _economy.towns:
		var site: Vector3 = map_definition.settlements[settlement_id]["site"]
		middle += Vector2(site.x, site.z) / float(_economy.towns.size())
	rig.center_on(Vector3(middle.x, 0.0, middle.y))

func _process(delta: float) -> void:
	super._process(delta)
	# Over a 5 km map, wheel steps, labels and markers have to follow the zoom.
	$RTSCamera.zoom_step = maxf(_camera.size * 0.12, 10.0)
	for child in get_children():
		if child is Label3D:
			child.pixel_size = _camera.size * 0.0004
	for marker in _settlement_markers.values():
		var node := marker as MeshInstance3D
		node.visible = _camera.size >= 900.0 or node.get_meta("settlement_id") == _selected_settlement_id

func _selection_radius() -> float:
	return maxf(100.0, _camera.size * 0.03)

func _build_landscape() -> void:
	if _baked_world == null:
		return
	if _baked_world.get_parent() == null:
		add_child(_baked_world)
	for river_id in map_definition.rivers:
		var river: Dictionary = map_definition.rivers[river_id]
		var outline := TerrainRibbonBuilder.footprint(map_definition.river_path(river_id), float(river["width"]))
		_river_outlines[river_id] = outline
		_transport_clearance.append(TerrainRibbonBuilder.footprint(map_definition.river_path(river_id), float(river["width"]) + 4.0))
	for road_id in map_definition.roads:
		var road: Dictionary = map_definition.roads[road_id]
		_transport_clearance.append(TerrainRibbonBuilder.footprint(map_definition.road_path(road_id), float(road["width"]) + 4.5))
	for crossing_id in map_definition.crossings:
		var crossing: Dictionary = map_definition.crossings[crossing_id]
		var river_id: String = crossing["river"]
		var river: Dictionary = map_definition.rivers[river_id]
		var water := _baked_world.get_node_or_null("River_%s" % river_id) as MeshInstance3D
		if water != null:
			_build_channel_ford(crossing, _river_outlines[river_id], water, map_definition.road_path(crossing["road"]))

func _build_settlements() -> void:
	for settlement_id in map_definition.settlements:
		var spec: Dictionary = map_definition.settlements[settlement_id]
		var center: Vector3 = spec["site"]
		center.y = get_valley_ground_height(Vector2(center.x, center.z))
		settlement_cluster_positions[settlement_id] = Vector2(center.x, center.z)
		if not _economy.towns.has(settlement_id):
			_add_expansion_site(settlement_id, center, spec)
			continue
		var marker := _add_cylinder("SettlementMarker%d" % settlement_id, center + Vector3(0.0, 0.22, 0.0), 25.0, 0.22, spec["accent"])
		marker.set_meta("settlement_id", settlement_id)
		_settlement_markers[settlement_id] = marker
		_add_label(settlement_id, center + Vector3(0.0, 40.0, 0.0))

func _add_expansion_site(settlement_id: int, center: Vector3, spec: Dictionary) -> void:
	_add_cylinder("ExpansionSite%d" % settlement_id, center + Vector3(0.0, 0.2, 0.0), 14.0, 0.2, Color("b9b29a"))
	var label := Label3D.new()
	label.name = "ExpansionLabel%d" % settlement_id
	label.text = "Unsettled %s site" % spec["kind"]
	label.position = center + Vector3(0.0, 30.0, 0.0)
	label.font_size = 36
	label.outline_size = 8
	label.modulate = Color(0.86, 0.84, 0.76)
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.no_depth_test = true
	add_child(label)

func _add_label(settlement_id: int, position: Vector3) -> void:
	super._add_label(settlement_id, position)
	# Hills must not hide a town's name.
	(get_node("Label%d" % settlement_id) as Label3D).no_depth_test = true

func get_valley_ground_height(point: Vector2) -> float:
	return Bake.height_at(_bake, point) if not _bake.is_empty() else 0.0

func _ground_point(screen_position: Vector2) -> Vector3:
	var origin := _camera.project_ray_origin(screen_position)
	var direction := _camera.project_ray_normal(screen_position)
	if absf(direction.y) < 0.001:
		return Vector3.INF
	var previous_distance := 0.0
	var previous_delta := origin.y - get_valley_ground_height(Vector2(origin.x, origin.z))
	for sample in range(1, 801):
		var distance := float(sample) * 8.0
		var point := origin + direction * distance
		var delta := point.y - get_valley_ground_height(Vector2(point.x, point.z))
		if previous_delta >= 0.0 and delta <= 0.0:
			var low := previous_distance
			var high := distance
			for _iteration in 12:
				var middle := (low + high) * 0.5
				var probe := origin + direction * middle
				if probe.y > get_valley_ground_height(Vector2(probe.x, probe.z)):
					low = middle
				else:
					high = middle
			var hit := origin + direction * ((low + high) * 0.5)
			return Vector3(hit.x, get_valley_ground_height(Vector2(hit.x, hit.z)), hit.z)
		previous_distance = distance
		previous_delta = delta
	return Vector3.INF
