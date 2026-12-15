extends SceneTree
## A sheep placed inside the pen must be detected, scored, and walked to a slot.


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	OnFootPlayer.selected_character = "person"
	OnFootPlayer.start_sheep_count = 1
	var scene := load("res://scenes/on_foot/on_foot.tscn") as PackedScene
	var world := scene.instantiate()
	root.add_child(world)
	await physics_frame
	var pen := world.get_node("SheepPen") as SheepPen
	var sheep := root.get_tree().get_first_node_in_group("on_foot_sheep") as OnFootSheep
	if pen == null or sheep == null:
		_fail("Pen or sheep did not spawn")
		return
	sheep.global_position = pen.global_position + Vector3.UP * 0.5
	for i in 10:
		await physics_frame
	if pen.penned_count != 1 or not sheep.penned:
		_fail("Sheep inside the pen was not scored (penned_count=%d)" % pen.penned_count)
		return
	print("PASS sheep inside the pen is scored")
	world.queue_free()
	await process_frame
	quit()


func _fail(msg: String) -> void:
	push_error("FAIL " + msg)
	quit(1)
