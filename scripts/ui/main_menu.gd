extends Control

const Dashboard = preload("res://scripts/sim/dashboard.gd")

## Small checked-in graph fixture for the "Large Valleys" button, per
## docs/multivalley-scale-probe.md's own exception for a small reproducible
## fixture. Regenerate with:
##   py tools/generate_multivalley.py --settlements 24 --valleys 4 --seed 42 --out data/sample_multivalley.json
const LARGE_VALLEYS_GRAPH := "res://data/sample_multivalley.json"

## Set to false to hide the Dev Tools dropdown (e.g. for a release build).
const SHOW_DEV_TOOLS := true
## Dropdown entries, in order: label and scene.
const DEV_TOOLS := [
	["Valley Generator", "res://scenes/valley/valley_generator.tscn"],
	["On Foot Combat", "res://scenes/on_foot/on_foot_combat_select.tscn"],
	["Single Valley (Original View)", "res://scenes/valley/river_valley.tscn"],
]

@onready var _load_btn: Button = $Panel/VBox/LoadButton

func _ready() -> void:
	get_tree().paused = false
	_load_btn.disabled = not SaveLoad.has_save()
	if SHOW_DEV_TOOLS:
		_add_dev_tools_menu()

func _add_dev_tools_menu() -> void:
	var button := MenuButton.new()
	button.name = "DevToolsButton"
	button.text = "Dev Tools"
	button.flat = false
	add_child(button)
	button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 16)
	button.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	var popup := button.get_popup()
	for tool in DEV_TOOLS:
		popup.add_item(tool[0])
	popup.index_pressed.connect(func(index: int) -> void:
		get_tree().change_scene_to_file(DEV_TOOLS[index][1]))

func _on_start_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/world/world.tscn")

func _on_load_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/ui/load_game.tscn")

func _on_single_valley_sim_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/sim/dashboard.tscn")

func _on_household_economy_sim_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/sim/he_config.tscn")

func _on_large_valleys_sim_pressed() -> void:
	Dashboard.pending_graph_path = LARGE_VALLEYS_GRAPH
	get_tree().change_scene_to_file("res://scenes/sim/dashboard.tscn")

func _on_river_valley_baked_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/valley/river_valley_baked.tscn")

func _on_on_foot_pressed() -> void:
	get_tree().change_scene_to_file("res://scenes/on_foot/on_foot_select.tscn")
