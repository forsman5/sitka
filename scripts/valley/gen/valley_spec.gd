extends RefCounted

## The input to the valley generator: what kind of landscape, which rivers, which
## settlements. The seed only supplies detail inside this shape. JSON-able
## (`to_dict` / `from_dict`) so a spec plus a seed can be a reviewed, approved
## record. See docs/valley-generation-sketch.md.

const LANDSCAPES := ["river_valley", "coast", "island"]
const SIDES := ["", "north", "south", "east", "west"]
const KNOWN_ROLES := ["town", "port", "ore", "woodland", "pasture", "farm", "fishing"]
const MAX_TRIBUTARIES := 2
const MAX_ISLANDS := 3

var seed := 1
var landscape := "river_valley"
## A river crossing the landscape: valley floor, coast (ends at a river mouth),
## island (source in the hills, mouth on the shore).
var main_river := true
var tributaries := 1
## Island landscape only: how many separate islands (1-3).
var islands := 1
## Boat routes between harbours (and between islands). Sea landscapes only.
var sea_routes := true
## Scales hill and valley-wall height (1.0 = default).
var relief := 1.0
## Coast only: which side the sea is on; "" lets the seed choose.
var sea_side := ""
## [{role, count, optional}]. Optional roles are skipped silently when no site fits.
## An entry may also be hand placed: "at_m": [x, z] in baked metres from the map
## centre (+z is south), "name", and "harbour": true for a town that is its own port.
var settlements: Array = []
## Radius in metres of open grazing round the first town (0 = none): the bake
## tints it as pasture and keeps most trees off it.
var open_pasture_m := 0.0
## Coast only: rough fraction of the map that is sea (0 = let the seed choose).
var sea_share := 0.0
## Coast only: the main river widens into a fjord-like inlet this wide where it
## meets the coast and this far inland (0 = a plain river mouth).
var estuary_mouth_m := 0.0
var estuary_length_m := 0.0
## Hand-laid roads on top of the generated ones: {from, to, via}, with from/to
## settlement names and via a list of [x, z] metres from the map centre that the
## road passes through in order (e.g. either side of a wanted ford).
var roads: Array = []

static func preset(landscape_name: String, seed_value: int) -> RefCounted:
	var spec: RefCounted = load("res://scripts/valley/gen/valley_spec.gd").new()
	spec.seed = seed_value
	spec.landscape = landscape_name
	match landscape_name:
		"coast":
			spec.main_river = true
			spec.tributaries = 1
			spec.settlements = [_s("town"), _s("port"), _s("fishing", 2, true), _s("ore"), _s("pasture"), _s("woodland"), _s("farm", 1, true)]
		"island":
			spec.main_river = false
			spec.tributaries = 0
			spec.islands = 2
			spec.settlements = [_s("town"), _s("port"), _s("fishing", 2, true), _s("pasture"), _s("woodland"), _s("ore", 1, true)]
		_:
			spec.landscape = "river_valley"
			spec.main_river = true
			spec.tributaries = 1
			spec.settlements = [_s("town"), _s("port"), _s("ore"), _s("woodland"), _s("pasture"), _s("farm", 1, true)]
	return spec

static func _s(role: String, count := 1, optional := false) -> Dictionary:
	return {"role": role, "count": count, "optional": optional}

## Role list with repeats expanded, in spec order.
func roster() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for entry in settlements:
		for i in int(entry.get("count", 1)):
			var item := {"role": str(entry["role"]), "optional": bool(entry.get("optional", false))}
			for key in ["at_m", "name", "harbour"]:
				if entry.has(key):
					item[key] = entry[key]
			result.append(item)
	return result

func validate() -> PackedStringArray:
	var errors := PackedStringArray()
	if not LANDSCAPES.has(landscape):
		errors.append("Unknown landscape '%s'" % landscape)
	if tributaries < 0 or tributaries > MAX_TRIBUTARIES:
		errors.append("tributaries must be 0-%d" % MAX_TRIBUTARIES)
	if tributaries > 0 and not main_river:
		errors.append("tributaries need a main river")
	if landscape == "river_valley" and not main_river:
		errors.append("a river valley needs a main river")
	if islands < 1 or islands > MAX_ISLANDS:
		errors.append("islands must be 1-%d" % MAX_ISLANDS)
	if islands > 1 and landscape != "island":
		errors.append("islands above 1 need the island landscape")
	if relief < 0.3 or relief > 2.0:
		errors.append("relief must be 0.3-2.0")
	if sea_share != 0.0 and (sea_share < 0.1 or sea_share > 0.6):
		errors.append("sea_share must be 0 or 0.1-0.6")
	if estuary_mouth_m < 0.0 or estuary_length_m < 0.0 or estuary_mouth_m > 2000.0:
		errors.append("estuary_mouth_m must be 0-2000 and estuary_length_m not negative")
	var names := {}
	for entry in settlements:
		if entry is Dictionary and entry.has("name"):
			names[entry["name"]] = true
	for road in roads:
		if not road is Dictionary or not names.has(road.get("from")) or not names.has(road.get("to")) or road.get("from") == road.get("to"):
			errors.append("each road needs from and to naming two different settlements")
			continue
		var via: Variant = road.get("via", [])
		if not via is Array or not via.all(func(p: Variant) -> bool: return p is Array and p.size() == 2):
			errors.append("road via must be a list of [x, z] points")
	if not SIDES.has(sea_side):
		errors.append("sea_side must be one of north/south/east/west or empty")
	if settlements.is_empty():
		errors.append("settlements is empty")
	var total := 0
	for entry in settlements:
		if not entry is Dictionary or not KNOWN_ROLES.has(str(entry.get("role", ""))):
			errors.append("Unknown settlement role in %s" % [entry])
			continue
		total += int(entry.get("count", 1))
		if entry.has("at_m"):
			var at: Variant = entry["at_m"]
			if not at is Array or (at as Array).size() != 2 or int(entry.get("count", 1)) != 1:
				errors.append("at_m needs [x, z] on an entry with count 1: %s" % [entry])
	if total > 10:
		errors.append("at most 10 settlements (got %d)" % total)
	return errors

func to_dict() -> Dictionary:
	return {
		"seed": seed, "landscape": landscape, "main_river": main_river, "tributaries": tributaries,
		"islands": islands, "sea_routes": sea_routes,
		"relief": relief, "sea_side": sea_side, "settlements": settlements.duplicate(true),
		"open_pasture_m": open_pasture_m, "sea_share": sea_share,
		"estuary_mouth_m": estuary_mouth_m, "estuary_length_m": estuary_length_m, "roads": roads,
	}

func to_json() -> String:
	return JSON.stringify(to_dict(), "  ")

## Parses a saved spec. Returns {spec, errors}; spec is null when invalid.
static func from_json(text: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK:
		return {"spec": null, "errors": PackedStringArray(["Invalid JSON: %s (line %d)" % [json.get_error_message(), json.get_error_line()]])}
	if not json.data is Dictionary:
		return {"spec": null, "errors": PackedStringArray(["Not a JSON object"])}
	var spec: RefCounted = from_dict(json.data)
	var errors: PackedStringArray = spec.validate()
	return {"spec": spec if errors.is_empty() else null, "errors": errors}

static func from_dict(data: Dictionary) -> RefCounted:
	var spec: RefCounted = preset(str(data.get("landscape", "river_valley")), int(data.get("seed", 1)))
	spec.main_river = bool(data.get("main_river", spec.main_river))
	spec.tributaries = int(data.get("tributaries", spec.tributaries))
	spec.islands = int(data.get("islands", spec.islands))
	spec.sea_routes = bool(data.get("sea_routes", spec.sea_routes))
	spec.relief = float(data.get("relief", spec.relief))
	spec.sea_side = str(data.get("sea_side", spec.sea_side))
	spec.open_pasture_m = float(data.get("open_pasture_m", spec.open_pasture_m))
	spec.sea_share = float(data.get("sea_share", spec.sea_share))
	spec.estuary_mouth_m = float(data.get("estuary_mouth_m", spec.estuary_mouth_m))
	spec.estuary_length_m = float(data.get("estuary_length_m", spec.estuary_length_m))
	var given_roads: Variant = data.get("roads", [])
	if given_roads is Array:
		spec.roads = given_roads
	else:
		spec.roads = [given_roads]
	if data.has("settlements") and data["settlements"] is Array:
		spec.settlements = (data["settlements"] as Array).duplicate(true)
	return spec
