class_name OnFootSheep extends CharacterBody3D
## Flock sheep for the On Foot plane. Grazes in place, drifts back toward the
## flock, and bolts away from any threat (the player, a working dog companion)
## once inside that threat's scare radius. Standalone: no navmesh or terrain needed.

const MODEL_SCENE := preload("res://assets/models/animals/Sheep.fbx")

@export var wander_speed: float = 1.2
## Nights survived since birth. Younger than ADULT_AGE is a lamb: smaller, and too
## young to breed.
const ADULT_AGE := 2
const LAMB_SCALE := 0.6
const DEATH_FALL_TIME := 0.35
## Nodes sheep flee from. Members expose scare_radius() (metres).
const THREAT_GROUP := "sheep_threats"

signal noise_emitted(world_position: Vector3)

@export var flee_speed: float = 5.5
## Flee speed scales with distance from the player: full speed inside
## (scare radius - flee_full_speed_inset), easing linearly down to
## flee_edge_speed_mult of flee_speed at the scare radius, so sheep at the edge
## of the ring meander away at a trot instead of snapping on and off.
@export var flee_full_speed_inset: float = 7.0
@export_range(0.0, 1.0) var flee_edge_speed_mult: float = 0.33
@export var turn_rate: float = 6.0
@export var accel: float = 14.0
@export var arena_half_size: float = 90.0
## A bark inside the player's bark radius keeps a sheep running for this long
## (seconds, min..max), even once it is outside the normal scare radius.
@export var startle_time_min: float = 2.0
@export var startle_time_max: float = 2.5
## A bark makes a calm sheep hop straight up before it bolts.
@export var react_time: float = 0.4
@export var react_hop_height: float = 0.6
## Each sheep waits a random beat (seconds, min..max) after a bark before hopping.
@export var react_delay_min: float = 0.0
@export var react_delay_max: float = 0.18
## Chance that a sheep already running still gets spooked into a hop by a bark.
@export_range(0.0, 1.0) var running_react_chance: float = 0.1

## Flocking weights (Jadhav et al. 2024, docs/sheep-flocking-plan.md). Every term
## is a unit vector times a constant; none depend on distance.
@export_group("Flocking")
## Nearest mates a sheep perceives; it attracts to n_att random ones of those and
## aligns to n_ali random ones of the attracting set.
@export var flock_k: int = 10
@export var flock_n_att: int = 5
@export var flock_n_ali: int = 1
@export var w_dog: float = 1.0
@export var w_rep: float = 2.0
@export var w_att: float = 1.5
@export var w_ali: float = 1.3
## Previous heading carried into the next one (smooths turns, lets turns ripple
## through the flock instead of snapping).
@export var w_inertia: float = 1.0
@export var noise_strength: float = 0.5
## Mates closer than this repel; the neighbour subset and noise are re-rolled
## about once a second (per sheep, staggered) so 60 Hz noise doesn't become jitter.
@export var rep_distance: float = 1.5
@export var resample_interval: float = 1.0
@export_group("")

var age_days: int = ADULT_AGE
var dead: bool = false

## True once the pen has claimed this sheep; it then ignores the player.
var penned: bool = false
var _slot_pos := Vector3.ZERO
var _slot_yaw: float = 0.0
var _pen_walk_left: float = 0.0
var _frozen: bool = false
var _death_fall_left: float = 0.0
var _death_start_rotation: float = 0.0
var _death_start_y: float = 0.0

var _model: Node3D
var _anim: AnimationPlayer
var _player: Node3D
var _terrain: Node = null
var _gravity: float
var _wander_dir := Vector3.ZERO
var _state_left: float = 0.0
var _grazing: bool = true
var _fleeing: bool = false
var _startled_left: float = 0.0
var _react_left: float = 0.0
var _react_delay_left: float = 0.0
var _listening_to: Node = null
var _bob_t: float = randf() * TAU
var _heading := Vector3.ZERO
var _noise := Vector3.ZERO
var _resample_left: float = randf() * 1.0
var _att_mates: Array = []
var _ali_mates: Array = []

# One snapshot of every free sheep per physics frame, shared by all of them, so
# neighbour queries don't each re-walk the group (and re-read positions).
static var _snap_frame: int = -1
## Dedicated physics layer so sword/arrow queries and the pen detector see sheep only.
const COLLISION_LAYER := 4
static var _snap: Array = []
static var _threats: Array = []

func _ready() -> void:
	add_to_group("on_foot_sheep")
	collision_layer = COLLISION_LAYER
	collision_mask = 1 | 2 | COLLISION_LAYER # World objects, island terrain, and other sheep.
	_terrain = get_tree().get_first_node_in_group("heightmap_terrain")
	_gravity = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)

	var shape := CapsuleShape3D.new()
	shape.radius = 0.32
	shape.height = 0.9
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position.y = shape.height * 0.5
	add_child(col)

	# Same placement as sheep.tscn: rotated so the model faces -Z.
	_model = MODEL_SCENE.instantiate()
	_model.rotation_degrees = Vector3(0, 180, 0)
	_model.scale = Vector3.ONE * 0.117 * (1.0 if is_adult() else LAMB_SCALE)
	add_child(_model)
	_anim = _model.get_node_or_null("AnimationPlayer") as AnimationPlayer
	if _anim != null:
		_anim.play("Armature|Idle")

	_state_left = randf_range(0.5, 4.0)

func is_adult() -> bool:
	return age_days >= ADULT_AGE

func is_dead() -> bool:
	return dead

## Permanently marks this sheep dead, emits a flock alarm and tips the model
## onto its side. Dead sheep stay in the scene as a visible body.
func die() -> void:
	if dead:
		return
	dead = true
	penned = true
	_frozen = true
	velocity = Vector3.ZERO
	collision_layer = 0
	collision_mask = 0
	_death_fall_left = DEATH_FALL_TIME
	_death_start_rotation = _model.rotation.z
	_death_start_y = _model.position.y
	noise_emitted.emit(global_position)

## Nearby sheep hear the death cry and startle once.
func hear_noise(noise_pos: Vector3) -> void:
	if dead or penned:
		return
	var offset := global_position - noise_pos
	offset.y = 0.0
	if offset.length() <= 12.0:
		_startled_left = maxf(_startled_left, startle_time_min)
		_react_delay_left = maxf(_react_delay_left, randf_range(react_delay_min, react_delay_max))

## Called by the pen when this sheep enters: walk to the slot, then stand still.
func pen_in(slot_pos: Vector3, yaw: float) -> void:
	penned = true
	_slot_pos = slot_pos
	_slot_yaw = yaw
	_pen_walk_left = 8.0

func _penned_step(delta: float) -> void:
	if _frozen:
		return
	var to_slot := _slot_pos - global_position
	to_slot.y = 0.0
	_pen_walk_left -= delta
	if to_slot.length() < 0.15 or _pen_walk_left <= 0.0:
		# Arrived (or crowded out for too long): lock in place, stop animating.
		_frozen = true
		velocity = Vector3.ZERO
		global_position = Vector3(_slot_pos.x, global_position.y, _slot_pos.z)
		rotation.y = _slot_yaw
		_model.position.y = 0.0
		_model.rotation.z = 0.0
		if _anim != null:
			_anim.pause()
		return
	var horiz := Vector3(velocity.x, 0.0, velocity.z).move_toward(to_slot.normalized() * wander_speed, accel * delta)
	velocity.x = horiz.x
	velocity.z = horiz.z
	velocity.y = 0.0 if is_on_floor() else velocity.y - _gravity * delta
	move_and_slide()
	_face_and_animate(delta, horiz)

func _physics_process(delta: float) -> void:
	if dead:
		_death_fall_left = maxf(_death_fall_left - delta, 0.0)
		var t := 1.0 - _death_fall_left / DEATH_FALL_TIME
		_model.rotation.z = lerpf(_death_start_rotation, PI * 0.5, t)
		_model.position.y = lerpf(_death_start_y, 0.0, t)
		return
	if penned:
		_penned_step(delta)
		return
	if _player == null or not is_instance_valid(_player):
		_player = get_tree().get_first_node_in_group("on_foot_player") as Node3D
	if _player != null and _listening_to != _player and _player.has_signal("barked"):
		_player.connect("barked", _on_player_barked)
		_listening_to = _player
	_startled_left = maxf(_startled_left - delta, 0.0)
	if _react_delay_left > 0.0:
		_react_delay_left -= delta
		if _react_delay_left <= 0.0:
			_react_left = react_time
	if _react_delay_left > 0.0 or _react_left > 0.0:
		_react_step(delta)
		return

	var desired := Vector3.ZERO
	var speed := wander_speed
	_fleeing = false

	_refresh_snapshot()
	_tick_resample(delta)
	var flee_dir := _flee_direction()
	if flee_dir != Vector3.ZERO:
		_fleeing = true
		desired = flee_dir
		speed = flee_speed * _flee_speed_factor()
	else:
		_state_left -= delta
		if _state_left <= 0.0:
			_grazing = not _grazing
			_state_left = randf_range(2.0, 5.0) if _grazing else randf_range(1.5, 3.5)
			_wander_dir = _pick_wander_dir()
		if not _grazing:
			desired = _wander_dir
		else:
			speed = 0.0

	if desired != Vector3.ZERO:
		desired = _avoid_water(desired)
		if desired == Vector3.ZERO:
			speed = 0.0
	if desired != Vector3.ZERO:
		_heading = desired
	elif speed == 0.0:
		_heading = Vector3.ZERO

	var target := desired * speed
	var horiz := Vector3(velocity.x, 0.0, velocity.z).move_toward(target, accel * delta)
	velocity.x = horiz.x
	velocity.z = horiz.z
	if is_on_floor():
		velocity.y = 0.0
	else:
		velocity.y -= _gravity * delta

	move_and_slide()
	_face_and_animate(delta, horiz)

## Sheep won't walk into the sea or pond: if the way ahead is water, swing
## toward the nearest dry heading (or stop if boxed in).
func _avoid_water(dir: Vector3) -> Vector3:
	if _terrain == null:
		return dir
	const MIN_LAND_HEIGHT := 0.6
	for deg in [0.0, 40.0, -40.0, 80.0, -80.0, 130.0, -130.0]:
		var d := dir.rotated(Vector3.UP, deg_to_rad(deg))
		var ahead := global_position + d * 2.0
		if _terrain.get_height(ahead.x, ahead.z) >= MIN_LAND_HEIGHT:
			return d
	return Vector3.ZERO

## The player barked: sheep within the bark radius bolt for a few seconds.
func _on_player_barked(bark_pos: Vector3) -> void:
	if penned or _player == null or not _player.has_method("bark_radius"):
		return
	var off := global_position - bark_pos
	off.y = 0.0
	if off.length() <= _player.call("bark_radius"):
		var calm := _startled_left <= 0.0 and not _fleeing
		_startled_left = randf_range(startle_time_min, startle_time_max)
		if calm or randf() < running_react_chance:
			_react_delay_left = maxf(randf_range(react_delay_min, react_delay_max), 0.001)

## Startle hop: stand still and jump straight up, then bolt (the bark's startle
## timer is already set, so the flee starts as soon as we land).
func _react_step(delta: float) -> void:
	_react_left = maxf(_react_left - delta, 0.0)
	var t := 1.0 - _react_left / react_time
	_model.position.y = sin(t * PI) * react_hop_height
	_model.rotation.z = 0.0
	var horiz := Vector3(velocity.x, 0.0, velocity.z).move_toward(Vector3.ZERO, accel * delta)
	velocity.x = horiz.x
	velocity.z = horiz.z
	velocity.y = 0.0 if is_on_floor() else velocity.y - _gravity * delta
	move_and_slide()

## Direction away from every threat inside its scare radius (blended with the
## flock terms), or zero if no threat is close enough to bother this sheep.
## A sheep squeezed between handler and dog feels both pushes.
func _flee_direction() -> Vector3:
	var away := Vector3.ZERO
	for t in _threats:
		if not is_instance_valid(t):
			continue
		var off := _flat_offset_from(t)
		var dist := off.length()
		# Hysteresis: once running, keep going a little past the trigger distance.
		if dist <= _scare_of(t) * (1.2 if _fleeing else 1.0):
			away += off / dist if dist > 0.01 else Vector3.FORWARD
	if away == Vector3.ZERO:
		if _startled_left <= 0.0:
			return Vector3.ZERO
		# Bark-startled: keep bolting away from whatever is pressing hardest.
		var nearest := _pressing_threat()
		if nearest == null:
			return Vector3.ZERO
		away = _flat_offset_from(nearest)
	away = away.normalized() if away.length() > 0.01 else Vector3.FORWARD
	# Flee while still flocking: attraction and alignment keep the mob together
	# and polarized instead of fanning out radially from the dog.
	var steer := away * w_dog + _edge_push() + _separation() * w_rep
	steer += _attraction() * w_att + _alignment() * w_ali
	steer += _heading * w_inertia + _noise * noise_strength
	steer.y = 0.0
	return steer.normalized() if steer.length() > 0.001 else away

## Flee speed multiplier: 1.0 within the inner zone of the most pressing threat,
## easing linearly to flee_edge_speed_mult at its scare radius. A bark-startled
## sheep bolts at full speed regardless of distance.
func _flee_speed_factor() -> float:
	if _startled_left > 0.0:
		return 1.0
	var threat := _pressing_threat()
	if threat == null:
		return 1.0
	var scare := _scare_of(threat)
	var inner := maxf(scare - flee_full_speed_inset, 0.0)
	var span := maxf(scare - inner, 0.001)
	var t := clampf((_flat_offset_from(threat).length() - inner) / span, 0.0, 1.0)
	return lerpf(1.0, flee_edge_speed_mult, t)

## The threat deepest inside its own scare radius (smallest distance / radius).
func _pressing_threat() -> Node3D:
	var best: Node3D = null
	var best_ratio := INF
	for t in _threats:
		if not is_instance_valid(t):
			continue
		var ratio := _flat_offset_from(t).length() / _scare_of(t)
		if ratio < best_ratio:
			best_ratio = ratio
			best = t
	return best

func _scare_of(threat: Node) -> float:
	return maxf(float(threat.call("scare_radius")), 0.01) if threat.has_method("scare_radius") else 8.0

func _flat_offset_from(threat: Node3D) -> Vector3:
	var off := global_position - threat.global_position
	off.y = 0.0
	return off

## Gentle wander that keeps drifting back toward nearby mates (not the global
## centroid, which sits in empty space when the flock is split into clumps).
func _pick_wander_dir() -> Vector3:
	var dir := Vector3.FORWARD.rotated(Vector3.UP, randf() * TAU)
	var to_mates := _attraction()
	if to_mates != Vector3.ZERO:
		var centre_off := _mean_offset(_att_mates)
		if centre_off.length() > 5.0:
			dir = (dir + to_mates * 1.5).normalized()
	return (dir + _edge_push() * 2.0).normalized()

func _edge_push() -> Vector3:
	var push := Vector3.ZERO
	var margin := 12.0
	var p := global_position
	if absf(p.x) > arena_half_size - margin:
		push.x = -signf(p.x)
	if absf(p.z) > arena_half_size - margin:
		push.z = -signf(p.z)
	return push

## Hard-ish spacing: push away from every mate inside rep_distance.
func _separation() -> Vector3:
	var push := Vector3.ZERO
	var pos := global_position
	for m in _snap:
		if m == self:
			continue
		var off: Vector3 = pos - (m as Node3D).global_position
		off.y = 0.0
		var d := off.length()
		if d > 0.01 and d < rep_distance:
			push += off / d * (rep_distance - d) / rep_distance
	return push

func _refresh_snapshot() -> void:
	var frame := Engine.get_physics_frames()
	if frame == _snap_frame:
		return
	_snap_frame = frame
	_snap.clear()
	for m in get_tree().get_nodes_in_group("on_foot_sheep"):
		_snap.append(m)
	_threats.clear()
	for t in get_tree().get_nodes_in_group(THREAT_GROUP):
		_threats.append(t)

## Re-roll which of the k nearest mates this sheep attends to, plus the noise
## vector, about once per resample_interval.
func _tick_resample(delta: float) -> void:
	_resample_left -= delta
	if _resample_left > 0.0:
		return
	_resample_left = resample_interval * randf_range(0.75, 1.25)
	_noise = Vector3.FORWARD.rotated(Vector3.UP, randf() * TAU) * randf()
	var near: Array = []
	var pos := global_position
	for m in _snap:
		if m == self or (m as OnFootSheep).penned:
			continue
		var off: Vector3 = (m as Node3D).global_position - pos
		off.y = 0.0
		near.append([off.length_squared(), m])
	near.sort_custom(func(a, b): return a[0] < b[0])
	var pool: Array = []
	for i in mini(flock_k, near.size()):
		pool.append(near[i][1])
	pool.shuffle()
	_att_mates = pool.slice(0, flock_n_att)
	_ali_mates = _att_mates.slice(0, flock_n_ali)

func _mean_offset(mates: Array) -> Vector3:
	var sum := Vector3.ZERO
	var n := 0
	for m in mates:
		if is_instance_valid(m):
			sum += (m as Node3D).global_position - global_position
			n += 1
	if n == 0:
		return Vector3.ZERO
	sum.y = 0.0
	return sum / n

## Unit direction toward the mean of the attended neighbours.
func _attraction() -> Vector3:
	var off := _mean_offset(_att_mates)
	return off.normalized() if off.length() > 0.01 else Vector3.ZERO

## Unit mean heading of the aligned neighbours (their current velocity).
func _alignment() -> Vector3:
	var sum := Vector3.ZERO
	for m in _ali_mates:
		if is_instance_valid(m):
			var v: Vector3 = (m as CharacterBody3D).velocity
			v.y = 0.0
			if v.length() > 0.2:
				sum += v.normalized()
	return sum.normalized() if sum.length() > 0.01 else Vector3.ZERO

func _face_and_animate(delta: float, horiz: Vector3) -> void:
	var speed := horiz.length()
	if speed > 0.2:
		var target_yaw := atan2(-horiz.x, -horiz.z)
		rotation.y = lerp_angle(rotation.y, target_yaw, clampf(delta * turn_rate, 0.0, 1.0))
	# The model only ships Idle and Jump clips, so fake a trot with a bob and sway.
	if speed > 0.2:
		_bob_t += delta * speed * (4.0 if _fleeing else 6.0)
		_model.position.y = absf(sin(_bob_t)) * (0.12 if _fleeing else 0.05)
		_model.rotation.z = sin(_bob_t) * 0.06
	else:
		_model.position.y = move_toward(_model.position.y, 0.0, delta)
		_model.rotation.z = move_toward(_model.rotation.z, 0.0, delta)
