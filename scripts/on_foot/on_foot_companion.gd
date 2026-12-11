class_name OnFootCompanion extends CharacterBody3D
## The character you are not playing as. A STAND companion (the human) just
## idles in place; the dog companion is a working dog the player commands with
## the shepherd's calls (docs/sheepdog-commands.md):
##   Z  come bye     - circle the flock clockwise (leave off the handler's left)
##   C  away to me   - circle the flock counter-clockwise (off the right)
##   X  lie down     - stop where you are and hold the sheep
##   R  walk up      - circling: work closer. Otherwise walk straight at the
##                     flock and keep coming until told to lie down
##   F  get out      - circling: work wider. Otherwise back off and lie down
##   H  that'll do   - come back to heel
## At HEEL it trots after the player and keeps to their left rear.

enum Mode { STAND, HEEL, FLANK, LIE_DOWN, SIDE_RUN, WALK_UP, BACK_OFF }

const HUMAN := {
	"model": preload("res://assets/models/people/Casual_Male.fbx"),
	"model_scale": 0.54,
	"capsule_radius": 0.35,
	"capsule_height": 1.8,
	"anim": {"idle": "CharacterArmature|Idle", "walk": "CharacterArmature|Walk", "run": "CharacterArmature|Run"},
}
const DOG := {
	"model": preload("res://assets/models/animals/Husky.fbx"),
	"model_scale": 0.25,
	"capsule_radius": 0.3,
	"capsule_height": 0.8,
	"anim": {"idle": "AnimalArmature|Idle", "walk": "AnimalArmature|Walk", "run": "AnimalArmature|Gallop",
		# "lie" plays lie_down once, then loops lie_idle (tools/husky_lie_down.py).
		"lie_down": "AnimalArmature|LieDown", "lie_idle": "AnimalArmature|Lie_Idle",
		# Head-low "eye" while walking up holds its ground at the flock's edge.
		"crouch": "AnimalArmature|Idle_2_HeadLow"},
}

## Heel spot in the player's local space (-X left, +Z behind).
const HEEL_OFFSET := Vector3(-1.1, 0.0, 1.0)
const HEEL_MAX_SPEED := 9.0
const RUN_SPEED := 4.5
## If the player gets this far away (e.g. fell out of the world and respawned), snap back.
## Well past flank range, so "that'll do" from across a field runs the dog home.
const TELEPORT_DISTANCE := 80.0
## How close (metres) sheep let the dog get before fleeing. Smaller than the
## played dog's 15 m so a dog at heel only nudges sheep near the handler.
const DOG_SCARE_RADIUS := 10.0

## Flanking. The dog orbits the flock's centre at the flock's radius plus its
## working distance (never tighter than FLANK_MIN_RADIUS), so it works the sheep
## from outside instead of cutting through them. Walk up / get out step the
## working distance between MIN and MAX; wide enough and the dog circles
## without moving the sheep (its scare radius is 10 m).
const FLANK_SPEED := 9.0
## Cap on how fast the dog goes round the flock (rad/s), so a tight orbit is a
## steady circle instead of a 9 m/s whirl: 4 m/s at 8 m, full gallop only past
## 18 m. Closing on or backing out to the orbit still uses FLANK_SPEED.
const FLANK_MAX_ANGULAR_SPEED := 0.5
const FLANK_CLEARANCE := 6.0
const CLEARANCE_MIN := 2.0
const CLEARANCE_MAX := 14.0
const CLEARANCE_STEP := 2.0
const FLANK_MIN_RADIUS := 4.0
## Walk up: a steady walk, slower than a fleeing sheep, that stops this far
## outside the flock's edge rather than ploughing in.
const WALK_UP_SPEED := 2.5
const WALK_UP_STANDOFF := 2.0
## Get out from a standstill: back off this far, then lie down.
const BACK_OFF_DISTANCE := 4.0
## A flank picks the loose sheep nearest the handler within this range...
const FLANK_SEARCH_RADIUS := 40.0
## ...and works every loose sheep within this distance of the flock's centre.
const FLOCK_CLUSTER_RADIUS := 15.0
## With no sheep in range, a flank sends the dog this far out to the handler's
## left (come bye) or right (away), where it lies down.
const SIDE_RUN_DISTANCE := 15.0

## The handler's whistle for each call, played when the key is pressed
## (assets/audio/whistle/CREDITS.md). Non-positional: the handler whistles.
const WHISTLES := {
	"come_bye": preload("res://assets/audio/whistle/whistle_come_bye.ogg"),
	"away": preload("res://assets/audio/whistle/whistle_away.ogg"),
	"lie_down": preload("res://assets/audio/whistle/whistle_lie_down.ogg"),
	"thatll_do": preload("res://assets/audio/whistle/whistle_thatll_do.ogg"),
	"walk_up": preload("res://assets/audio/whistle/whistle_walk_up.ogg"),
	"get_out": preload("res://assets/audio/whistle/whistle_get_out.ogg"),
}
## Played faster than recorded (which also raises the pitch) and quietly.
const WHISTLE_SPEED := 1.3
const WHISTLE_VOLUME_DB := -12.0

## Whether the calls play their whistles (toggled from the chooser scene).
static var whistle_sounds_enabled: bool = true

var mode: int = Mode.STAND
var _data: Dictionary
var _model: Node3D
var _anim: AnimationPlayer
var _player: Node3D
var _gravity: float
## FLANK: +1 clockwise (come bye), -1 counter-clockwise (away to me).
var _flank_sign: float = 1.0
var _flock_centre := Vector3.ZERO
var _flock_radius: float = 0.0
var _has_flock: bool = false
var _side_target := Vector3.ZERO
## Gap kept between the flock's edge and the dog while flanking.
var working_clearance: float = FLANK_CLEARANCE
var _whistle_player: AudioStreamPlayer

func setup(as_human: bool, companion_mode: int) -> void:
	_data = HUMAN if as_human else DOG
	mode = companion_mode

func _ready() -> void:
	add_to_group("on_foot_companion")
	if is_dog():
		add_to_group(OnFootSheep.THREAT_GROUP)
	# The island terrain lives on layer 2.
	collision_mask = 1 | 2
	floor_snap_length = 0.5
	_gravity = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8) * 2.2

	var shape := CapsuleShape3D.new()
	shape.radius = _data["capsule_radius"]
	shape.height = _data["capsule_height"]
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position.y = shape.height * 0.5
	add_child(col)

	# Models face +Z at identity; turn them to face -Z like the player.
	_model = (_data["model"] as PackedScene).instantiate()
	_model.rotation_degrees = Vector3(0, 180, 0)
	_model.scale = Vector3.ONE * float(_data["model_scale"])
	add_child(_model)
	if _data == HUMAN:
		SkinTones.apply_random(_model)
	_anim = _model.get_node_or_null("AnimationPlayer") as AnimationPlayer
	# FBX clips import without a loop flag; the held lie must loop or the queue ends.
	if _anim != null and _data["anim"].has("lie_idle"):
		var hold := _anim.get_animation(_data["anim"]["lie_idle"])
		if hold != null:
			hold.loop_mode = Animation.LOOP_LINEAR
	_play("idle")

	if is_dog():
		_whistle_player = AudioStreamPlayer.new()
		_whistle_player.volume_db = WHISTLE_VOLUME_DB
		_whistle_player.pitch_scale = WHISTLE_SPEED
		add_child(_whistle_player)

func is_dog() -> bool:
	return _data == DOG

## Read by sheep (OnFootSheep.THREAT_GROUP).
func scare_radius() -> float:
	return DOG_SCARE_RADIUS

func _unhandled_input(event: InputEvent) -> void:
	if not is_dog() or mode == Mode.STAND:
		return
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.physical_keycode:
		KEY_Z:
			_whistle("come_bye")
			command_flank(true)
		KEY_C:
			_whistle("away")
			command_flank(false)
		KEY_X:
			_whistle("lie_down")
			command_lie_down()
		KEY_R:
			_whistle("walk_up")
			command_walk_up()
		KEY_F:
			_whistle("get_out")
			command_get_out()
		KEY_H:
			_whistle("thatll_do")
			command_heel()

## A new call cuts off the one still sounding, as a handler would.
func _whistle(cmd: String) -> void:
	if _whistle_player == null or not whistle_sounds_enabled:
		return
	_whistle_player.stream = WHISTLES[cmd]
	_whistle_player.play()

## "Come bye" (clockwise = true) or "away to me". Works the loose sheep nearest
## the handler; with none in range, runs out to the handler's side instead.
func command_flank(clockwise: bool) -> void:
	if not _find_player():
		return
	_flank_sign = 1.0 if clockwise else -1.0
	_has_flock = false
	var anchor := _nearest_loose_sheep(_player.global_position, FLANK_SEARCH_RADIUS)
	if anchor != null:
		_flock_centre = anchor.global_position
		_has_flock = _update_flock()
	if _has_flock:
		mode = Mode.FLANK
	else:
		# Come bye leaves off the handler's left, away off their right.
		var side := -_player.global_basis.x if clockwise else _player.global_basis.x
		side.y = 0.0
		_side_target = _player.global_position + side.normalized() * SIDE_RUN_DISTANCE
		mode = Mode.SIDE_RUN

func command_lie_down() -> void:
	mode = Mode.LIE_DOWN

func command_heel() -> void:
	mode = Mode.HEEL

## Circling: work closer. Otherwise walk straight at the nearest flock until
## told to lie down. That steady push is what fetches (or drives) the sheep.
func command_walk_up() -> void:
	if mode == Mode.FLANK:
		working_clearance = maxf(working_clearance - CLEARANCE_STEP, CLEARANCE_MIN)
		return
	var anchor := _nearest_loose_sheep(global_position, FLANK_SEARCH_RADIUS)
	if anchor == null:
		return
	_flock_centre = anchor.global_position
	if _update_flock():
		mode = Mode.WALK_UP

## Circling: work wider (give the sheep space). Lying down or walking up: back
## off a few metres away from the flock, then lie down.
func command_get_out() -> void:
	match mode:
		Mode.FLANK:
			working_clearance = minf(working_clearance + CLEARANCE_STEP, CLEARANCE_MAX)
		Mode.LIE_DOWN, Mode.WALK_UP:
			var anchor := _nearest_loose_sheep(global_position, FLANK_SEARCH_RADIUS)
			if anchor == null:
				return
			var away := global_position - anchor.global_position
			away.y = 0.0
			away = away.normalized() if away.length() > 0.01 else -global_basis.z
			_side_target = global_position + away * BACK_OFF_DISTANCE
			mode = Mode.BACK_OFF

## One line for the HUD, e.g. "come bye · working 6 m".
func status_text() -> String:
	var dist := "working %d m" % roundi(working_clearance)
	match mode:
		Mode.HEEL:
			return "at heel · " + dist
		Mode.FLANK:
			return ("come bye" if _flank_sign > 0.0 else "away to me") + " · " + dist
		Mode.LIE_DOWN:
			return "lying down · " + dist
		Mode.SIDE_RUN:
			return "running out · " + dist
		Mode.WALK_UP:
			return "walking up · " + dist
		Mode.BACK_OFF:
			return "getting out · " + dist
	return ""

func _physics_process(delta: float) -> void:
	velocity.y = 0.0 if is_on_floor() else velocity.y - _gravity * delta
	match mode:
		Mode.HEEL:
			_heel(delta)
		Mode.FLANK:
			_flank(delta)
		Mode.SIDE_RUN, Mode.BACK_OFF:
			_side_run(delta)
		Mode.WALK_UP:
			_walk_up(delta)
		Mode.LIE_DOWN:
			_lie_down(delta)
		_:
			velocity.x = 0.0
			velocity.z = 0.0
	move_and_slide()

func _find_player() -> bool:
	if _player == null or not is_instance_valid(_player):
		_player = get_tree().get_first_node_in_group("on_foot_player") as Node3D
	return _player != null

func _heel(delta: float) -> void:
	if not _find_player():
		return
	var spot := _player.global_transform * HEEL_OFFSET
	var to_spot := spot - global_position
	to_spot.y = 0.0
	var dist := to_spot.length()
	if dist > TELEPORT_DISTANCE:
		global_position = spot + Vector3(0, 0.5, 0)
		velocity = Vector3.ZERO
		return

	# Speed scales with the gap so the dog eases in at heel and sprints to catch up.
	var speed := clampf(dist * 3.0, 0.0, HEEL_MAX_SPEED) if dist > 0.2 else 0.0
	var target := to_spot.normalized() * speed
	var horiz := _steer(target, delta)
	# At heel, face the same way as the player.
	_face_and_animate(horiz, delta, _player.global_rotation.y)

## Orbit the flock at working distance in the commanded direction until told
## otherwise. The centre is re-measured every frame so the dog follows the sheep.
func _flank(delta: float) -> void:
	if not _update_flock():
		# Flock penned or gone: nothing left to work.
		mode = Mode.LIE_DOWN
		_lie_down(delta)
		return
	var radial := global_position - _flock_centre
	radial.y = 0.0
	var dist := radial.length()
	radial = radial / dist if dist > 0.01 else Vector3.BACK
	# UP x radial is counter-clockwise seen from above; flip for clockwise.
	var tangent := Vector3.UP.cross(radial) * -_flank_sign
	var working := maxf(_flock_radius + working_clearance, FLANK_MIN_RADIUS)
	# Too close: mostly push out. Too far: spiral in (a pear-shaped outrun).
	var correction := clampf((working - dist) * 0.5, -1.5, 1.5)
	var around := minf(FLANK_SPEED, FLANK_MAX_ANGULAR_SPEED * maxf(dist, FLANK_MIN_RADIUS))
	var target := (tangent * around + radial * correction * FLANK_SPEED).limit_length(FLANK_SPEED)
	var horiz := _steer(target, delta)
	_face_and_animate(horiz, delta, rotation.y)

## Run (side run) or trot (back off) to _side_target, then lie down.
func _side_run(delta: float) -> void:
	var to_target := _side_target - global_position
	to_target.y = 0.0
	if to_target.length() < 0.5:
		mode = Mode.LIE_DOWN
		_lie_down(delta)
		return
	var top := FLANK_SPEED if mode == Mode.SIDE_RUN else WALK_UP_SPEED * 1.5
	var speed := clampf(to_target.length() * 3.0, 2.0, top)
	var horiz := _steer(to_target.normalized() * speed, delta)
	_face_and_animate(horiz, delta, rotation.y)

## Walk steadily at the flock's centre, stopping just outside its edge, and keep
## following it as the sheep give ground. Runs until another command.
func _walk_up(delta: float) -> void:
	if not _update_flock():
		mode = Mode.LIE_DOWN
		_lie_down(delta)
		return
	var to_centre := _flock_centre - global_position
	to_centre.y = 0.0
	var gap := to_centre.length() - (_flock_radius + WALK_UP_STANDOFF)
	var speed := clampf(gap * 2.0, 0.0, WALK_UP_SPEED)
	var dir := to_centre.normalized() if to_centre.length() > 0.01 else Vector3.ZERO
	var horiz := _steer(dir * speed, delta)
	_face_and_animate(horiz, delta, atan2(-dir.x, -dir.z), "crouch")

## Hold position, eyeing the nearest loose sheep. Still pressures the flock
## (scare radius), which is what holds the sheep in place.
func _lie_down(delta: float) -> void:
	var horiz := _steer(Vector3.ZERO, delta)
	var yaw := rotation.y
	var sheep := _nearest_loose_sheep(global_position, FLANK_SEARCH_RADIUS)
	if sheep != null:
		var to := sheep.global_position - global_position
		yaw = atan2(-to.x, -to.z)
	_face_and_animate(horiz, delta, yaw, "lie")

func _steer(target: Vector3, delta: float) -> Vector3:
	var horiz := Vector3(velocity.x, 0.0, velocity.z).move_toward(target, 30.0 * delta)
	velocity.x = horiz.x
	velocity.z = horiz.z
	return horiz

## Face travel while moving, otherwise `rest_yaw`.
func _face_and_animate(horiz: Vector3, delta: float, rest_yaw: float, rest_anim := "idle") -> void:
	var moving := horiz.length() > 0.5
	var yaw := atan2(-horiz.x, -horiz.z) if moving else rest_yaw
	rotation.y = lerp_angle(rotation.y, yaw, clampf(delta * 8.0, 0.0, 1.0))
	if horiz.length() > RUN_SPEED:
		_play("run")
	elif moving:
		_play("walk")
	else:
		_play(rest_anim)

## Re-centre on the loose sheep around the current flock centre. False if none.
func _update_flock() -> bool:
	var members: Array[Vector3] = []
	for s in get_tree().get_nodes_in_group("on_foot_sheep"):
		var sheep := s as OnFootSheep
		if sheep == null or sheep.penned or sheep.dead:
			continue
		var off := sheep.global_position - _flock_centre
		off.y = 0.0
		if off.length() <= FLOCK_CLUSTER_RADIUS:
			members.append(sheep.global_position)
	if members.is_empty():
		return false
	var centre := Vector3.ZERO
	for p in members:
		centre += p
	centre /= members.size()
	var radius := 0.0
	for p in members:
		radius = maxf(radius, Vector2(p.x - centre.x, p.z - centre.z).length())
	_flock_centre = centre
	_flock_radius = radius
	return true

func _nearest_loose_sheep(from: Vector3, max_dist: float) -> OnFootSheep:
	var best: OnFootSheep = null
	var best_d := max_dist
	for s in get_tree().get_nodes_in_group("on_foot_sheep"):
		var sheep := s as OnFootSheep
		if sheep == null or sheep.penned or sheep.dead:
			continue
		var d := Vector2(sheep.global_position.x - from.x, sheep.global_position.z - from.z).length()
		if d <= best_d:
			best_d = d
			best = sheep
	return best

func _play(key: String) -> void:
	if _anim == null:
		return
	if key == "lie" and _data["anim"].has("lie_down"):
		var down: String = _data["anim"]["lie_down"]
		var hold: String = _data["anim"]["lie_idle"]
		if _anim.current_animation == down or _anim.current_animation == hold:
			return
		_anim.play(down, 0.2)
		_anim.queue(hold)
		return
	var clip: String = _data["anim"].get(key, _data["anim"]["idle"])
	if _anim.current_animation != clip:
		_anim.play(clip, 0.15)
