local _, PDC = ...

local Safe, Gate, Store, Queue, Capture = PDC.Safe, PDC.Gate, PDC.Store, PDC.Queue, PDC.Capture
local World, Reader, Auction, Backlog = PDC.World, PDC.Reader, PDC.Auction, PDC.Backlog

PDC.running = false -- the player has switched it on
PDC.off = {}        -- single sources that failed, until the next start
PDC.blocked = nil   -- "combat" or "restricted": rests by itself
PDC.locked = nil    -- a reason why this client or this file cannot be used

function PDC.say(text)
	print("|cff7ab8ffPLUS|r " .. text)
end

function PDC.changed()
	PDC.Window.refresh()
	if PDC.Companion then
		PDC.Companion.refreshCollector()
		if PDC.Companion.refreshLauncher then
			PDC.Companion.refreshLauncher()
		end
	end
end

-- Clear classification of the current Collector state for UI & minimap indicator.
function PDC.collectorMode()
	if PDC.locked then
		return "locked"
	elseif PDC.running and PDC.blocked then
		return PDC.blocked
	elseif PDC.running then
		return PDC.always() and "always" or "run"
	elseif PDC.always() and PlusDataCollectorDB and PlusDataCollectorDB.hold then
		return "hold"
	elseif PDC.agreed() then
		return "off_consented"
	end
	return "off"
end

-- Functions without which nothing may run. A missing one locks the addon.
local function missingApi()
	local missing = {}
	local function need(ok, name)
		if not ok then
			missing[#missing + 1] = name
		end
	end
	need(Safe.available(), "issecretvalue")
	need(Gate.available(), "C_RestrictedActions")
	need(type(C_Spell) == "table" and type(C_Spell.GetSpellInfo) == "function", "C_Spell")
	need(type(C_SpellBook) == "table" and type(C_SpellBook.GetSpellBookItemInfo) == "function", "C_SpellBook")
	need(type(C_TooltipInfo) == "table" and type(C_TooltipInfo.GetSpellByID) == "function", "C_TooltipInfo")
	need(type(C_Item) == "table" and type(C_Item.GetItemInfo) == "function", "C_Item")
	need(type(C_Traits) == "table" and type(C_Traits.GetNodeInfo) == "function", "C_Traits")
	need(type(C_Timer) == "table" and type(C_Timer.NewTicker) == "function", "C_Timer")
	need(type(GetTimePreciseSec) == "function", "GetTimePreciseSec")
	return missing
end

local function lock(reason, ...)
	PDC.locked = reason
	PDC.lockText = PDC.text("lock_" .. reason, ...)
end

-- Agreed to everything this version collects? An agreement given to 1.1.2 did
-- not name the auction house, trainers and vendors, so it is asked once more.
function PDC.agreed()
	local consent = PlusDataCollectorDB and PlusDataCollectorDB.consent
	local version = type(consent) == "table" and consent.version
	return type(version) == "number" and version >= PDC.CONSENT
end

-- The lasting switch: collect whenever this client plays, until it is taken back.
function PDC.always()
	return PDC.agreed() and type(PlusDataCollectorDB.always) == "table"
end

function PDC.expired()
	return not PDC.always() and PDC.remaining() <= 0
end

function PDC.remaining()
	local run = PlusDataCollectorDB and PlusDataCollectorDB.run
	local now = Safe.number(GetServerTime())
	local untilAt = run and Safe.number(run.untilAt)
	if not now or not untilAt then
		return 0
	end
	-- A date further away than one whole run is not trusted.
	return math.min(untilAt - now, PDC.LIMITS.runSeconds)
end

function PDC.collecting()
	return PDC.running and not PDC.blocked and not Gate.reason() and not PDC.expired()
end

-- Something went wrong. A single new source is switched off after three times
-- and the rest goes on. Without a source it counts for the whole run, but
-- mishaps hours apart do not add up over a long evening.
local faults, faultsSince = {}, nil
function PDC.fault(source)
	Queue.errors = Queue.errors + 1
	if source then
		faults[source] = (faults[source] or 0) + 1
		if faults[source] == 3 then
			PDC.off[source] = true
			PDC.say(PDC.text("source_off", PDC.text("source_" .. source)))
		end
		return
	end
	local now = GetTime()
	if not faultsSince or now - faultsSince > 600 then
		faultsSince, faults.run = now, 0
	end
	faults.run = faults.run + 1
	if faults.run >= PDC.LIMITS.errors then
		PDC.stop("errors")
	end
end

-- Events -------------------------------------------------------------------

local frame = CreateFrame("Frame")
local scanPlanned, lastScan, lateScan, recipesPlanned, resumePlanned, endTimer
local epoch = 0

function PDC.pendingScan()
	return PDC.running and (scanPlanned or recipesPlanned or lateScan ~= nil)
end

function PDC.busy()
	return PDC.pendingScan() or Queue.size > 0 or #Reader.jobs > 0 or Backlog.dirty
end

local function planScan(event)
	if scanPlanned then
		return
	end
	scanPlanned = true
	PDC.Companion.refreshCollector()
	local current = epoch
	local wait = lastScan and math.max(5, lastScan + 60 - GetTime()) or 5
	C_Timer.After(wait, function()
		if current ~= epoch then return end
		scanPlanned = false
		if PDC.collecting() then
			lastScan = GetTime()
			Capture.scan(event)
		else
			lateScan = event
		end
		PDC.Companion.refreshCollector()
	end)
end

local function planRecipes(event)
	if recipesPlanned then
		return
	end
	recipesPlanned = true
	PDC.Companion.refreshCollector()
	local current = epoch
	C_Timer.After(1, function()
		if current ~= epoch then return end
		recipesPlanned = false
		if PDC.collecting() then
			if type(C_TradeSkillUI) == "table" then
				if not pcall(Capture.recipes, event) then PDC.fault() end
			end
		end
		PDC.Companion.refreshCollector()
	end)
end

local function resumeSoon()
	if resumePlanned then
		return
	end
	resumePlanned = true
	local current = epoch
	C_Timer.After(2, function()
		if current ~= epoch then return end
		resumePlanned = false
		PDC.resume()
	end)
end

-- Windows are read at once, because their data is gone when they close. In
-- combat they are skipped and only counted.
local function whenFree(read, quiet, source)
	return function(event, ...)
		if source and PDC.off[source] then
			return
		end
		if PDC.running and PDC.blocked and not Gate.reason() then
			PDC.blocked = nil
			PDC.changed()
			resumeSoon()
		end
		if PDC.collecting() then
			if not pcall(read, event, ...) then
				PDC.fault(source)
			end
		elseif not quiet then
			Capture.session.skipped = Capture.session.skipped + 1
		end
	end
end

local HANDLERS = {
	PLAYER_REGEN_DISABLED = function()
		PDC.pause("combat")
	end,
	PLAYER_REGEN_ENABLED = function()
		if PDC.running then
			PDC.blocked = Gate.reason()
			PDC.changed()
			if not PDC.blocked then
				resumeSoon()
			end
		end
	end,
	ADDON_RESTRICTION_STATE_CHANGED = function()
		local reason = Gate.reason()
		if reason then
			PDC.pause(reason)
		elseif PDC.running then
			PDC.blocked = nil
			PDC.changed()
			resumeSoon()
		end
	end,
	SPELLS_CHANGED = planScan,
	LEARNED_SPELL_IN_SKILL_LINE = planScan,
	TRAIT_CONFIG_UPDATED = planScan,
	SPELL_DATA_LOAD_RESULT = function(_, id, success)
		if Safe.flag(success) ~= false then
			Queue.loaded("spell", Safe.id(id))
		end
	end,
	SPELL_TEXT_UPDATE = function(_, id)
		Queue.loaded("spell", Safe.id(id))
	end,
	ITEM_DATA_LOAD_RESULT = function(_, id, success)
		if Safe.flag(success) ~= false then
			Queue.loaded("item", Safe.id(id))
		end
	end,
	TRADE_SKILL_LIST_UPDATE = planRecipes,
	NEW_RECIPE_LEARNED = whenFree(function(event, id)
		id = Safe.id(id)
		if id and not Store.complete("recipe", id) then
			Capture.ignored[id] = nil
			Queue.add("recipe", id, { ev = event }, 3)
		end
	end),
	QUEST_DETAIL = whenFree(Capture.quest),
	QUEST_PROGRESS = whenFree(Capture.quest),
	QUEST_COMPLETE = whenFree(Capture.quest),
	LOOT_READY = function(event, ...)
		Capture.lootLive = true
		whenFree(Capture.lootReady, true)(event, ...)
	end,
	LOOT_OPENED = function(event, ...)
		Capture.lootLive = true
		whenFree(function(ev, _, fromItem)
			Capture.lootOpened(ev, fromItem)
		end)(event, ...)
	end,
	LOOT_CLOSED = function()
		Capture.lootClosed()
	end,
	PLAYER_INTERACTION_MANAGER_FRAME_SHOW = whenFree(World.interaction, true, "npc"),
	GOSSIP_SHOW = whenFree(World.gossip, true, "gossip"),
	QUEST_GREETING = whenFree(World.greeting, true, "gossip"),
	TRAINER_SHOW = whenFree(World.openTrainer, false, "trainer"),
	TRAINER_UPDATE = whenFree(World.openTrainer, true, "trainer"),
	TRAINER_SERVICE_INFO_NAME_UPDATE = whenFree(World.openTrainer, true, "trainer"),
	TRAINER_CLOSED = function()
		World.closed("trainer")
	end,
	MERCHANT_SHOW = whenFree(World.openVendor, false, "vendor"),
	MERCHANT_UPDATE = whenFree(World.openVendor, true, "vendor"),
	MERCHANT_CLOSED = function()
		World.closed("vendor")
	end,
	AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = whenFree(Auction.updated, true, "auction"),
	AUCTION_HOUSE_BROWSE_RESULTS_ADDED = whenFree(Auction.added, true, "auction"),
	REPLICATE_ITEM_LIST_UPDATE = whenFree(Auction.replicated, true, "scan"),
	AUCTION_HOUSE_SHOW = function()
		PDC.Companion.refreshCollector()
	end,
	AUCTION_HOUSE_CLOSED = function()
		PDC.Companion.refreshCollector()
	end,
	AUCTION_HOUSE_THROTTLED_SYSTEM_READY = function()
		PDC.Companion.refreshCollector()
	end,
}
PDC.HANDLERS = HANDLERS

local function listen(on)
	for event in pairs(HANDLERS) do
		if on and C_EventUtils.IsEventValid(event) then
			frame:RegisterEvent(event)
		elseif not on then
			frame:UnregisterEvent(event)
		end
	end
end

-- Switch -------------------------------------------------------------------

function PDC.pause(reason)
	if not PDC.running then
		return
	end
	PDC.blocked = reason
	Queue.sleep()
	Reader.sleep()
	PDC.changed()
end

-- Windows that were already open when collecting began or went on.
local function catchUp(event)
	if not PDC.collecting() then
		return
	end
	if not pcall(World.catchUp, event) then
		PDC.fault("npc")
	end
	if not pcall(Auction.catchUp, event) then
		PDC.fault("auction")
	end
	if Capture.lootLive and not Capture.window then
		pcall(Capture.lootCatchUp, event)
	end
	Backlog.begin()
end

function PDC.resume()
	if not PDC.running then
		return
	end
	PDC.blocked = Gate.reason()
	if not PDC.blocked then
		if PDC.expired() then
			PDC.stop("time")
			return
		end
		Queue.wake()
		Reader.wake()
		planRecipes("RESUME")
		catchUp("RESUME")
		if lateScan then
			local event = lateScan
			lateScan = nil
			planScan(event)
		end
	end
	PDC.changed()
end

local function begin()
	local ok, why = Store.open()
	if not ok then
		lock(why)
		PDC.say(PDC.lockText)
		return false
	end
	Capture.reset()
	Queue.reset()
	Reader.reset()
	World.reset()
	Auction.reset()
	Backlog.reset()
	PDC.off, faults, faultsSince = {}, {}, nil
	PlusDataCollectorDB.layout = PDC.LAYOUT
	PlusDataCollectorDB.addon = PDC.VERSION
	PDC.running = true
	PDC.asked = false
	PDC.blocked = Gate.reason()
	listen(true)
	if PlusDataCollectorDB.hover then
		Capture.enableHover()
	end
	lastScan = nil
	if not PDC.always() then
		endTimer = C_Timer.NewTimer(PDC.remaining() + 1, function()
			PDC.stop("time")
		end)
	end
	planScan("START")
	planRecipes("START")
	catchUp("START")
	PDC.interrupted = false
	PDC.changed()
	return true
end

-- "lasting" also turns on the lasting switch, once the notice is agreed to.
function PDC.start(lasting)
	if PDC.locked then
		PDC.say(PDC.lockText)
		return
	end
	if PDC.running then
		PDC.say(PDC.text("already"))
		return
	end
	local db = PlusDataCollectorDB
	if not PDC.agreed() and not PDC.asked then
		PDC.asked = true
		PDC.say(PDC.text("notice"))
		PDC.Window.show()
		return
	end
	local now = Safe.number(GetServerTime())
	if not now then
		PDC.say(PDC.text("lock_client"))
		return
	end
	if not db then
		Store.create()
		db = PlusDataCollectorDB
	end
	if not PDC.agreed() then
		db.consent = { version = PDC.CONSENT, t = Store.stamp() }
	end
	if lasting then
		db.always = { t = Store.stamp() }
	end
	db.hold = nil
	db.run = not PDC.always() and { untilAt = now + PDC.LIMITS.runSeconds } or nil
	if not begin() then
		db.run = nil
	elseif PDC.always() then
		PDC.say(PDC.text("started_always"))
	else
		PDC.say(PDC.text("started", math.ceil(PDC.LIMITS.runSeconds / 3600)))
	end
end

-- The lasting switch. Turning it on takes a notice and a second click, taking
-- it back takes one and ends collecting at once.
function PDC.toggleAlways()
	if PDC.locked then
		PDC.say(PDC.lockText)
	elseif PDC.always() then
		PlusDataCollectorDB.always, PlusDataCollectorDB.hold = nil, nil
		if PDC.running then
			PDC.stop("always")
		else
			PDC.say(PDC.text("stop_always"))
		end
	elseif not PDC.askedAlways then
		PDC.askedAlways = true
		PDC.say(PDC.text("notice_always"))
		PDC.Window.show()
	else
		PDC.askedAlways = nil
		PDC.asked = true -- the notice for the lasting switch contains the general one
		if PDC.running then
			PlusDataCollectorDB.always = { t = Store.stamp() }
			PlusDataCollectorDB.run = nil
			if endTimer then
				endTimer:Cancel()
				endTimer = nil
			end
			PDC.say(PDC.text("started_always"))
		else
			PDC.start(true)
		end
	end
	PDC.changed()
end

function PDC.stop(reason)
	if not PDC.running then
		PDC.say(PDC.text("idle"))
		return
	end
	PDC.interrupted = PDC.busy() or Queue.dropped > 0 or Queue.errors > 0 or Capture.session.refused > 0
	epoch = epoch + 1
	scanPlanned, recipesPlanned, lateScan, resumePlanned = nil, nil, nil, nil
	PDC.running = false
	PDC.blocked = nil
	if endTimer then
		endTimer:Cancel()
		endTimer = nil
	end
	listen(false)
	Queue.reset()
	Reader.reset()
	World.reset()
	Auction.reset()
	Backlog.reset()
	Capture.lootClosed()
	PlusDataCollectorDB.run = nil
	if PDC.interrupted then PDC.say(PDC.text("stopped_partial")) end
	if reason == "user" and PDC.always() then
		PlusDataCollectorDB.hold = true -- until the next login, not only until a reload
		reason = "hold"
	end
	PDC.say(PDC.text(reason == "user" and "stopped" or "stop_" .. reason))
	PDC.changed()
end

function PDC.hover()
	local db = PlusDataCollectorDB
	if PDC.locked or not (db and db.consent) then
		PDC.say(PDC.text("hover_first"))
		return
	end
	db.hover = not db.hover or nil
	if db.hover then
		Capture.enableHover()
	end
	PDC.say(PDC.text(db.hover and "hover_on" or "hover_off"))
end

function PDC.clear(answer)
	if answer ~= "ja" and answer ~= "yes" then
		PDC.say(PDC.text("clear_ask"))
		return
	end
	if PDC.running then
		PDC.stop("user")
	end
	PlusDataCollectorDB = nil
	Store.close()
	Store.bytes, Store.counts = 0, {}
	PDC.asked, PDC.askedAlways = false, nil
	if PDC.locked == "broken" or PDC.locked == "schema" or PDC.locked == "builds" then
		PDC.locked, PDC.lockText = nil, nil
	end
	PDC.say(PDC.text("cleared"))
	PDC.changed()
end

function PDC.status()
	if PDC.locked then
		PDC.say(PDC.lockText)
		return
	end
	for _, line in ipairs(PDC.Window.lines()) do
		if line == " " then
			break -- the open names only stand in the window
		end
		PDC.say(line)
	end
	PDC.Window.show()
end

-- Start of the session -------------------------------------------------------

local function login()
	local missing = missingApi()
	if #missing > 0 then
		lock("api", table.concat(missing, ", "))
	else
		local ok, reason = Store.identify()
		if ok then
			ok, reason = Store.check(PlusDataCollectorDB)
		end
		if not ok then
			lock(reason)
		end
	end
	local db = PlusDataCollectorDB
	if PDC.locked then
		if type(db) == "table" then
			PDC.say(PDC.lockText)
		end
		PDC.changed()
		return
	end
	if PDC.always() then
		-- Whether this is a login or a reload is only known one event later.
		Store.open(true)
		frame:RegisterEvent("PLAYER_ENTERING_WORLD")
	elseif db and db.run and not PDC.agreed() then
		db.run = nil
		Store.open(true)
		PDC.say(PDC.text("agree_again"))
	elseif db and db.run then
		if PDC.expired() then
			db.run = nil
			Store.open(true)
			PDC.say(PDC.text("stop_time"))
		elseif begin() then
			PDC.say(PDC.text("resumed"))
		end
	elseif db then
		Store.open(true)
	end
	if db and Store.interface ~= PDC.TESTED_INTERFACE then
		PDC.say(PDC.text("interface", Store.interface, PDC.TESTED_INTERFACE))
	end
	PDC.changed()
end

-- A stop holds across a reload and ends with the next login.
local function enter(initial)
	if Safe.flag(initial) then
		PlusDataCollectorDB.hold = nil
	end
	if not PDC.running and PDC.always() and not PlusDataCollectorDB.hold and begin() then
		PDC.say(PDC.text("resumed_always"))
	end
end

frame:SetScript("OnEvent", function(_, event, ...)
	if event == "PLAYER_ENTERING_WORLD" then
		frame:UnregisterEvent("PLAYER_ENTERING_WORLD")
		enter((...))
	elseif event == "PLAYER_LOGIN" then
		frame:UnregisterEvent("PLAYER_LOGIN")
		login()
	elseif PDC.running and HANDLERS[event] then
		HANDLERS[event](event, ...)
	end
end)
frame:RegisterEvent("PLAYER_LOGIN")

SLASH_PLUSCOLLECTOR1 = "/pluscollector"
SlashCmdList.PLUSCOLLECTOR = function(message)
	local command, answer = (message or ""):lower():match("^%s*(%S*)%s*(%S*)")
	if command == "start" then
		PDC.start()
	elseif command == "stop" then
		PDC.stop("user")
	elseif command == "status" then
		PDC.status()
	elseif command == "export" then
		PDC.Window.export(answer == "teil" or answer == "partial")
	elseif command == "hover" then
		PDC.hover()
	elseif command == "immer" or command == "always" then
		PDC.toggleAlways()
	elseif command == "clear" then
		PDC.clear(answer)
	else
		PDC.say(PDC.text("help"))
	end
end
