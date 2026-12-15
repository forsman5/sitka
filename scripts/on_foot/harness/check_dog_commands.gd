extends SceneTree

## Headless check for the companion dog's herding commands
## (docs/sheepdog-commands.md). A stub handler stands at the origin facing -Z
## with a flock 25 m ahead:
##   1. "come bye" sends the dog clockwise around to the balance point
##      (far side of the flock) without driving the sheep off;
##   2. "lie down" there holds the dog; its pressure nudges the flock toward
##      the handler and then holds it;
##   3. "walk up" from there fetches the flock to the handler;
##   4. "get out" from lying down backs the dog off; "get out" x4 while
##      flanking circles wide enough to leave the sheep alone;
##   5. "that'll do" brings it back to heel;
##   6. "away" with no sheep in range runs the dog out to the handler's right.
## Run with:
##   godot --headless --path . --script res://scripts/on_foot/harness/check_dog_commands.gd

const SheepScript = preload("res://scripts/on_foot/on_foot_sheep.gd")
const CompanionScript = preload("res://scripts/on_foot/on_foot_companion.gd")

const N := 12
const SEED := 4242
const FLOCK_START := Vector3(0, 0, -25)
## Angle (degrees) between handler and dog, seen from the flock, that counts as
## the balance point.
const BALANCE_DEG := 160.0
const OUTRUN_LIMIT := 15.0
const HOLD_SECONDS := 15.0
const FETCH_LIMIT := 30.0
## Walk up stops once the flock centre is this close to the handler.
const FETCH_TO := 12.0
const WIDE_SECONDS := 10.0
const HEEL_SECONDS := 10.0
const SIDE_SECONDS := 12.0

class StubHandler extends Node3D:
	func scare_radius() -> float:
		return 8.0

enum Phase { SETTLE, OUTRUN, HOLD, FETCH, BACK_OFF, WIDE, HEEL, SIDE, DONE }

var _handler: StubHandler
var _dog: CharacterBody3D
var _sheep: Array = []
var _phase: int = Phase.SETTLE
var _phase_t: float = 0.0
var _ok := true
var _swept := 0.0
var _last_angle := 0.0
var _outrun_time := 0.0
var _hold_start_dist := 0.0
var _min_dog_to_sheep := INF
var _fetch_start_dist := 0.0
var _back_off_start := 0.0
var _wide_min := INF

func _initialize() -> void:
	seed(SEED)
	var floor_body := StaticBody3D.new()
	var floor_col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1000, 1, 1000)
	floor_col.shape = box
	floor_body.add_child(floor_col)
	floor_body.position.y = -0.5
	root.add_child(floor_body)

	_handler = StubHandler.new()
	_handler.add_to_group("on_foot_player")
	_handler.add_to_group(SheepScript.THREAT_GROUP)
	root.add_child(_handler)

	_dog = CompanionScript.new()
	_dog.setup(false, CompanionScript.Mode.HEEL)
	_dog.position = CompanionScript.HEEL_OFFSET + Vector3(0, 0.3, 0)
	root.add_child(_dog)

	for i in N:
		var s: CharacterBody3D = SheepScript.new()
		s.position = FLOCK_START + Vector3(randf_range(-2.0, 2.0), 0.05, randf_range(-2.0, 2.0))
		root.add_child(s)
		_sheep.append(s)

func _physics_process(delta: float) -> bool:
	_phase_t += delta
	var centre := _centroid()
	match _phase:
		Phase.SETTLE:
			if _phase_t >= 3.0:
				_dog.command_flank(true)
				_assert(_dog.mode == CompanionScript.Mode.FLANK, "come bye with sheep in range should flank")
				_last_angle = _handler_dog_angle(centre)
				_next(Phase.OUTRUN)
		Phase.OUTRUN:
			var a := _handler_dog_angle(centre)
			_swept += wrapf(a - _last_angle, -PI, PI)
			_last_angle = a
			_min_dog_to_sheep = minf(_min_dog_to_sheep, _dog_to_nearest_sheep())
			var from_handler := absf(rad_to_deg(wrapf(a, -PI, PI)))
			if from_handler >= BALANCE_DEG:
				_outrun_time = _phase_t
				_dog.command_lie_down()
				_hold_start_dist = _flat(centre).length()
				_next(Phase.HOLD)
			elif _phase_t > OUTRUN_LIMIT:
				_assert(false, "dog never reached the balance point (%.0f deg)" % from_handler)
				_next(Phase.DONE)
		Phase.HOLD:
			if _phase_t >= HOLD_SECONDS:
				_report_hold(centre)
				_assert(_dog_clip() == CompanionScript.DOG["anim"]["lie_idle"],
					"held dog should be in the looping lie pose, was %s" % _dog_clip())
				_fetch_start_dist = _flat(centre).length()
				_dog.command_walk_up()
				_assert(_dog.mode == CompanionScript.Mode.WALK_UP, "walk up from lying down should walk in")
				_next(Phase.FETCH)
		Phase.FETCH:
			var d := _flat(centre).length()
			if d <= FETCH_TO or _phase_t > FETCH_LIMIT:
				_dog.command_lie_down()
				var straggle := _straggle(centre)
				print("fetch: flock %.1f m -> %.1f m from handler in %.1f s, max straggle %.1f m" \
					% [_fetch_start_dist, d, _phase_t, straggle])
				_assert(d <= FETCH_TO, "walk up should fetch the flock to the handler")
				_assert(straggle < 12.0, "flock should stay together while fetched")
				_back_off_start = _flat(_dog.global_position - centre).length()
				_dog.command_get_out()
				_assert(_dog.mode == CompanionScript.Mode.BACK_OFF, "get out while lying down should back off")
				_next(Phase.BACK_OFF)
		Phase.BACK_OFF:
			if _phase_t >= 4.0:
				var gap := _flat(_dog.global_position - centre).length()
				print("back off: dog %.1f m -> %.1f m from flock centre, mode=%d" % [_back_off_start, gap, _dog.mode])
				_assert(gap - _back_off_start > 2.5, "get out should back the dog off the flock")
				_assert(_dog.mode == CompanionScript.Mode.LIE_DOWN, "dog should lie down after backing off")
				_dog.command_flank(false)
				for i in 4:
					_dog.command_get_out()
				_assert(is_equal_approx(_dog.working_clearance, CompanionScript.CLEARANCE_MAX), \
					"get out x4 should widen to the max working distance")
				_dog.command_walk_up()
				_assert(_dog.mode == CompanionScript.Mode.FLANK, "walk up while circling should keep circling")
				_dog.command_get_out()
				_next(Phase.WIDE)
		Phase.WIDE:
			# Let it swing out to the wide orbit before measuring.
			if _phase_t > 3.0:
				_wide_min = minf(_wide_min, _dog_to_nearest_sheep())
			if _phase_t >= WIDE_SECONDS:
				print("wide flank: closest to a sheep %.1f m (scare radius %.0f m)" \
					% [_wide_min, CompanionScript.DOG_SCARE_RADIUS])
				_assert(_wide_min > CompanionScript.DOG_SCARE_RADIUS - 1.0, "a max-width flank should give the sheep space")
				_dog.command_heel()
				_next(Phase.HEEL)
		Phase.HEEL:
			if _phase_t >= HEEL_SECONDS:
				var heel: Vector3 = _handler.global_transform * CompanionScript.HEEL_OFFSET
				var gap := _flat(_dog.global_position - heel).length()
				print("heel: %.2f m from heel spot" % gap)
				_assert(gap < 1.0, "that'll do should bring the dog to heel")
				_assert(not _dog_clip().contains("Lie"), "dog at heel should be up, was %s" % _dog_clip())
				# Walk the handler well away from the flock and send "away".
				_handler.global_position = Vector3(0, 0, 60)
				_dog.command_flank(false)
				_assert(_dog.mode == CompanionScript.Mode.SIDE_RUN, "away with no sheep in range should side-run")
				_next(Phase.SIDE)
		Phase.SIDE:
			if _phase_t >= SIDE_SECONDS:
				var target := Vector3(CompanionScript.SIDE_RUN_DISTANCE, 0, 60)
				var gap := _flat(_dog.global_position - target).length()
				print("side run: %.2f m from handler's right, mode=%d" % [gap, _dog.mode])
				_assert(gap < 1.5, "away should run out to the handler's right")
				_assert(_dog.mode == CompanionScript.Mode.LIE_DOWN, "dog should lie down after a side run")
				_next(Phase.DONE)
		Phase.DONE:
			print("DOG COMMANDS OK" if _ok else "DOG COMMANDS FAILED")
			quit(0 if _ok else 1)
			return true
	return false

func _dog_clip() -> String:
	var ap := _dog.get("_anim") as AnimationPlayer
	return ap.current_animation if ap != null else ""

func _report_hold(centre: Vector3) -> void:
	var end_dist := _flat(centre).length()
	var straggle := _straggle(centre)
	var swept_deg := rad_to_deg(_swept)
	print("outrun: %.1f s, swept %.0f deg (negative = clockwise from above), closest to a sheep %.1f m" \
		% [_outrun_time, swept_deg, _min_dog_to_sheep])
	print("hold: flock %.1f m -> %.1f m from handler, max straggle %.1f m" \
		% [_hold_start_dist, end_dist, straggle])
	_assert(swept_deg < 0.0, "come bye should circle clockwise seen from above")
	_assert(_min_dog_to_sheep > 2.0, "dog should stay wide of the sheep while flanking")
	_assert(_hold_start_dist - end_dist > 1.0, "dog at balance should nudge the flock toward the handler")
	_assert(straggle < 12.0, "flock should stay together")

## Signed angle (radians) from the handler direction to the dog direction,
## both seen from the flock centre.
func _handler_dog_angle(centre: Vector3) -> float:
	var h := _flat(_handler.global_position - centre)
	var d := _flat(_dog.global_position - centre)
	return atan2(h.cross(d).y, h.dot(d))

func _straggle(centre: Vector3) -> float:
	var worst := 0.0
	for s in _sheep:
		worst = maxf(worst, _flat(s.global_position - centre).length())
	return worst

func _dog_to_nearest_sheep() -> float:
	var best := INF
	for s in _sheep:
		best = minf(best, _flat(s.global_position - _dog.global_position).length())
	return best

func _centroid() -> Vector3:
	var c := Vector3.ZERO
	for s in _sheep:
		c += s.global_position
	return _flat(c / _sheep.size())

func _flat(v: Vector3) -> Vector3:
	return Vector3(v.x, 0.0, v.z)

func _next(phase: int) -> void:
	_phase = phase
	_phase_t = 0.0

func _assert(condition: bool, message: String) -> void:
	if not condition:
		_ok = false
		push_error("FAIL: " + message)
