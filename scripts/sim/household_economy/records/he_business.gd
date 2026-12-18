class_name HEBusiness
extends "res://scripts/sim/household_economy/records/he_building.gd"

## A city-owned productive site -- a "Farm" or "Woodlot" building, not
## something any household owns. It hires households (as whole units, never
## splitting one household's workers across two employers) up to `capacity`,
## produces its one recipe output with however many workers it currently
## has, sells that output on the market into its own inventory/balance, and
## pays its employees a wage drawn from what it actually sold. `capacity` is
## a TARGET employee-slot count that self-tunes weekly based on whether the
## wage it can afford beats what a worker needs to live on -- see
## he_simulation.gd's _evaluate_business_capacity/_reconcile_employment.
## `max_capacity` is a hard land/facility ceiling that tuning can never
## exceed, mirroring the pooled model's target_labor.
##
## Kind.TRADER (the "Trader" business) is the odd one out: it has no
## recipe and produces nothing. Instead it draws down whichever PRODUCTION
## business's stock has grown past a comfortable reserve, converting it to
## money at a deliberately low price -- see he_simulation.gd's _run_trade.
## It uses the same hiring and wage rules, but its capacity decision uses a
## longer revenue window and review interval to span supplier harvests.
##
## Kind.HERD (a "Cattle Ranch" or "Sheep Farm") is a second odd one out, in
## the opposite direction from Kind.TRADER: it has no recipe and no fields.
## It instead carries a live `herd_size` that grows and thins on its own
## each HERD_EVAL_INTERVAL_DAYS, grazing a shared, settlement-wide land pool
## rather than being fed purchased grain (that's a possible future
## mechanic, not this one -- see he_simulation.gd's HERD_EVAL_INTERVAL_DAYS
## doc comment), and sells off excess head straight into its own inventory
## once herd_size crosses a cull target. `species` distinguishes CATTLE
## from SHEEP, which differ in reproduction rate, land use, and mortality --
## see he_simulation.gd's HERD_* constants. Sheep additionally throw off a
## small WOOL trickle from live herd size every interval, independent of
## culling. WOOL is an ordinary local household good (see he_simulation.gd's
## SUBSISTENCE_COMMODITIES and _business_selling) sold through the same
## local market Farm/Woodlot use; the culled animal itself (herd_commodity())
## has no local buyer and is Trader-export-only at a flat reference price
## (see he_simulation.gd's HERD_EXPORT_PRICE and _run_trade's herd export
## pass). It DOES hire and pay wages like any other business -- `growth_days`
## is set to HERD_EVAL_INTERVAL_DAYS (see he_scenario_seeds.gd) purely so it
## gets the same cycle-aware treatment (has_long_cycle(), revenue smoothed over its own cycle rather than a flat week) a
## field-model business gets, even though it has no `fields` of its own --
## see has_long_cycle() and he_simulation.gd's _evaluate_business_capacity.
##
## A PRODUCTION business with `processes_livestock` set (the Butcher) is a
## fourth shape: its recipe has outputs only (MEAT and LEATHER), and its
## input is whichever live CATTLE/SHEEP the settlement's ranches hold. It
## buys culled head from the ranches locally -- a better price than the
## Trader's discounted export -- and turns them into goods, limited by labor
## (see he_simulation.gd's BUTCHERY_* constants, _run_livestock_purchasing
## and _run_butchery). It is staffed by individual workers and self-tunes
## its capacity like any other PRODUCTION business.
##
## A PRODUCTION business's `recipe.inputs` (e.g. the Bloomery: wood +
## iron ore -> iron) are bought business-to-business and retained in its
## inventory until production consumes them. An input nothing local
## produces is supplied by the settlement's Trader, importing it from
## outside the settlement; see he_simulation.gd's _run_input_purchasing.
##
## Kind.GOVERNMENT (the settlement's "Government") is a fourth odd one out:
## no recipe, no stock, no sales. Its `balance` is the town treasury, filled
## by the sales tax every domestic transaction remits to it (see
## he_simulation.gd's _collect_sales_tax) and drained only by wages. It does
## not self-tune: its permanent administrator household is assigned by the
## scenario seed (and re-assigned if that household ever leaves the
## workforce), and it never goes into debt to pay anyone -- an empty
## treasury means a rationed wage, not an overdraft. `builder_slots` is the
## (not yet modeled) number of builder jobs it will fund; see its comment.

## Kind.WAREHOUSE (the "Government Warehouse") is a fifth odd one out, built by
## the town government rather than a player-funded business: no recipe, no
## sales, no self-tuning, and no cash of its own: its `balance` stays 0 and its
## wages AND purchases come out of the settlement's treasury (the same goes
## for any future government building). It holds an `inventory` that the
## player manages through `warehouse_orders` (standing buy-up-to / sell-down-to
## orders against the local market and Trader, see he_simulation.gd's
## _run_warehouse_orders), to be spent on construction projects later.
## TODO(warehouse-capacity): the inventory has no storage limit (only the
## per-order target and the daily trade cap bound it) and goods never spoil.
## Give each good a size/weight per unit and the building a capacity, so a
## warehouse fills up and buying has to be selective; an upgrade could raise
## it. Likely to matter once there can be more than one (see the unique-
## building TODO on HESimulation.build_government_building).

## Kind.WATER (a "Well" or "River Intake") is a sixth odd one out, built by the
## town government like the Warehouse: no recipe, no workers, no sales, no cash
## and no self-tuning. It serves `water_capacity` people with safe drinking
## water and costs only upkeep: once a year the government's own staff service it
## with timber from the Government Warehouse (he_simulation.gd's
## _run_water_maintenance). A source that goes unserviced falls into disrepair
## and serves nobody until the timber is found.

const Recipe = preload("res://scripts/sim/records/recipe.gd")
const Commodity = preload("res://scripts/sim/records/commodity.gd")
const HEField = preload("res://scripts/sim/household_economy/records/he_field.gd")

const WAGE_ROLLING_WINDOW_DAYS := 7
## The seeded Woodlot's four stands harvest roughly 45 days apart. A Trader
## can see no export revenue in a one-week window even while its trade is
## profitable over a supplier's harvest cycle.
const TRADER_REVENUE_WINDOW_DAYS := 45

## Independent of WAGE_ROLLING_WINDOW_DAYS -- this backs the dashboard's
## cash-trend sparkline (see he_simulation.gd's get_business_reports()),
## which reads better over a longer stretch than the weekly self-tuning
## signal needs.
const BALANCE_HISTORY_WINDOW_DAYS := 730

## Goods flows tracked for the detail panel's charts. PRODUCED/CONSUMED are
## what the production step actually made and used up; SOLD/BOUGHT are what
## left or entered this business's storage (to households, other businesses
## or the Trader) -- availability to the market, not output.
const FLOW_PRODUCED := "produced"
const FLOW_CONSUMED := "consumed"
const FLOW_SOLD := "sold"
const FLOW_BOUGHT := "bought"
const ALL_FLOWS := [FLOW_PRODUCED, FLOW_CONSUMED, FLOW_SOLD, FLOW_BOUGHT]
## Not a flow but a level: each day's closing stock of the recipe's output
## goods. Net of the flows above, it is what the Output inventory chart
## shows (produced - sold, plus any other movement out of storage).
const LEVEL_STOCK := "stock"
## Everything recorded into the rolling history and reported per business.
const ALL_SERIES := [FLOW_PRODUCED, FLOW_CONSUMED, FLOW_SOLD, FLOW_BOUGHT, LEVEL_STOCK]

enum Kind { PRODUCTION, TRADER, HERD, GOVERNMENT, WAREHOUSE, PORT, WATER }
enum Species { CATTLE, SHEEP }

## id, settlement_id, name and type_key come from HEBuilding.
var kind: Kind
var recipe: Recipe # null for Kind.TRADER and Kind.HERD
var max_capacity: int
var capacity: int
## Capacity self-tuning never lays this business below this many employee
## slots. 0 (the default) lets any business shut down; the Butcher keeps a
## skeleton crew because its work arrives in lumps (a ranch's cull), so a
## business tuned to zero between culls would miss the next one entirely.
var min_capacity: int = 0

var inventory: Dictionary[Commodity.Type, float] = {}
var balance: float = 0.0

## Kind.PRODUCTION only: recipe inputs that are really an HENeed rather than a
## fixed feedstock, recipe input commodity -> HENeed.Id. The recipe quantity
## is read in the need's units (a furnace's TIMBER input is heat), so any
## satisfier of that need may fill it -- see he_simulation.gd's
## _run_input_purchasing and _run_production. A business whose input must stay
## that exact good (a charcoal burner's timber is raw material) leaves it empty.
var need_inputs: Dictionary[Commodity.Type, int] = {}

## Kind.PRODUCTION only: this business converts live CATTLE/SHEEP bought from
## local ranches into its recipe outputs (the Butcher) instead of drawing on
## recipe.inputs. See he_simulation.gd's _run_livestock_purchasing.
var processes_livestock: bool = false

## Entry wage (see HEWages.offered_wage / start_entry_wage): a business that
## hires into an empty crew offers the settlement's going rate and pays at least
## `entry_wage` until `entry_wage_until_day`, when its own pay record exists.
var entry_wage: float = 0.0
var entry_wage_until_day: int = -1

## Industrial tools (see docs/tools-industrial-demand-plan.md). A business that
## uses tools wants `tools_per_worker` of them on hand per employed worker and
## wears out `tool_wear_per_worker_day` of them per worker-day. Tools sit in its
## ordinary inventory (TOOLS), and the share of its crew they cover sets its
## productivity -- never below TOOL_PRODUCTIVITY_FLOOR, so a tool-starved
## business is poorer, not stopped. 0 = does not use tools. Inert unless the
## simulation turns industrial tools on and a seller of tools exists in the
## town (HESimulation._tool_productivity).
var tools_per_worker: float = 0.0
var tool_wear_per_worker_day: float = 0.0
const TOOL_PRODUCTIVITY_FLOOR := 0.6

func uses_tools() -> bool:
	return tools_per_worker > 0.0

## Share of `employed` workers the held tools cover, 0..1 (1 when it needs none).
func tool_coverage(employed: int) -> float:
	var needed := float(employed) * tools_per_worker
	if needed <= 0.0:
		return 1.0
	return clampf(stock(Commodity.Type.TOOLS) / needed, 0.0, 1.0)

## Output multiplier from tool coverage: TOOL_PRODUCTIVITY_FLOOR with none, 1.0
## with full coverage.
func tool_productivity(employed: int) -> float:
	return TOOL_PRODUCTIVITY_FLOOR + (1.0 - TOOL_PRODUCTIVITY_FLOOR) * tool_coverage(employed)

## Kind.HERD only -- meaningless for the other two kinds.
var species: Species = Species.CATTLE
var herd_size: float = 0.0
## Kind.HERD only, reporting: units of herd_commodity() moved from herd_size
## into inventory the last time _run_herds culled this business, keyed by
## commodity so a future consumer doesn't have to assume which one it was.
## Empty on any interval with nothing to cull.
var last_culled: Dictionary[Commodity.Type, float] = {}

## Kind.HERD only: the herd as of its last review, which is what a ranch's wage
## overdraft is secured against (HEWages._herd_collateral). 0 until the
## first review, when it is the starting herd.
var collateral_herd: float = 0.0
## Kind.HERD + Species.SHEEP only, reporting: wool added to inventory the
## last time _run_herds ran. Always 0 for cattle.
var last_wool_produced: float = 0.0
## Kind.HERD only, reporting: head slaughtered at home today via
## he_simulation.gd's _hardship_butcher_if_needed (their meat then sells
## locally) to cover a wage shortfall the ranch's own cash couldn't. 0.0 on
## any ordinary day.
var last_hardship_butchered: float = 0.0
## Kind.HERD only: this ranch's own recent births / culls / hardship butchering,
## oldest first, bounded by he_simulation.gd's HERD_EVENT_HISTORY_MAX. Kept
## per business (not just in the shared blotter) because the blotter's
## 200-entry ring fills with household chatter long before a ranch's rare
## events would age out of a per-business detail view.
var herd_events: Array[Dictionary] = []
## Kind.HERD only: worker-days of husbandry applied since the last review
## (employed workers added daily by he_simulation.gd's _run_production),
## consumed and reset by _run_herds -- the herd analogue of a field's
## labor_applied.
var care_worker_days: float = 0.0
## Kind.HERD only: the herd size this ranch culls back down to each review.
## Seeded from he_simulation.gd's default_cull_target (from the ranch's land) and then
## player-configurable through HESimulation.set_herd_cull_target(), which
## also re-derives max_capacity from it. 0.0 = "not set, use the species
## default" (any builder that doesn't seed one still works).
var cull_target: float = 0.0
## Kind.HERD only: also sell part of each review's net growth once past a
## breeding-stock floor, instead of holding everything until cull_target (see
## he_simulation.gd's HERD_BREEDING_STOCK_FLOOR). cull_target stays the cap.
var dynamic_cull: bool = true
## Kind.HERD only, reporting: the effective care (free-range baseline plus
## staffed share, 0..1) the last review applied to wool, mortality and
## reproduction. Starts at the baseline an unstaffed herd gets.
var last_care_fraction: float = 0.0
## Kind.HERD only, reporting: the season the last review closed (a
## HESimulation.Season, -1 before the first), and that review's winter fodder:
## grain the herd needed and grain it actually ate (both 0.0 outside winter).
var last_review_season: int = -1
var last_fodder_needed: float = 0.0
var last_fodder_eaten: float = 0.0

## Land-based PRODUCTION businesses (Farm, Woodlot) only -- see
## configure_land()/uses_field_model(). Zero/empty for Kind.TRADER and for
## any legacy PRODUCTION business that never had configure_land() called on
## it, which keeps producing instantly from `recipe` every tick exactly as
## before (see he_simulation.gd's _run_production).
var land_area_acres: float = 0.0
var fields: Array[HEField] = []
## Days in one full production cycle -- set by configure_land() for a
## field-model business, or directly for any other cyclical business that
## has no literal fields (currently just Kind.HERD, to HERD_EVAL_INTERVAL_
## DAYS -- see he_scenario_seeds.gd). 0 means "no cycle, instant output"
## (Trader, a legacy flat-rate PRODUCTION business). See has_long_cycle().
var growth_days: int = 0
var yield_per_area: float = 0.0
var labor_per_area_per_day: float = 0.0

## Yesterday's actual sales revenue for this business's output good --
## today's wage payment divides this by today's employed worker count (see
## he_simulation.gd._pay_wages), the same "use yesterday's settled number,
## not a live one" discipline the household market's same-day balance
## snapshot uses to avoid circularity.
var last_revenue: float = 0.0
var last_wages_paid: float = 0.0
var last_cash_change: float = 0.0

## How much of today's full reference-wage bill this business couldn't
## cover out of its own cash (balance is allowed to run generously negative
## before wages get rationed -- see he_simulation.gd's WAGE_NEGATIVE_
## BALANCE_FLOOR_DAYS and HEWages.pay_wages). 0.0 on a day it paid in full.
var last_wage_shortfall: float = 0.0

## Capacity self-tuning leaves this business alone until this day -- a newly
## created business earns nothing until its first harvest, so judging it on
## revenue before then would shrink its crew to zero. It can still fail on its
## credit limit during the grace period. -1 = no grace. Set by
## HESimulation.add_new_business.
var startup_grace_until_day: int = -1

## Days until this business's inputs or sales reach a steady flow, for a
## business with no growth cycle of its own: a charcoal burner is idle-poor
## until the Woodlot's next harvest supplies cheap timber. Startup cash and the
## startup grace period cover this long instead of the generic runway; 0 =
## derive from growth_days. See HEScenarioSeeds.startup_cash.
var startup_cycle_days: int = 0

## Rolling daily balance, oldest first, capped at BALANCE_HISTORY_WINDOW_
## DAYS -- purely a reporting aid (see balance_history()/record_balance_day()
## below), read by nothing that affects simulation outcomes.
var _balance_history: Array[float] = []

## Reporting only: today's goods movements through this business's own
## storage, {flow: {Commodity.Type: units}}, where flow is one of the FLOW_*
## constants below (PRODUCED is derived from last_output_produced instead).
## Reset every tick by he_simulation.gd's HEWages.pay_wages, filled by add_flow()
## from each place goods actually move, and folded into _flow_history by
## record_flow_day() at the end of the day.
var todays_flows: Dictionary = {}

## Reporting only: rolling daily history of each flow per commodity,
## {flow: {Commodity.Type: Array[float]}}, oldest first, each series capped at
## BALANCE_HISTORY_WINDOW_DAYS. Keyed by commodity so a multi-good recipe just
## adds series. Field-model businesses show lumpy PRODUCED spikes on harvest
## days, since last_output_produced is 0.0 on every other day.
var _flow_history: Dictionary = {}

## Rolling wage-per-worker history, oldest first, capped -- smooths the
## weekly expand/contract decision against single noisy day. See
## he_simulation.gd._evaluate_business_capacity.
var _wage_history: Array[float] = []

## Rolling sales-revenue-per-employed-worker-day history, oldest first,
## capped at rolling_window_days() -- THIS, not the wage (which is now
## simply set to the going reference wage every day, see HEWages.pay_wages), is
## what _evaluate_business_capacity compares against the reference wage to
## decide growth/shrink, per he_simulation.gd's doc comment there.
var _revenue_per_worker_history: Array[float] = []

## Kind.GOVERNMENT only: sales tax remitted to the treasury today / ever, for
## reporting -- see he_simulation.gd._collect_sales_tax.
var last_tax_collected: float = 0.0
var tax_collected_total: float = 0.0

## Kind.GOVERNMENT only: how many builder jobs the government should employ.
## TODO(builders): not modeled yet. Nothing hires into these slots and
## _reconcile_employment leaves a government's staffing alone; when builders
## land they should draw wages from the treasury like the administrator and
## spend labor on player-ordered construction (new businesses). Kept as a
## plain variable now so the UI and player actions have a stable name to bind.
var builder_slots: int = 0

## Kind.WATER only: people this source can supply, the timber its yearly
## servicing takes, the sim day it is next due (-1 = set when it opens), and
## whether it has missed a servicing (then it supplies nobody).
var water_capacity: int = 0
var water_upkeep_timber: float = 0.0
## Stone taken with the timber at each servicing (one for one).
var water_upkeep_stone: float = 0.0
var next_service_day: int = -1
var in_disrepair: bool = false

## Kind.WAREHOUSE only: the player's standing orders, {Commodity.Type:
## {"buy_up_to": float, "sell": bool, "keep": float}}. `buy_up_to` > 0 buys the
## good (local sellers, else the Trader's imports) until the warehouse holds
## that many; `sell` exports whatever is held above `keep` through the Trader.
## Both are paced by he_simulation.gd's WAREHOUSE_DAILY_TRADE_CAP.
var warehouse_orders: Dictionary = {}

var last_planned_units: float = 0.0
var last_actual_units: float = 0.0
var last_output_produced: Dictionary[Commodity.Type, float] = {}
var last_wage_per_worker: float = 0.0

## Kind.TRADER only: units of each commodity exported today, for reporting
## -- see he_simulation.gd._run_trade. Always empty for a PRODUCTION
## business.
var last_exported: Dictionary[Commodity.Type, float] = {}

## Kind.TRADER only: the share of each good's reference price this Trader bids
## for export, moved a step a day by he_simulation.gd's _adjust_trader_bids. A
## good not listed bids TRADER_STARTING_BID_FRACTION.
var bid_fraction: Dictionary[Commodity.Type, float] = {}

## Kind.TRADER only: units of each commodity imported (from outside the
## settlement, on behalf of a local buyer) today, for reporting -- see
## he_simulation.gd._run_input_purchasing. Always empty for a PRODUCTION
## business.
var last_imported: Dictionary[Commodity.Type, float] = {}

## PRODUCTION only: how much of this business's labor-implied planned
## output it actually got to make today, after recipe.inputs affordability/
## availability capped it -- 1.0 (the default) for a business with no
## inputs (Farm, Woodlot) or one that got everything it needed. Set by
## he_simulation.gd._run_input_purchasing, read by _run_production to scale
## planned_units down to last_actual_units. Every input is drawn down
## proportionally to this SAME ratio rather than each hitting its own
## independent cap, mirroring the field model's one-efficiency-number-
## covers-the-whole-harvest approach.
var last_input_fulfillment_ratio: float = 1.0

func _init(p_id: int, p_name: String, p_recipe: Recipe, p_max_capacity: int, p_initial_capacity: int, p_kind: Kind = Kind.PRODUCTION, p_settlement_id: int = 0, p_species: Species = Species.CATTLE, p_herd_size: float = 0.0) -> void:
	id = p_id
	settlement_id = p_settlement_id
	name = p_name
	recipe = p_recipe
	max_capacity = p_max_capacity
	capacity = p_initial_capacity
	kind = p_kind
	species = p_species
	herd_size = p_herd_size
	collateral_herd = p_herd_size

## The primary recipe output (Farm -> grain, Woodlot -> timber, Butcher ->
## meat). Most PRODUCTION businesses have exactly one; for a multi-output
## recipe use sells() to ask about the others. Never called on a Kind.TRADER
## or Kind.HERD business, neither of which has a recipe.
func output_commodity() -> Commodity.Type:
	return recipe.outputs.keys()[0]

## Whether this PRODUCTION business sells `commodity`. A multi-output recipe
## (the Butcher's meat and leather) sells every output; output_commodity() is
## only the primary one, used for single-good reporting.
func sells(commodity: Commodity.Type) -> bool:
	return kind == Kind.PRODUCTION and recipe != null and recipe.outputs.has(commodity)

## The commodity a live animal of `p_species` is held and traded as.
static func livestock_commodity(p_species: Species) -> Commodity.Type:
	return Commodity.Type.CATTLE if p_species == Species.CATTLE else Commodity.Type.SHEEP

## Kind.HERD only: which commodity this ranch's live herd converts into when
## culled (see he_simulation.gd's _run_herds). Sheep also produce WOOL, but
## that's a passive trickle from herd_size, not this herd's "primary" output,
## so it isn't returned here.
func herd_commodity() -> Commodity.Type:
	return livestock_commodity(species)

func stock(commodity: Commodity.Type) -> float:
	return inventory.get(commodity, 0.0)

func add_stock(commodity: Commodity.Type, amount: float) -> void:
	inventory[commodity] = stock(commodity) + amount

func consume(commodity: Commodity.Type, amount: float) -> float:
	var available := stock(commodity)
	var taken: float = min(available, amount)
	inventory[commodity] = available - taken
	return taken

## Called once per business per day by he_simulation.gd's
## _record_business_revenue_history() -- the existing once-a-day-per-
## business bookkeeping pass, not a new one of its own.
func record_balance_day() -> void:
	_balance_history.append(balance)
	if _balance_history.size() > BALANCE_HISTORY_WINDOW_DAYS:
		_balance_history.pop_front()

## Duplicated -- callers (see he_simulation.gd's get_business_reports()) may
## not mutate simulation state through a query result.
func balance_history() -> Array[float]:
	return _balance_history.duplicate()

func add_flow(flow: String, commodity: Commodity.Type, amount: float) -> void:
	var by_commodity: Dictionary = todays_flows.get_or_add(flow, {})
	by_commodity[commodity] = by_commodity.get(commodity, 0.0) + amount

func _todays_values(series_id: String) -> Dictionary:
	if series_id == FLOW_PRODUCED:
		return last_output_produced
	if series_id == LEVEL_STOCK:
		var levels := {}
		if recipe != null:
			for commodity in recipe.outputs.keys():
				levels[commodity] = stock(commodity)
		return levels
	return todays_flows.get(series_id, {})

## Called once per day alongside record_balance_day(). A commodity that has
## moved before keeps getting a 0.0 on idle days so every series stays aligned
## to the same calendar days.
func record_flow_day() -> void:
	for flow in ALL_SERIES:
		var today: Dictionary = _todays_values(flow)
		var history: Dictionary = _flow_history.get_or_add(flow, {})
		for commodity in today.keys():
			if not history.has(commodity):
				var backfill: Array[float] = []
				backfill.resize(_balance_history.size() - 1)
				backfill.fill(0.0)
				history[commodity] = backfill
		for commodity in history.keys():
			var series: Array = history[commodity]
			series.append(today.get(commodity, 0.0))
			if series.size() > BALANCE_HISTORY_WINDOW_DAYS:
				series.pop_front()

## Duplicated like balance_history(). Returns {Commodity.Type: Array[float]}
## for one flow (empty if that flow never moved anything).
func flow_history(flow: String) -> Dictionary:
	var out := {}
	var history: Dictionary = _flow_history.get(flow, {})
	for commodity in history.keys():
		out[commodity] = (history[commodity] as Array).duplicate()
	return out

## Operating ledger: every cash movement of the day under its own heading, kept
## apart from what the balance happens to do. Sales are gross (tax is its own
## line); a Trader's trade_margin is what it keeps between buying and selling.
## cash_profit = inflows - outflows and reconciles to the day's balance change
## (less one-off startup cash); stock_change_value is the value of goods
## accumulated or run down, at the day's closing prices, and is NOT in cash_profit.
const LEDGER_INFLOWS := ["sales_household", "sales_business", "sales_export", "sales_other", "trade_margin", "tax_income"]
const LEDGER_OUTFLOWS := ["input_local", "input_import", "wages", "taxes"]
const LEDGER_HISTORY_DAYS := 730

var ledger_today: Dictionary = {}
## Today's per-good physical movements, {group: {Commodity.Type: units}} with
## group "produced", "local" (sold to households or businesses in town) or
## "export" (sold to the Trader). Kept per good because a ranch or Butcher sells
## more than one, and a seller's forecast of local use is per good.
var ledger_goods_today: Dictionary = {}
## Stock held when the day opened, so close_ledger_day can value the change.
var ledger_open_stock: Dictionary = {}
var _ledger_history: Array[Dictionary] = []

func ledger_add(key: String, amount: float) -> void:
	ledger_today[key] = ledger_today.get(key, 0.0) + amount

func ledger_row_count() -> int:
	return _ledger_history.size()

func ledger_add_good(group: String, commodity: Commodity.Type, units: float) -> void:
	var by_good: Dictionary = ledger_goods_today.get_or_add(group, {})
	by_good[commodity] = by_good.get(commodity, 0.0) + units

func open_ledger_day() -> void:
	ledger_today = {}
	ledger_goods_today = {}
	ledger_open_stock = inventory.duplicate()

## Finalises today's row. `prices` values stock at the day's closing prices;
## `output_commodities` splits output stock from input stock. `units_*` are
## physical, for capacity decisions.
func close_ledger_day(prices: Dictionary, output_commodities: Array, units_sold: float, units_produced: float) -> void:
	var row: Dictionary = {}
	# What the day's production actually used up, at closing prices. Purchases
	# land in lumps while buffers fill; consumption is the running input cost.
	var consumed_value := 0.0
	for c in (todays_flows.get(FLOW_CONSUMED, {}) as Dictionary).keys():
		consumed_value += float(todays_flows[FLOW_CONSUMED][c]) * float(prices.get(c, 0.0))
	row["input_consumed_value"] = consumed_value
	var inflow := 0.0
	var outflow := 0.0
	for key in LEDGER_INFLOWS:
		row[key] = ledger_today.get(key, 0.0)
		inflow += row[key]
	for key in LEDGER_OUTFLOWS:
		row[key] = ledger_today.get(key, 0.0)
		outflow += row[key]
	row["injection"] = ledger_today.get("injection", 0.0)
	# Units buyers could pay for but the offer could not fill (from the day's
	# price signal): demand the sales figure cannot see when supply is binding.
	row["unmet_demand"] = ledger_today.get("unmet_demand", 0.0)
	# Units households wanted but could not pay for: need without purchasing
	# power, which a sales figure cannot see either.
	row["unfunded_demand"] = ledger_today.get("unfunded_demand", 0.0)
	row["cash_profit"] = inflow - outflow
	var output_value := 0.0
	var input_value := 0.0
	var change_value := 0.0
	var commodities := {}
	for c in inventory.keys():
		commodities[c] = true
	for c in ledger_open_stock.keys():
		commodities[c] = true
	for c in commodities.keys():
		var price: float = prices.get(c, 0.0)
		var held: float = stock(c)
		if output_commodities.has(c):
			output_value += held * price
		else:
			input_value += held * price
		change_value += (held - float(ledger_open_stock.get(c, 0.0))) * price
	row["output_stock_value"] = output_value
	row["input_stock_value"] = input_value
	row["stock_change_value"] = change_value
	row["units_sold"] = units_sold
	row["units_produced"] = units_produced
	row["employed"] = ledger_today.get("employed", 0.0)
	row["reference_wage"] = ledger_today.get("reference_wage", 0.0)
	row["balance"] = balance
	row["goods"] = ledger_goods_today.duplicate(true)
	_ledger_history.append(row)
	if _ledger_history.size() > LEDGER_HISTORY_DAYS:
		_ledger_history.pop_front()

## Newest last. Rows are copied so callers cannot change history.
func ledger_history(days: int = LEDGER_HISTORY_DAYS) -> Array:
	var start: int = maxi(0, _ledger_history.size() - days)
	var out: Array = []
	for i in range(start, _ledger_history.size()):
		out.append((_ledger_history[i] as Dictionary).duplicate())
	return out

## Average per day of one good's units in a group ("produced", "local",
## "export") over the last `days` rows (0.0 with no rows).
func ledger_good_average(group: String, commodity: Commodity.Type, days: int) -> float:
	var start: int = maxi(0, _ledger_history.size() - days)
	var n := _ledger_history.size() - start
	if n <= 0:
		return 0.0
	var total := 0.0
	for i in range(start, _ledger_history.size()):
		var goods: Dictionary = (_ledger_history[i] as Dictionary).get("goods", {})
		total += float((goods.get(group, {}) as Dictionary).get(commodity, 0.0))
	return total / n

## What this business paid per worker over its last `days` ledger rows, counting
## only days it had a crew: total wages over total worker-days. -1.0 when it had
## no crew in that stretch.
func ledger_pay_per_worker(days: int) -> float:
	var wages := 0.0
	var worker_days := 0.0
	for i in range(maxi(0, _ledger_history.size() - days), _ledger_history.size()):
		var row: Dictionary = _ledger_history[i]
		worker_days += float(row.get("employed", 0.0))
		wages += float(row.get("wages", 0.0))
	return wages / worker_days if worker_days > 0.0001 else -1.0

## Average of one ledger column over the last `days` rows (0.0 with no rows).
func ledger_average(key: String, days: int) -> float:
	var start: int = maxi(0, _ledger_history.size() - days)
	var n := _ledger_history.size() - start
	if n <= 0:
		return 0.0
	var total := 0.0
	for i in range(start, _ledger_history.size()):
		total += float((_ledger_history[i] as Dictionary).get(key, 0.0))
	return total / n

func record_wage_day(wage_per_worker: float) -> void:
	_wage_history.append(wage_per_worker)
	if _wage_history.size() > WAGE_ROLLING_WINDOW_DAYS:
		_wage_history.pop_front()

func rolling_average_wage() -> float:
	if _wage_history.is_empty():
		return 0.0
	var total := 0.0
	for w in _wage_history:
		total += w
	return total / _wage_history.size()

## Wires this PRODUCTION business up to the field/harvest model (see
## he_field.gd and he_simulation.gd's _run_field_growth) instead of the
## legacy instant-production-from-recipe path. Also RE-DERIVES max_capacity
## from the land itself (area * labor_per_area_per_day), overriding whatever
## flat number was passed to _init -- land, not an authored headcount, is
## the hard ceiling for a field-model business.
func configure_land(p_land_area_acres: float, p_fields: Array[HEField], p_growth_days: int, p_yield_per_area: float, p_labor_per_area_per_day: float) -> void:
	land_area_acres = p_land_area_acres
	fields = p_fields
	growth_days = p_growth_days
	yield_per_area = p_yield_per_area
	labor_per_area_per_day = p_labor_per_area_per_day
	max_capacity = int(p_land_area_acres * p_labor_per_area_per_day)

## True only for a business with literal HEField plots (Farm, Woodlot) --
## the one thing that specifically needs the field-growth production path
## (he_simulation.gd's _run_field_growth). For "does this business run on a
## multi-day cycle at all" (which also covers Kind.HERD), use
## has_long_cycle() instead.
func uses_field_model() -> bool:
	return not fields.is_empty()

## True for any business whose income arrives in a lump every growth_days
## rather than continuously -- field-model Farm/Woodlot AND Kind.HERD
## (which sets growth_days directly, with no fields of its own; see this
## class's doc comment). False for Trader and any legacy flat-rate
## PRODUCTION business, whose growth_days stays 0. This is the general
## predicate _evaluate_business_capacity/rolling_window_days should gate
## on -- uses_field_model() only where the code specifically needs actual
## HEField objects.
func has_long_cycle() -> bool:
	return growth_days > 0

## Smallest (fields - growth_days - days_growing) across every field --
## i.e. how many days until the NEXT field to mature is harvested and adds
## fresh stock. For a cyclical business with no literal fields (Kind.HERD),
## there's no per-field countdown to read, so this conservatively returns
## the FULL cycle length instead -- always at least as protective as the
## true countdown would be, never less. -1 for a business with no cycle at
## all (Trader, legacy).
func days_until_next_harvest() -> int:
	if not fields.is_empty():
		var min_days := growth_days
		for f in fields:
			min_days = mini(min_days, growth_days - f.days_growing)
		return min_days
	return growth_days if has_long_cycle() else -1

## rolling_average_wage()'s window is a flat 7 days regardless of business
## kind. rolling_average_revenue_per_worker() instead uses this business's
## own crop/herd cycle for any has_long_cycle() business (see
## he_simulation.gd's _evaluate_business_capacity doc comment for why a
## full cycle, not a fixed week, is the right smoothing window when income
## arrives in lumps at harvest rather than daily). Trader revenue is also
## harvest-driven; only legacy instant-output businesses use the wage window.
func rolling_window_days() -> int:
	if has_long_cycle():
		return growth_days
	if kind == Kind.TRADER:
		return TRADER_REVENUE_WINDOW_DAYS
	return WAGE_ROLLING_WINDOW_DAYS

func record_revenue_per_worker_day(value: float) -> void:
	_revenue_per_worker_history.append(value)
	var window := rolling_window_days()
	while _revenue_per_worker_history.size() > window:
		_revenue_per_worker_history.pop_front()

func rolling_average_revenue_per_worker() -> float:
	if _revenue_per_worker_history.is_empty():
		return 0.0
	var total := 0.0
	for v in _revenue_per_worker_history:
		total += v
	return total / _revenue_per_worker_history.size()
