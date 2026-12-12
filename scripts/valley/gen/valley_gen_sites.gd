extends RefCounted

## Stages 1 and 3: take the roster from the spec, score candidate spots for each
## role, and grade a pad under each chosen site.

const Terrain = preload("res://scripts/valley/gen/valley_gen_terrain.gd")

## pad_m is the flat radius of the settlement in baked metres. grade is the much
## wider, gentler levelling done on the coarse layout grid (in layout units),
## which also sets how far apart settlements stay.
const ROLES := {
	"town": {"pad_m": 168.0, "grade": 28.0, "district": "fields", "accent": Color("d6b45c"), "text": "Market town, mixed farms, and the hall"},
	"port": {"pad_m": 132.0, "grade": 22.0, "district": "port", "accent": Color("739fc1"), "text": "Port, milling, and outside trade"},
	"ore": {"pad_m": 84.0, "grade": 14.0, "district": "ore", "accent": Color("a66a4a"), "text": "Ore bank and small bloomery"},
	"woodland": {"pad_m": 84.0, "grade": 14.0, "district": "woodland", "accent": Color("547a45"), "text": "Woodland for timber and charcoal"},
	"pasture": {"pad_m": 84.0, "grade": 14.0, "district": "pasture", "accent": Color("a7c884"), "text": "Upland pasture for sheep, cattle, and wool"},
	"farm": {"pad_m": 84.0, "grade": 14.0, "district": "fields", "accent": Color("c9b458"), "text": "Farming hamlet"},
	"fishing": {"pad_m": 72.0, "grade": 12.0, "district": "coast", "accent": Color("5fa8a0"), "text": "Fishing village on the water"},
}

## Scarce, constrained roles are placed first.
const ROLE_ORDER := ["town", "port", "ore", "woodland", "pasture", "fishing", "farm"]
const WATERSIDE := ["port", "fishing"]

const NAMES := ["Aldmere", "Brindle", "Corrow", "Dunholt", "Eastwick", "Fennick", "Garrow", "Hollin", "Ironby", "Kestle", "Linden", "Marrow", "Norbeck", "Oxley", "Penrith", "Quarn", "Rowan", "Stanmoor", "Thornby", "Ulvey", "Wyke", "Yarrow"]

const SITE_MARGIN := Vector2(30.0, 30.0)
const MIN_GAP := 14.0

## Returns {sites: Array[Dictionary], failures: PackedStringArray}. A site is
## {id, role, name, pos: Vector2, pad, grade, height, district, accent, text, waterfront}.
static func pick(terrain: Terrain, rng: RandomNumberGenerator, spec: RefCounted) -> Dictionary:
	var wanted: Array[Dictionary] = spec.roster()
	# Hand-placed entries go first so the searched ones keep clear of them.
	wanted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.has("at_m") != b.has("at_m"):
			return a.has("at_m")
		return ROLE_ORDER.find(a["role"]) < ROLE_ORDER.find(b["role"]))
	var names := NAMES.duplicate()
	for i in range(names.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var swap: String = names[i]
		names[i] = names[j]
		names[j] = swap

	var elevation := terrain.elevation_range()
	var candidates: Array[Vector2] = []
	var half := Terrain.SIZE * 0.5 - SITE_MARGIN
	for x in range(int(-half.x), int(half.x) + 1, 8):
		for z in range(int(-half.y), int(half.y) + 1, 8):
			candidates.append(Vector2(x + rng.randf_range(-2.0, 2.0), z + rng.randf_range(-2.0, 2.0)))

	var sites: Array[Dictionary] = []
	var failures := PackedStringArray()
	var focus := terrain.focus_point()
	for entry in wanted:
		var role: String = entry["role"]
		var spec_role: Dictionary = ROLES[role]
		var pad: float = spec_role["grade"]
		var best := Vector2.INF
		var best_score := -INF
		# With several islands, prefer one that has no settlement yet.
		var occupied := {}
		for s in sites:
			occupied[terrain.island_at(s["pos"])] = true
		if entry.has("at_m"):
			var at: Array = entry["at_m"]
			var spot := Vector2(float(at[0]), float(at[1])) / Terrain.METRES_PER_UNIT
			if not terrain.is_sea(spot.x, spot.y):
				best = spot
		for relaxed in ([] if entry.has("at_m") else [false, true]):
			for c in candidates:
				if not _clear_of(sites, c, pad):
					continue
				var score := _score(terrain, role, c, pad, elevation, focus, relaxed, rng)
				if terrain.islands.size() > 1 and not occupied.has(terrain.island_at(c)):
					score += 1.5
				if score > best_score:
					best_score = score
					best = c
			if best != Vector2.INF:
				break
		if best == Vector2.INF:
			if not entry["optional"]:
				failures.append("No site found for %s" % role)
			continue
		var site := {
			"id": sites.size() + 1,
			"role": role,
			"name": str(entry.get("name", names[sites.size()])),
			"pos": best,
			"pad": float(spec_role["pad_m"]) / Terrain.METRES_PER_UNIT,
			"grade": pad,
			# Keep shore pads clear of the sea surface.
			"height": maxf(terrain.land_height(best.x, best.y), 0.4) if terrain.has_sea else terrain.land_height(best.x, best.y),
			"district": spec_role["district"],
			"accent": spec_role["accent"],
			"text": spec_role["text"],
			"waterfront": null,
		}
		site["harbour"] = role == "port" or bool(entry.get("harbour", false))
		if site["harbour"]:
			site["waterfront"] = terrain.waterfront_for(best)
		sites.append(site)
	return {"sites": sites, "failures": failures}

static func _clear_of(sites: Array[Dictionary], c: Vector2, pad: float) -> bool:
	for s in sites:
		if c.distance_to(s["pos"]) < pad + float(s["grade"]) + MIN_GAP:
			return false
	return true

static func _score(terrain: Terrain, role: String, c: Vector2, pad: float, elevation: Vector2, focus: Vector2, relaxed: bool, rng: RandomNumberGenerator) -> float:
	var slope := terrain.slope_at(c.x, c.y, true)
	for k in 4:
		var a := float(k) * TAU / 4.0
		slope += terrain.slope_at(c.x + cos(a) * pad * 0.5, c.y + sin(a) * pad * 0.5, true)
	slope /= 5.0
	var loose := 1.5 if relaxed else 1.0
	var bank := terrain.bank_at(c.x, c.y)
	var trib_bank := terrain.tributary_bank(c)
	var sea := terrain.shore_at(c.x, c.y)
	var elev := (terrain.land_height(c.x, c.y) - elevation.x) / maxf(elevation.y - elevation.x, 0.001)
	var tx := terrain.downstream_t(c)
	var valley := terrain.landscape == "river_valley"
	# Small islands have no interior far from the water.
	var inland := 12.0 if terrain.landscape == "island" else 32.0
	var pasture_height := 0.12 if terrain.landscape == "island" else 0.4
	var jitter := rng.randf() * 0.3
	# Keep the whole pad out of the carved banks; waterside roles may sit on the water.
	var min_bank := pad * 0.8 + Terrain.BANK + 2.0
	if role in WATERSIDE:
		# Sea harbours sit on the shore. A river port keeps its baked pad just
		# clear of the channel.
		var metric_pad := float(ROLES[role]["pad_m"]) / Terrain.METRES_PER_UNIT
		min_bank = pad * 0.5 + 2.0 if terrain.has_sea else metric_pad + Terrain.BANK + 1.0
	elif terrain.landscape == "island":
		min_bank = pad * 0.5 + 4.0
	if bank < min_bank or trib_bank < min_bank:
		return -INF
	match role:
		"town":
			if slope > 0.22 * loose or bank > 60.0 * loose or elev > 0.6 * loose:
				return -INF
			var downstream := absf(tx - 0.5) * 3.0 if valley else 0.0
			return -slope * 6.0 - elev * 3.0 - downstream - c.length() / 150.0 - c.distance_to(focus) / 120.0 + jitter
		"port":
			if slope > 0.2 * loose:
				return -INF
			if terrain.has_sea:
				if sea > 40.0 * loose:
					return -INF
				return -slope * 6.0 - sea / 30.0 + jitter
			if tx < 0.7 / loose or bank > 40.0 * loose:
				return -INF
			return tx * 4.0 - slope * 6.0 - bank / 5.0 + jitter
		"fishing":
			var water := sea if terrain.has_sea else bank
			if slope > 0.2 * loose or water > 24.0 * loose:
				return -INF
			return -slope * 5.0 - water / 5.0 + jitter
		"pasture":
			if elev < pasture_height / loose or bank < inland / loose or slope > 0.3 * loose:
				return -INF
			return elev * 3.0 - absf(slope - 0.1) * 5.0 + jitter
		"woodland":
			var reference := trib_bank if trib_bank < INF else bank
			if reference > 70.0 * loose or elev > 0.85:
				return -INF
			return -absf(reference - 35.0) / 30.0 - slope * 3.0 + jitter
		"ore":
			if elev < 0.35 / loose or bank < (inland + 3.0) / loose or slope < 0.06 or slope > 0.32 * loose:
				return -INF
			return elev * 2.0 + slope * 3.0 + jitter
		"farm":
			if slope > 0.14 * loose or bank > 50.0 * loose:
				return -INF
			return -slope * 5.0 - bank / 40.0 - elev + jitter
	return -INF
