extends SceneTree

## Wage-aware hiring acceptance check (no scene needed). Run with:
##   godot --headless --path . --script res://scripts/sim/harness/check_wage_hiring.gd
## HESimulation._hire_for_settlement: openings compete on the wage they offer.
## The unemployed go to the best-paying opening first (the least-filled one on a
## tie); a business hiring into an empty crew offers the going rate and keeps
## it as its entry wage; once the pool is empty, an employed household moves
## only for JOB_SWITCH_PREMIUM more pay, after JOB_SWITCH_MIN_TENURE_DAYS, never
## leaving its employer without the lowest-ID household, and at most
## CAPACITY_STEP_MAX_WORKERS per business per pass. Wages are pinned through
## HEWages' per-day caches so each rule is tested on its own.

const HESimulation = preload("res://scripts/sim/household_economy/he_simulation.gd")
const HEScenarioSeeds = preload("res://scripts/sim/household_economy/data/he_scenario_seeds.gd")

const SEED := 4242
const SID := HEScenarioSeeds.SETTLEMENT_ID
const FARM := HEScenarioSeeds.FARM_BUSINESS_ID
const WOODLOT := HEScenarioSeeds.WOODLOT_BUSINESS_ID

var _ok := true

func _init() -> void:
	_check_best_offer_hired_first()
	_check_tie_goes_to_least_filled()
	_check_switch_for_better_pay()
	_check_no_switch_without_premium()
	_check_no_switch_before_tenure()
	_check_entrant_offers_going_rate()
	print("WAGE HIRING %s" % ("OK" if _ok else "FAILED"))
	quit(0 if _ok else 1)

func _assert(condition: bool, message: String) -> void:
	if not condition:
		_ok = false
		push_error("FAIL: " + message)

## The small village with every privately employed household out of work and
## every private business closed to hiring, so a check opens only the jobs it
## means to. The administrator and warehouse crew are staffed first, so their
## own staffing rules have nothing left to take.
func _fresh() -> HESimulation:
	var sim := HESimulation.new(SEED, Callable(HEScenarioSeeds, "build_preset").bind("small_village"))
	for household_id in sim.get_household_ids(SID):
		var h: HEHousehold = sim.households[household_id]
		if h.employer_business_id != -1 and not _treasury(sim, h.employer_business_id):
			h.employer_business_id = -1
	sim._ensure_administrator(SID)
	sim._ensure_warehouse_staff(SID)
	for business_id in sim.businesses:
		var b: HEBusiness = sim.businesses[business_id]
		if b.kind != HEBusiness.Kind.GOVERNMENT and b.kind != HEBusiness.Kind.WAREHOUSE:
			b.capacity = 0
	return sim

## Pins what `business_id` pays today and has paid (its pay record).
func _pay(sim: HESimulation, business_id: int, wage: float) -> void:
	sim.wages._wage_paid_cache[business_id] = {"day": sim.day, "wage": wage}
	sim.wages._pay_record_cache[business_id] = {"day": sim.day, "pay": wage}

func _workers(sim: HESimulation, business_id: int) -> int:
	return sim._business_employed_worker_count(business_id)

func _treasury(sim: HESimulation, business_id: int) -> bool:
	var kind: int = (sim.businesses[business_id] as HEBusiness).kind
	return kind == HEBusiness.Kind.GOVERNMENT or kind == HEBusiness.Kind.WAREHOUSE

## Households with workers that are free for a check to place.
func _worker_households(sim: HESimulation) -> Array[int]:
	var out: Array[int] = []
	for household_id in sim.get_household_ids(SID):
		var h: HEHousehold = sim.households[household_id]
		if h.worker_capacity() > 0 and h.employer_business_id == -1:
			out.append(household_id)
	out.sort()
	return out

## Puts `household_ids` to work at `business_id`, long enough ago to move.
func _employ(sim: HESimulation, business_id: int, household_ids: Array) -> void:
	for household_id in household_ids:
		var h: HEHousehold = sim.households[household_id]
		h.employer_business_id = business_id
		h.employed_since_day = sim.day - HESimulation.JOB_SWITCH_MIN_TENURE_DAYS

func _check_best_offer_hired_first() -> void:
	print("\n=== The unemployed go to the best-paying opening, not the lowest business ID ===")
	var sim := _fresh()
	(sim.businesses[FARM] as HEBusiness).capacity = 6
	(sim.businesses[WOODLOT] as HEBusiness).capacity = 1000
	_pay(sim, FARM, 0.01)
	_pay(sim, WOODLOT, 100.0)
	sim._reconcile_employment()
	print("  Farm %d workers, Woodlot %d" % [_workers(sim, FARM), _workers(sim, WOODLOT)])
	_assert(_workers(sim, WOODLOT) > 0 and _workers(sim, FARM) == 0, "The better-paid Woodlot should take the whole pool before the lower-ID Farm")

func _check_tie_goes_to_least_filled() -> void:
	print("\n=== At the same wage, the least-filled opening hires first ===")
	var sim := _fresh()
	var ids := _worker_households(sim)
	_employ(sim, FARM, [ids[0]])
	_employ(sim, WOODLOT, [ids[1]])
	var farm: HEBusiness = sim.businesses[FARM]
	farm.capacity = _workers(sim, FARM) + 1
	(sim.businesses[WOODLOT] as HEBusiness).capacity = 1000
	_pay(sim, FARM, 1.0)
	_pay(sim, WOODLOT, 1.0)
	var farm_before := _workers(sim, FARM)
	sim._reconcile_employment()
	print("  Farm %d -> %d workers (nearly full), Woodlot %d" % [farm_before, _workers(sim, FARM), _workers(sim, WOODLOT)])
	_assert(_workers(sim, FARM) == farm_before, "The nearly full Farm should wait while the emptier Woodlot is hiring at the same wage")
	_assert(_workers(sim, WOODLOT) > 1, "The emptier Woodlot should take the pool")

## Everyone works at the Farm except one household at the Woodlot, which wants
## far more workers; returns the sim and the Farm's lowest-ID household.
func _switch_setup(woodlot_wage: float, tenure_ok: bool) -> Array:
	var sim := _fresh()
	var ids := _worker_households(sim)
	_employ(sim, WOODLOT, [ids[0]])
	_employ(sim, FARM, ids.slice(1))
	if not tenure_ok:
		for household_id in ids:
			(sim.households[household_id] as HEHousehold).employed_since_day = sim.day
	(sim.businesses[FARM] as HEBusiness).capacity = 1000
	(sim.businesses[WOODLOT] as HEBusiness).capacity = 1000
	_pay(sim, FARM, 1.0)
	_pay(sim, WOODLOT, woodlot_wage)
	return [sim, ids[1]]

func _check_switch_for_better_pay() -> void:
	print("\n=== An employed household leaves for clearly better pay, a few at a time ===")
	var setup := _switch_setup(2.0, true)
	var sim: HESimulation = setup[0]
	var farm_anchor: int = setup[1]
	var woodlot_before := _workers(sim, WOODLOT)
	var treasury_households: Dictionary = {}
	for household_id in sim.get_household_ids(SID):
		var employer: int = (sim.households[household_id] as HEHousehold).employer_business_id
		if employer != -1 and _treasury(sim, employer):
			treasury_households[household_id] = employer
			# Long in post, so only the rule that they are never drawn keeps them.
			(sim.households[household_id] as HEHousehold).employed_since_day = sim.day - HESimulation.JOB_SWITCH_MIN_TENURE_DAYS
	sim._reconcile_employment()
	var gained := _workers(sim, WOODLOT) - woodlot_before
	var moves := 0
	for event in sim.get_business_employment_events(WOODLOT, "job", 100):
		if event.get("from_business_id", -1) == FARM:
			moves += 1
	print("  Woodlot gained %d workers in %d moves from the Farm" % [gained, moves])
	_assert(gained > 0 and moves > 0, "A Woodlot paying double should draw Farm workers")
	_assert(gained <= HESimulation.CAPACITY_STEP_MAX_WORKERS + 3, "Switching should stop near CAPACITY_STEP_MAX_WORKERS per pass (gained %d)" % gained)
	_assert((sim.households[farm_anchor] as HEHousehold).employer_business_id == FARM, "The Farm should keep its lowest-ID household")
	for household_id in treasury_households:
		_assert((sim.households[household_id] as HEHousehold).employer_business_id == treasury_households[household_id], "Government and warehouse crews are never drawn away")

func _check_no_switch_without_premium() -> void:
	print("\n=== A small raise does not move anyone ===")
	var setup := _switch_setup(1.0 + HESimulation.JOB_SWITCH_PREMIUM * 0.5, true)
	var sim: HESimulation = setup[0]
	var before := _workers(sim, WOODLOT)
	sim._reconcile_employment()
	_assert(_workers(sim, WOODLOT) == before, "Less than JOB_SWITCH_PREMIUM more pay should not draw a worker (%d -> %d)" % [before, _workers(sim, WOODLOT)])

func _check_no_switch_before_tenure() -> void:
	print("\n=== A household just hired stays put ===")
	var setup := _switch_setup(2.0, false)
	var sim: HESimulation = setup[0]
	var before := _workers(sim, WOODLOT)
	sim._reconcile_employment()
	_assert(_workers(sim, WOODLOT) == before, "No household should move before JOB_SWITCH_MIN_TENURE_DAYS (%d -> %d)" % [before, _workers(sim, WOODLOT)])

func _check_entrant_offers_going_rate() -> void:
	print("\n=== A business hiring from an empty crew offers the going rate and keeps it ===")
	var sim := _fresh()
	var ids := _worker_households(sim)
	# Everyone but one household works at the Farm, which pays well and is full.
	_employ(sim, FARM, ids.slice(0, ids.size() - 1))
	var farm: HEBusiness = sim.businesses[FARM]
	farm.capacity = _workers(sim, FARM)
	_pay(sim, FARM, 3.0)
	var sheep: HEBusiness = sim.businesses[HEScenarioSeeds.SHEEP_FARM_BUSINESS_ID]
	sheep.capacity = 2
	var going := sim.wages.going_rate(SID)
	_assert(absf(going - 3.0) < 0.0001, "The going rate should be what the Farm's workers are paid (%.2f)" % going)
	_assert(sim.wages.offered_wage(sheep, 0, going) >= going - 0.0001, "An empty crew should offer at least the going rate")
	sim._reconcile_employment()
	print("  Sheep Farm %d workers, entry wage %.2f until day %d, paying %.2f" % [_workers(sim, sheep.id), sheep.entry_wage, sheep.entry_wage_until_day, sim.wages.wage_paid_per_worker(sheep)])
	_assert(_workers(sim, sheep.id) > 0, "The last unemployed household should take the Sheep Farm's opening")
	_assert(absf(sheep.entry_wage - 3.0) < 0.0001 and sheep.entry_wage_until_day > sim.day, "The first hire should lock in the going rate as the entry wage")
	_assert(sim.wages.wage_paid_per_worker(sheep) >= 3.0 - 0.0001, "The entrant should pay its entry wage")
