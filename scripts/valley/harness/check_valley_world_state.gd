extends SceneTree

## The world state over the committed bake: villages and roads start on cleared
## ground, and adding or removing them changes the view without a re-bake.

const Bake = preload("res://scripts/valley/valley_bake_data.gd")
const State = preload("res://scripts/valley/world/valley_world_state.gd")
const View = preload("res://scripts/valley/world/valley_world_view.gd")

const BAKE_DIR := "res://data/valley_bakes/coast_6"

var failures := 0

func _init() -> void:
	call_deferred("_run")

func check(ok: bool, what: String) -> void:
	if not ok:
		print("FAIL: %s" % what)
		failures += 1

func _run() -> void:
	var bake := Bake.load_dir(BAKE_DIR)
	var state := State.from_bake(bake) as State
	var view := View.new()
	root.add_child(view)
	view.setup(bake, state, 400.0)
	check(state.buildings.size() == bake["buildings"].size(), "every baked building is in the state")
	check(state.roads.size() == bake["map"].roads.size(), "every baked road is in the state")

	var trees: PackedFloat32Array = bake["trees"]
	var expected := 0
	for i in range(0, trees.size(), 5):
		expected += int(not state.is_cleared(Vector2(trees[i], trees[i + 1])))
	var start := view.tree_count()
	check(start == expected and start < trees.size() / 5, "cleared trees are not planted (%d planted, %d expected)" % [start, expected])
	for site in bake["sites"]:
		check(state.is_cleared(site["pos"]), "%s stands on cleared ground" % site["name"])

	# A wooded spot well away from anything made.
	var spot := Vector2.INF
	for i in range(0, trees.size(), 5):
		var p := Vector2(trees[i], trees[i + 1])
		if not state.is_cleared(p) and not state.is_cleared(p + Vector2(60, 0)) and not state.is_cleared(p - Vector2(60, 0)):
			spot = p
			break

	var house := state.add_building({"site": 1, "model": bake["buildings"][1]["model"], "pos": spot, "yaw": 0.0, "width": 6.0})
	view.flush()
	check(view.get_node_or_null("Building_%d" % house) != null, "an added building appears")
	check(view.tree_count() < start, "trees are cleared round an added building")
	state.remove_building(house)
	view.flush()
	check(view.get_node_or_null("Building_%d" % house) == null, "a removed building disappears")
	check(view.tree_count() == start, "trees return when a building goes")

	var path := PackedVector3Array()
	for x in [-60.0, 0.0, 60.0]:
		path.append(Vector3(spot.x + x, 0.0, spot.y))
	state.add_road("track", path, 2.0)
	view.flush()
	check(view.get_node_or_null("Road_track") != null, "an added road appears")
	var with_road := view.tree_count()
	check(with_road < start, "trees are cleared along an added road")
	state.add_road("track", path, 8.0)
	view.flush()
	check(view.get_node_or_null("Road_track") != null and view.tree_count() < with_road, "a widened road replaces the old one")

	var saved: Variant = JSON.parse_string(JSON.stringify(state.to_dict()))
	var loaded := State.from_dict(saved) as State
	check(loaded.buildings.size() == state.buildings.size() and loaded.roads.size() == state.roads.size(), "a saved state loads with the same contents")
	check(loaded.is_cleared(spot) and state.is_cleared(spot), "cleared ground survives saving")

	state.remove_road("track")
	view.flush()
	check(view.get_node_or_null("Road_track") == null and view.tree_count() == start, "removing a road restores the trees")

	print("check_valley_world_state: %s (%d trees standing of %d)" % ["OK" if failures == 0 else "%d FAILURES" % failures, start, trees.size() / 5])
	quit(1 if failures > 0 else 0)
