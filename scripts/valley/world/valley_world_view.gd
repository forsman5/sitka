extends Node3D

## Draws a ValleyWorldState over baked terrain: road ribbons, building models and
## the baked trees that are not standing on cleared ground. Follows the state's
## signals, rebuilding only what changed.

const Bake = preload("res://scripts/valley/valley_bake_data.gd")
const Ribbon = preload("res://scripts/valley/terrain_ribbon_builder.gd")
const State = preload("res://scripts/valley/world/valley_world_state.gd")

const TREE_MODELS := ["res://assets/models/nature/tree_single_A.gltf", "res://assets/models/nature/tree_single_B.gltf"]
const TREE_SATURATION := 0.72

static var _tree_texture_cache: Dictionary = {}

var state: State

var _bake: Dictionary
var _chunk_world := 0.0
var _road_material: StandardMaterial3D
var _road_nodes: Dictionary = {}
var _building_nodes: Dictionary = {}
var _models: Dictionary = {}
var _tree_parts: Array = []
## Vector3i(chunk x, chunk z, kind) -> indices into the bake's tree array.
var _tree_buckets: Dictionary = {}
var _tree_nodes: Dictionary = {}
var _dirty_trees: Dictionary = {}

func setup(bake: Dictionary, world_state: State, chunk_world: float) -> void:
	_bake = bake
	state = world_state
	_chunk_world = chunk_world
	_road_material = StandardMaterial3D.new()
	_road_material.albedo_color = Color(0.58, 0.49, 0.34)
	_road_material.roughness = 1.0
	_road_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	for id in state.roads:
		_add_road(id)
	for path in TREE_MODELS:
		_tree_parts.append(_mesh_parts(path))
	_bucket_trees()
	for key in _tree_buckets:
		_plant(key)
	for id in state.buildings:
		_add_building(id)
	state.road_added.connect(_add_road)
	state.road_removed.connect(_remove_node.bind(_road_nodes))
	state.building_added.connect(_add_building)
	state.building_removed.connect(_remove_node.bind(_building_nodes))
	state.ground_changed.connect(_on_ground_changed)

## Trees standing right now (each model counted once).
func tree_count() -> int:
	var total := 0
	for key in _tree_nodes:
		total += (_tree_nodes[key][0] as MultiMeshInstance3D).multimesh.instance_count
	return total

## Replants changed chunks now; otherwise it happens at the end of the frame.
func flush() -> void:
	var dirty := _dirty_trees.keys()
	_dirty_trees.clear()
	for key in dirty:
		_plant(key)

func _on_ground_changed(area: Rect2) -> void:
	var half: Vector2 = (_bake["size"] as Vector2) * 0.5
	var first := Vector2i(((area.position + half) / _chunk_world).floor())
	var last := Vector2i(((area.end + half) / _chunk_world).floor())
	var was_clean := _dirty_trees.is_empty()
	for z in range(first.y, last.y + 1):
		for x in range(first.x, last.x + 1):
			for kind in TREE_MODELS.size():
				if _tree_buckets.has(Vector3i(x, z, kind)):
					_dirty_trees[Vector3i(x, z, kind)] = true
	if was_clean and not _dirty_trees.is_empty():
		flush.call_deferred()

func _add_road(id: String) -> void:
	var road: Dictionary = state.roads[id]
	var height_at := func(p: Vector2) -> float: return Bake.height_at(_bake, p)
	var node := Ribbon.build("Road_%s" % id, road["path"], height_at, road["width"], 0.18, _road_material, 3.0, 0.25, int(hash(id)) % 1000)
	_road_nodes[id] = node
	add_child(node)

func _remove_node(id: Variant, nodes: Dictionary) -> void:
	if nodes.has(id):
		var node: Node = nodes[id]
		nodes.erase(id)
		# Out of the tree at once, so a replacement can take its name.
		remove_child(node)
		node.queue_free()

func _bucket_trees() -> void:
	var trees: PackedFloat32Array = _bake["trees"]
	var half: Vector2 = (_bake["size"] as Vector2) * 0.5
	for i in range(0, trees.size(), 5):
		var key := Vector3i(floori((trees[i] + half.x) / _chunk_world), floori((trees[i + 1] + half.y) / _chunk_world), int(trees[i + 4]))
		var members: PackedInt32Array = _tree_buckets.get(key, PackedInt32Array())
		members.append(i)
		_tree_buckets[key] = members

## One MultiMesh per mesh part for one chunk and tree kind.
func _plant(key: Vector3i) -> void:
	var trees: PackedFloat32Array = _bake["trees"]
	var standing := PackedInt32Array()
	for i in _tree_buckets[key] as PackedInt32Array:
		if not state.is_cleared(Vector2(trees[i], trees[i + 1])):
			standing.append(i)
	var parts: Array = _tree_parts[key.z]
	if not _tree_nodes.has(key):
		var nodes := []
		for n in parts.size():
			var instance := MultiMeshInstance3D.new()
			instance.name = "Trees_%d_%d_%d_%d" % [key.x, key.y, key.z, n]
			add_child(instance)
			nodes.append(instance)
		_tree_nodes[key] = nodes
	for p in parts.size():
		var multi := MultiMesh.new()
		multi.transform_format = MultiMesh.TRANSFORM_3D
		multi.mesh = parts[p]["mesh"]
		multi.instance_count = standing.size()
		for n in standing.size():
			var i := standing[n]
			var ground := Bake.height_at(_bake, Vector2(trees[i], trees[i + 1]))
			var basis := Basis(Vector3.UP, trees[i + 2]).scaled(Vector3.ONE * trees[i + 3])
			multi.set_instance_transform(n, Transform3D(basis, Vector3(trees[i], ground, trees[i + 1])) * (parts[p]["transform"] as Transform3D))
		(_tree_nodes[key][p] as MultiMeshInstance3D).multimesh = multi

func _add_building(id: int) -> void:
	var building: Dictionary = state.buildings[id]
	var path: String = building["model"]
	if not _models.has(path):
		var packed := load(path) as PackedScene
		if packed == null:
			push_error("Could not load baked building model: %s" % path)
			return
		_models[path] = packed
	var model := (_models[path] as PackedScene).instantiate() as Node3D
	model.name = "Building_%d" % id
	add_child(model)
	_building_nodes[id] = model
	model.rotation.y = deg_to_rad(float(building["yaw"]))
	var bounds := _bounds(model)
	var scale_factor: float = float(building["width"]) / maxf(maxf(bounds.size.x, bounds.size.z), 0.001)
	model.scale = Vector3.ONE * scale_factor
	bounds = _bounds(model)
	var pos: Vector2 = building["pos"]
	var high := -INF
	for x in [-bounds.size.x * 0.5, bounds.size.x * 0.5]:
		for z in [-bounds.size.z * 0.5, bounds.size.z * 0.5]:
			high = maxf(high, Bake.height_at(_bake, pos + Vector2(x, z)))
	model.position = Vector3(pos.x - bounds.get_center().x, high - bounds.position.y, pos.y - bounds.get_center().z)

## Each mesh in a model with its transform relative to the model root.
static func _mesh_parts(path: String) -> Array:
	var parts: Array = []
	var packed := load(path) as PackedScene
	if packed == null:
		push_error("Could not load baked vegetation model: %s" % path)
		return parts
	var model := packed.instantiate() as Node3D
	if model == null:
		push_error("Could not instantiate baked vegetation model: %s" % path)
		return parts
	for node in model.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		var muted_mesh := mi.mesh.duplicate(true) as Mesh
		for surface in muted_mesh.get_surface_count():
			var material := muted_mesh.surface_get_material(surface) as BaseMaterial3D
			if material == null or material.albedo_texture == null:
				continue
			material.albedo_texture = _desaturated_tree_texture(material.albedo_texture)
		var xf := Transform3D()
		var n: Node = mi
		while n != model and n != null:
			xf = (n as Node3D).transform * xf
			n = n.get_parent()
		parts.append({"mesh": muted_mesh, "transform": xf})
	model.free()
	return parts

## Tree atlas colors are deliberately vivid. Desaturate a cached copy for this
## baked view only, keeping the original tree materials used elsewhere intact.
static func _desaturated_tree_texture(texture: Texture2D) -> Texture2D:
	var cache_key := texture.resource_path if not texture.resource_path.is_empty() else str(texture.get_instance_id())
	if _tree_texture_cache.has(cache_key):
		return _tree_texture_cache[cache_key]
	var image := texture.get_image()
	if image == null or image.is_empty():
		return texture
	if image.is_compressed() and image.decompress() != OK:
		return texture
	image.adjust_bcs(1.0, 1.0, TREE_SATURATION)
	var muted_texture := ImageTexture.create_from_image(image)
	_tree_texture_cache[cache_key] = muted_texture
	return muted_texture

static func _bounds(model: Node3D) -> AABB:
	var merged := AABB()
	var first := true
	for node in model.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		var xf := Transform3D()
		var n: Node = mi
		while n != model and n != null:
			xf = (n as Node3D).transform * xf
			n = n.get_parent()
		var box := xf * mi.get_aabb()
		merged = box if first else merged.merge(box)
		first = false
	return model.transform * merged
