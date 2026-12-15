extends Node3D

@export var pan_speed: float = 15.0
@export var rotation_speed: float = 75.0  # degrees per second while holding Q/E
@export var zoom_min: float = 5.0
@export var zoom_max: float = 40.0
@export var zoom_step: float = 2.0     # orthographic size change per wheel click
@export var tilt_sensitivity: float = 0.3  # degrees per pixel of vertical mouse movement
@export var tilt_min: float = 20.0         # most angled allowed (degrees above horizon)
@export var pivot_height: float = 20.0     # camera altitude above the focus point;
                                            # must clear the tallest terrain in the scene or
                                            # the camera ends up inside/under the mesh
## Half-extent (x, z) the focus point (the ground at the screen centre) is kept
## within, so every part of the map can be brought to the middle of the screen.
## Unset (INF) leaves panning unrestricted, which is what world.tscn's
## open-ended procedural map wants.
@export var pan_limit: Vector2 = Vector2.INF
## Unused since the focus point follows the ground. Kept only because the baked
## valley view (PR #135) still sets it; delete once that no longer does.
@export var max_ground_height: float = 0.0

## Returns the terrain height at a Vector2(x, z). Leave unset for flat ground.
var ground_height := Callable()

@onready var _camera: Camera3D = $Camera3D

var _dragging := false
var _drag_last := Vector2.ZERO
var _current_tilt: float = 90.0  # 90 = top-down, tilt_min = most angled
var _current_yaw: float = 0.0

func _ready() -> void:
	add_to_group("rts_camera")
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.size = 20.0
	_current_tilt = 90.0
	_apply_tilt()
	_camera.make_current()

func center_on(world_pos: Vector3) -> void:
	position.x = world_pos.x
	position.z = world_pos.z
	_clamp_to_pan_limit()
	position.y = _height_at(position.x, position.z)

func _process(delta: float) -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus is LineEdit or focus is TextEdit:
		return
	var turn := float(Input.is_physical_key_pressed(KEY_Q)) - float(Input.is_physical_key_pressed(KEY_E))
	if turn != 0.0:
		rotate_view(turn * rotation_speed * delta)
	_pan_keyboard(delta)

func rotate_view(degrees: float) -> void:
	_current_yaw = wrapf(_current_yaw + degrees, -180.0, 180.0)
	_apply_tilt()

func _screen_ground_direction(direction: Vector3) -> Vector3:
	return direction.rotated(Vector3.UP, deg_to_rad(_current_yaw))

# The rig sits on the focus point; pivoting the camera around it so the view centre stays anchored.
func _apply_tilt() -> void:
	var rad := deg_to_rad(_current_tilt)
	_camera.position = _screen_ground_direction(Vector3(0, pivot_height, pivot_height * cos(rad) / sin(rad)))
	_camera.rotation_degrees = Vector3(-_current_tilt, _current_yaw, 0)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				_zoom_at(event.position, _camera.size - zoom_step)
			MOUSE_BUTTON_WHEEL_DOWN:
				_zoom_at(event.position, _camera.size + zoom_step)
			MOUSE_BUTTON_MIDDLE:
				_dragging = event.pressed
				_drag_last = event.position
	elif event is InputEventMouseMotion:
		if Input.is_key_pressed(KEY_ALT):
			# mouse up (relative.y < 0) → more top-down; mouse down → more angled
			_current_tilt = clampf(_current_tilt - event.relative.y * tilt_sensitivity, tilt_min, 90.0)
			_apply_tilt()
			_drag_last = event.position  # keep fresh so pan doesn't jump on Alt release
		elif _dragging:
			var world_per_px := _camera.size / get_viewport().get_visible_rect().size.y
			var delta: Vector2 = event.position - _drag_last
			_drag_last = event.position
			var tilt_stretch := 1.0 / sin(deg_to_rad(_current_tilt))
			_pan_by(-_screen_ground_direction(Vector3(delta.x, 0, delta.y * tilt_stretch)) * world_per_px)

func _pan_keyboard(delta: float) -> void:
	var dir := Vector3.ZERO
	if Input.is_action_pressed("ui_right") or Input.is_key_pressed(KEY_D): dir.x += 1.0
	if Input.is_action_pressed("ui_left")  or Input.is_key_pressed(KEY_A): dir.x -= 1.0
	if Input.is_action_pressed("ui_down")  or Input.is_key_pressed(KEY_S): dir.z += 1.0
	if Input.is_action_pressed("ui_up")    or Input.is_key_pressed(KEY_W): dir.z -= 1.0
	if dir == Vector3.ZERO:
		return
	var speed := pan_speed * (_camera.size / 20.0)
	_pan_by(_screen_ground_direction(dir.normalized()) * speed * delta)

## Moves the view across the focus point's horizontal plane, so the picture
## slides evenly over hills, then puts the focus back on the ground. Sliding it
## along the view direction leaves an orthographic picture unchanged.
func _pan_by(offset: Vector3) -> void:
	position += offset
	_settle(_ground_on_view_line(position))

## Zooms while the ground under `screen_position` stays under it.
func _zoom_at(screen_position: Vector2, size: float) -> void:
	size = clampf(size, zoom_min, zoom_max)
	if is_equal_approx(size, _camera.size):
		return
	var anchor := _ground_on_view_line(position + _view_offset(screen_position))
	_camera.size = size
	_settle(_ground_on_view_line(anchor - _view_offset(screen_position)))

func _settle(focus: Vector3) -> void:
	position = focus
	_clamp_to_pan_limit()
	position.y = _height_at(position.x, position.z)

## World offset from the screen centre to `screen_position`, across the view.
func _view_offset(screen_position: Vector2) -> Vector3:
	var viewport_size := get_viewport().get_visible_rect().size
	var from_center := (screen_position - viewport_size * 0.5) * (_camera.size / viewport_size.y)
	var view := _camera.global_basis
	return view.x * from_center.x - view.y * from_center.y

## The ground seen along the view direction through `point`, nearest the camera
## first. Falls back to the ground below `point` if the line never meets it.
func _ground_on_view_line(point: Vector3) -> Vector3:
	var forward := -_camera.global_basis.z
	var reach := pivot_height / -forward.y
	var above := -reach
	for step in range(1, 257):
		var below := lerpf(-reach, reach * 2.0, step / 256.0)
		if _clearance(point + forward * below) > 0.0:
			above = below
			continue
		for _iteration in 20:
			var middle := (above + below) * 0.5
			if _clearance(point + forward * middle) > 0.0:
				above = middle
			else:
				below = middle
		var hit := point + forward * below
		return Vector3(hit.x, _height_at(hit.x, hit.z), hit.z)
	return Vector3(point.x, _height_at(point.x, point.z), point.z)

func _clearance(point: Vector3) -> float:
	return point.y - _height_at(point.x, point.z)

func _height_at(x: float, z: float) -> float:
	return float(ground_height.call(Vector2(x, z))) if ground_height.is_valid() else 0.0

func _clamp_to_pan_limit() -> void:
	if is_finite(pan_limit.x):
		position.x = clampf(position.x, -pan_limit.x, pan_limit.x)
	if is_finite(pan_limit.y):
		position.z = clampf(position.z, -pan_limit.y, pan_limit.y)
