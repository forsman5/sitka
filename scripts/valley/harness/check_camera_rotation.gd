extends SceneTree

const Rig = preload("res://scripts/camera/rts_camera.gd")
var failures: Array[String] = []

func _init() -> void:
	call_deferred("_run")

func check(ok: bool, message: String) -> void:
	if not ok:
		failures.append(message)

func _run() -> void:
	var rig := Node3D.new()
	rig.set_script(Rig)
	var camera := Camera3D.new()
	camera.name = "Camera3D"
	rig.add_child(camera)
	root.add_child(rig)
	rig.set_process(false)
	rig.position = Vector3(12, 0, -9)
	var anchor := rig.position
	for tilt in [90.0, 50.0, 20.0]:
		rig._current_tilt = tilt
		for yaw in [0.0, 45.0, 90.0, 180.0, 270.0, 360.0]:
			rig.rotate_view(yaw - rig._current_yaw)
			check(rig.position.is_equal_approx(anchor), "Rotation moved the orbit anchor")
			var forward := -camera.global_basis.z
			var hit := camera.global_position + forward * (-camera.global_position.y / forward.y)
			check(hit.distance_to(anchor) < 0.001, "Camera no longer points at orbit anchor")
	rig._current_tilt = 50.0
	rig.rotate_view(-rig._current_yaw)
	check(rig._screen_ground_direction(Vector3.RIGHT).is_equal_approx(Vector3.RIGHT), "Pan is not camera-relative")
	rig.rotate_view(90.0)
	check(rig._screen_ground_direction(Vector3.RIGHT).is_equal_approx(Vector3.FORWARD), "Pan is not camera-relative")
	rig.pan_limit = Vector2(100, 100)
	rig.center_on(Vector3(1000, 0, -1000))
	check(rig.position.is_equal_approx(Vector3(100, 0, -100)), "Focus cannot reach the map corner")
	_check_terrain(rig, camera)
	rig.free()
	for failure in failures:
		push_error(failure)
	if failures.is_empty():
		print("PASS: camera orbit anchor, relative pan, map-edge focus, terrain pivot, and cursor zoom")
	quit(0 if failures.is_empty() else 1)

## Rolling hills, so the focus and the cursor sit at different heights.
func _hills(point: Vector2) -> float:
	return 40.0 + 30.0 * sin(point.x / 60.0) * cos(point.y / 80.0)

func _on_ground(point: Vector3) -> bool:
	return absf(point.y - _hills(Vector2(point.x, point.z))) < 0.01

func _check_terrain(rig: Node3D, camera: Camera3D) -> void:
	rig.ground_height = _hills
	rig.pan_limit = Vector2(1000, 1000)
	rig.pivot_height = 300.0
	rig.zoom_min = 20.0
	rig.zoom_max = 200.0
	camera.size = 100.0
	var view_center := root.get_visible_rect().size * 0.5
	var cursor := view_center * Vector2(1.6, 0.5)
	for tilt in [90.0, 60.0, 38.0]:
		rig._current_tilt = tilt
		rig.rotate_view(30.0)
		rig.center_on(Vector3(90, 0, -40))
		check(_on_ground(rig.position), "Focus is not on the ground at tilt %d" % tilt)
		check(camera.unproject_position(rig.position).distance_to(view_center) < 0.1, "Focus is not at the screen centre")
		rig._pan_by(Vector3(25, 0, -35))
		check(_on_ground(rig.position), "Panning left the focus off the ground")
		check(camera.unproject_position(rig.position).distance_to(view_center) < 0.1, "Panning lost the screen centre")
		for size in [60.0, 150.0]:
			var anchor: Vector3 = rig._ground_on_view_line(rig.position + rig._view_offset(cursor))
			rig._zoom_at(cursor, size)
			check(is_equal_approx(camera.size, size), "Zoom did not apply")
			check(_on_ground(rig.position), "Zoom left the focus off the ground")
			check(camera.unproject_position(anchor).distance_to(cursor) < 0.5, "Zoom moved the ground under the cursor at tilt %d" % tilt)
