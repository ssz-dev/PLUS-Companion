local _, PDC = ...

local Safe, Gate, Store, Queue, Capture = PDC.Safe, PDC.Gate, PDC.Store, PDC.Queue, PDC.Capture

PDC.running = false -- the player has switched it on
PDC.blocked = nil   -- "combat" or "restricted": rests by itself
PDC.locked = nil    -- a reason why this client or this file cannot be used

function PDC.say(text)
	print("|cff7ab8ffPLUS|r " .. text)
end

function PDC.changed()
	PDC.Window.refresh()
	PDC.Companion.refreshCollector()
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
	return missing
end

local function lock(reason, ...)
	PDC.locked = reason
	PDC.lockText = PDC.text("lock_" .. reason, ...)
end

function PDC.expired()
	return PDC.remaining() <= 0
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

-- Events -------------------------------------------------------------------

local frame = CreateFrame("Frame")
local scanPlanned, lastScan, lateScan, recipesPlanned, endTimer
local epoch = 0

function PDC.pendingScan()
	return PDC.running and (scanPlanned or recipesPlanned or lateScan ~= nil)
end

function PDC.busy()
	return PDC.pendingScan() or Queue.size > 0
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
				local ok = pcall(Capture.recipes, event)
				if not ok then
					Queue.errors = Queue.errors + 1
					if Queue.errors >= PDC.LIMITS.errors then PDC.stop("errors") end
				end
			end
		end
		PDC.Companion.refreshCollector()
	end)
end

-- Windows are read at once, because their data is gone when they close. In
-- combat they are skipped and only counted.
local function whenFree(read, quiet)
	return function(event, ...)
		if PDC.collecting() then
			local ok = pcall(read, event, ...)
			if not ok then
				Queue.errors = Queue.errors + 1
				if Queue.errors >= PDC.LIMITS.errors then
					PDC.stop("errors")
				end
			end
		elseif not quiet then
			Capture.session.skipped = Capture.session.skipped + 1
		end
	end
end

local function resumeSoon()
	C_Timer.After(2, function()
		PDC.resume()
	end)
end

local HANDLERS = {
	PLAYER_REGEN_DISABLED = function()
		PDC.pause("combat")
	end,
	PLAYER_REGEN_ENABLED = resumeSoon,
	ADDON_RESTRICTION_STATE_CHANGED = function()
		local reason = Gate.reason()
		if reason then
			PDC.pause(reason)
		end
		resumeSoon()
	end,
	SPELLS_CHANGED = planScan,
	LEARNED_SPELL_IN_SKILL_LINE = planScan,
	TRAIT_CONFIG_UPDATED = planScan,
	SPELL_DATA_LOAD_RESULT = function(_, id)
		Queue.loaded("spell", Safe.id(id))
	end,
	SPELL_TEXT_UPDATE = function(_, id)
		Queue.loaded("spell", Safe.id(id))
	end,
	ITEM_DATA_LOAD_RESULT = function(_, id)
		Queue.loaded("item", Safe.id(id))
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
	LOOT_READY = whenFree(Capture.lootReady, true),
	LOOT_OPENED = whenFree(function(event, _, fromItem)
		Capture.lootOpened(event, fromItem)
	end),
	LOOT_CLOSED = function()
		Capture.lootClosed()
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
	PDC.changed()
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
		planRecipes("RESUME")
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
	PDC.running = true
	PDC.asked = false
	PDC.blocked = Gate.reason()
	listen(true)
	if PlusDataCollectorDB.hover then
		Capture.enableHover()
	end
	lastScan = nil
	endTimer = C_Timer.NewTimer(PDC.remaining() + 1, function()
		PDC.stop("time")
	end)
	planScan("START")
	planRecipes("START")
	PDC.interrupted = false
	PDC.changed()
	return true
end

function PDC.start()
	if PDC.locked then
		PDC.say(PDC.lockText)
		return
	end
	if PDC.running then
		PDC.say(PDC.text("already"))
		return
	end
	local db = PlusDataCollectorDB
	if not (db and db.consent) and not PDC.asked then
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
	db.addon = PDC.VERSION
	db.consent = db.consent or { version = 1, t = Store.stamp() }
	db.run = { untilAt = now + PDC.LIMITS.runSeconds }
	if begin() then
		PDC.say(PDC.text("started", math.ceil(PDC.LIMITS.runSeconds / 3600)))
	else
		db.run = nil
	end
end

function PDC.stop(reason)
	if not PDC.running then
		PDC.say(PDC.text("idle"))
		return
	end
	PDC.interrupted = PDC.pendingScan() or Queue.size > 0 or Queue.dropped > 0 or Queue.errors > 0 or Capture.session.refused > 0
	epoch = epoch + 1
	scanPlanned, recipesPlanned, lateScan = nil, nil, nil
	PDC.running = false
	PDC.blocked = nil
	if endTimer then
		endTimer:Cancel()
		endTimer = nil
	end
	listen(false)
	Queue.reset()
	Capture.lootClosed()
	PlusDataCollectorDB.run = nil
	if PDC.interrupted then PDC.say(PDC.text("stopped_partial")) end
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
	PDC.asked = false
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
	local lines = PDC.Window.lines()
	for index = 1, 6 do
		PDC.say(lines[index])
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
		return
	end
	if db and db.run then
		if PDC.expired() then
			db.run = nil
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
end

frame:SetScript("OnEvent", function(_, event, ...)
	if event == "PLAYER_LOGIN" then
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
	elseif command == "clear" then
		PDC.clear(answer)
	else
		PDC.say(PDC.text("help"))
	end
end
