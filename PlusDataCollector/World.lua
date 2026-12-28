local _, PDC = ...

-- What the player meets while playing: characters spoken to, the offers of
-- trainers and vendors, and what a quest teaches. Only the window that is open
-- right now is read. No filter is changed, nothing is chosen, bought or learned.
local Safe, Store, Queue, Reader, Capture = PDC.Safe, PDC.Store, PDC.Queue, PDC.Reader, PDC.Capture
local LIMITS = PDC.LIMITS
local put = Safe.put

local World = { epoch = 0 }
PDC.World = World

function World.reset()
	World.epoch = World.epoch + 1
	World.trainer, World.vendor = nil, nil
	World.planned = {}
	World.last = nil -- one line for the window: what was read last
end
World.reset()

-- Which parts this client offers. A missing one is shown, never guessed.
function World.support()
	return {
		trainer = type(GetNumTrainerServices) == "function" and type(GetTrainerServiceInfo) == "function"
			and type(C_Trainer) == "table" and type(C_TooltipInfo) == "table"
			and type(C_TooltipInfo.GetTrainerService) == "function",
		vendor = type(GetMerchantNumItems) == "function" and type(GetMerchantItemID) == "function"
			and type(C_MerchantFrame) == "table" and type(C_MerchantFrame.GetItemInfo) == "function",
	}
end

-- Characters -----------------------------------------------------------------

-- Why somebody was spoken to. Everything else stays without a role.
local ROLES = {}
for role, names in pairs({
	talk = { "Gossip" }, quest = { "QuestGiver" }, vendor = { "Merchant", "Vendor" }, flight = { "TaxiNode" },
	trainer = { "Trainer" }, bank = { "Banker", "CharacterBanker", "AccountBanker" }, inn = { "Binder" },
	auction = { "Auctioneer", "BlackMarketAuctioneer" }, stable = { "StableMaster" }, battle = { "BattleMaster" },
	talents = { "TalentMaster", "SpecializationMaster" }, pettalents = { "PetUntrainer" }, spirit = { "SpiritHealer" },
	guild = { "Registrar", "PetitionVendor", "GuildTabardVendor" }, mail = { "MailInfo" },
}) do
	for _, name in ipairs(names) do
		local kind = type(Enum) == "table" and type(Enum.PlayerInteractionType) == "table" and Enum.PlayerInteractionType[name]
		if kind then
			ROLES[kind] = role
		end
	end
end

-- Adds public facts to the record of a character. Nothing known is overwritten.
-- Returns true if something was added.
function World.describe(record, kind, unit, role)
	local changed = false
	if role and not (record.roles and record.roles[role]) then
		record.roles = Capture.copy(record.roles)
		record.roles[role] = true
		changed = true
	end
	if kind ~= "npc" then
		return changed
	end
	local function add(key, value)
		if value ~= nil and record[key] == nil then
			record[key] = value
			changed = true
		end
	end
	if record.name == nil then
		local name = Safe.publicText((UnitName(unit)), LIMITS.name)
		add("name", name)
		if name and record.miss then
			record.miss.name = nil
			record.miss = next(record.miss) and record.miss or nil
		end
	end
	local level = Safe.number(UnitLevel(unit))
	if level and level >= 1 then -- below that the game shows a skull
		if not record.low or level < record.low then
			record.low, changed = level, true
		end
		if not record.high or level > record.high then
			record.high, changed = level, true
		end
	end
	add("rank", Safe.text(UnitClassification(unit), 40))
	add("type", Safe.text((UnitCreatureType(unit)), LIMITS.name))
	add("side", Safe.text((UnitFactionGroup(unit)), 40))
	return changed
end

function World.interaction(event, kind)
	kind = Safe.number(kind)
	local role = kind and ROLES[kind]
	if role then
		Capture.notePartner("npc", "world", event, role)
	end
	if role == "trainer" then
		World.openTrainer(event)
	elseif role == "vendor" then
		World.openVendor(event)
	end
end

-- A quest somebody offers in a conversation: ID, name and giver, even if the
-- player never opens it. What the quest window tells later is added to it.
local function offered(id, title, level, giver, why, event)
	if not id then
		return
	end
	local old = Store.get("quest", id)
	if old and (old.giver or not giver) then
		return
	end
	local record = old and Capture.copy(old) or Capture.begin("gossip", event)
	if not old then
		put(record, "name", Safe.publicText(title, LIMITS.name))
		put(record, "level", Safe.number(level))
	end
	put(record, "giver", giver, why)
	if giver and record.miss then
		record.miss.giver = nil
		record.miss = next(record.miss) and record.miss or nil
	end
	Capture.save("quest", id, record)
end

function World.gossip(event)
	local giver, why = Capture.notePartner("npc", "world", event, "talk")
	local quests = Safe.table(C_GossipInfo.GetAvailableQuests()) or {}
	for index = 1, 40 do
		local quest = Safe.table(quests[index])
		if not quest then
			break
		end
		offered(Safe.id(quest.questID), quest.title, quest.questLevel, giver, why, event)
	end
end

function World.greeting(event)
	local giver, why = Capture.notePartner("questnpc", "world", event, "quest")
	if not giver and why == "unavailable" then
		giver, why = Capture.notePartner("npc", "world", event, "quest")
	end
	for index = 1, math.min(Safe.number(GetNumAvailableQuests()) or 0, 40) do
		local _, _, _, _, id = GetAvailableQuestInfo(index)
		id = Safe.id(id)
		offered(id, GetAvailableTitle(index), id and C_QuestLog.GetQuestDifficultyLevel(id), giver, why, event)
	end
end

-- Offers ---------------------------------------------------------------------

local function same(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then
		return a == b
	end
	for key, value in pairs(a) do
		if not same(value, b[key]) then
			return false
		end
	end
	for key in pairs(b) do
		if a[key] == nil then
			return false
		end
	end
	return true
end

-- One record per spell or item with everybody seen offering it, so the same
-- list of ten trainers is stored once. The number behind a character is the
-- highest price seen there: a reputation discount only ever lowers it.
-- -1 stands for a price that could not be read.
function World.offer(kind, id, source, event, by, price, facts)
	local old = Store.get(kind, id)
	local record = old and Capture.copy(old) or Capture.begin(source, event)
	-- The legacy goods record has a single shared stack, not a per-vendor pair.
	-- Once a known bundle changes, the aggregated price is not comparable.
	if kind == "goods" and old and old.stack ~= facts.stack then
		record.varies = true
	end
	for key, value in pairs(facts) do
		if key == "pays" and record.pays and not same(record.pays, value) then
			record.varies = true -- another vendor wants something else for it
		else
			record[key] = value
		end
	end
	local from, count = {}, 0
	for name, seen in pairs(record.from or {}) do
		from[name] = seen
		count = count + 1
	end
	if from[by] or count < LIMITS.sellers then
		from[by] = math.max(from[by] or -1, price or -1)
	else
		record.more = true
	end
	record.from = from
	if old and same(old, record) then
		return true
	end
	return Capture.save(kind, id, record)
end

-- The windows send their events in bursts. One reading a moment later is enough.
local function plan(name, read)
	if World.planned[name] then
		return
	end
	World.planned[name] = true
	local epoch = World.epoch
	C_Timer.After(0.2, function()
		if epoch ~= World.epoch then
			return
		end
		World.planned[name] = nil
		if PDC.collecting() and not pcall(read) then
			PDC.fault(name)
		end
	end)
end

-- Notes on the character how much of its list was read. An earlier, more
-- complete reading stays.
local function coverage(by, key, result)
	local kind, id = strsplit(":", by)
	if not id then
		return
	end
	id = tonumber(id)
	local record = Capture.copy(Store.get(kind, id))
	if record.src and not (record[key] and record[key].read > result.read) and not same(record[key], result) then
		record[key] = result
		Capture.save(kind, id, record)
	end
end

-- Reads one list. "open" describes it, "entry" reads one line of it.
local function read(name, window, source, total, entry)
	local by, why = Capture.notePartner("npc", source, window.event, source)
	if why == "private" then
		return -- somebody's pet or another player
	end
	by = by or "unknown" -- the offers count, even if the game hides who makes them
	window.by, window.total, window.index, window.read, window.open = by, total, 0, 0, 0
	window.busy = true
	Reader.start(name, function()
		if World[name] ~= window then
			return false -- closed in the meantime
		end
		local now = window.count()
		if now ~= window.total then
			window.busy = false
			window.again = (window.again or 0) + 1
			if now and now > 0 and window.again <= LIMITS.restarts then
				plan(name, window.start)
			end
			return false
		end
		window.index = window.index + 1
		if window.index <= math.min(window.total, LIMITS.offers) then
			if entry(window, window.index) then
				window.read = window.read + 1
			else
				window.open = window.open + 1
			end
			return true
		end
		window.busy, window.done = false, true
		local result = { total = window.total, read = window.read, filter = window.filter or nil }
		coverage(by, source == "trainer" and "teach" or "sell", result)
		World.last = { key = "last_" .. name .. (window.filter and "_filter" or ""), read = window.read, total = window.total }
		if PDC.Companion and PDC.Companion.notifyMarket then
			PDC.Companion.notifyMarket()
		end
		return false
	end, true)
end

-- An event of the window. A finished list is only read again if it changed, if
-- something was missing or if a filter hides a part, and not endlessly.
local function opened(name, event, count, start)
	if PDC.off[name] then
		return
	end
	local window = World[name]
	if not window then
		window = { event = event, count = count, start = start, looks = 0 }
		World[name] = window
	elseif window.busy or World.planned[name] then
		return
	elseif window.done and window.open == 0 and not window.filter and window.total == count() then
		return
	end
	window.looks = window.looks + 1
	if window.looks <= 20 then
		plan(name, start)
	end
end

function World.closed(name)
	World[name] = nil
	Reader.cancel(name)
end

-- Trainers -------------------------------------------------------------------

local function services()
	return Safe.number(GetNumTrainerServices())
end

-- The list follows the filter of the window. It is only looked at.
local function trainerFiltered()
	for _, name in ipairs({ "available", "unavailable", "used" }) do
		local on = Safe.value(GetTrainerServiceTypeFilter(name))
		if not on then
			return true
		end
	end
	return false
end

local function service(window, index)
	local name, state, _, level, sub, group = GetTrainerServiceInfo(index)
	local data = Safe.table(C_TooltipInfo.GetTrainerService(index))
	local id = data and Safe.id(data.id)
	local kind = data and Safe.number(data.type)
	name = Safe.text(name, LIMITS.name)
	if not id or not name or kind ~= Enum.TooltipDataType.Spell and kind ~= Enum.TooltipDataType.Item then
		return false
	end
	local facts = { name = name, sub = Safe.text(sub, LIMITS.name), group = Safe.text(group, LIMITS.name),
		level = Safe.number(level) }
	-- The third value, whether the character has it, is not taken.
	local skill, rank = GetTrainerServiceSkillReq(index)
	facts.skill, facts.skillRank = Safe.text(skill, LIMITS.name), Safe.number(rank)
	if not facts.skill then
		facts.skillRank = nil
	end
	local needs = {}
	for position = 1, math.min(Safe.number(GetTrainerServiceNumAbilityReq(index)) or 0, 5) do
		needs[#needs + 1] = Safe.text((GetTrainerServiceAbilityReq(index, position)), LIMITS.name)
	end
	facts.needs = needs[1] and needs or nil
	local price, profession = GetTrainerServiceCost(index)
	price = Safe.number(price)
	facts.profession = Safe.flag(profession) or nil
	-- For something already learned the window shows no price, so none is claimed.
	if Safe.text(state, 40) == "used" then
		price = nil
	end
	if window.points then
		facts.pay = "points"
	end
	local spell = kind == Enum.TooltipDataType.Spell
	if not World.offer(spell and "lesson" or "craft", id, "trainer", window.event, window.by, price, facts) then
		return false
	end
	if spell then
		Capture.wantSpell(id, "trainer", window.event, name)
	else
		Capture.wantItem(id, "trainer", window.event)
	end
	return true
end

local function startTrainer()
	local window, total = World.trainer, services()
	if window and total and total > 0 then
		window.points = Safe.number(C_Trainer.GetTrainerType()) == Enum.TrainerType.Pet
		window.filter = trainerFiltered()
		read("trainer", window, "trainer", total, service)
	end
end

function World.openTrainer(event)
	if World.support().trainer then
		opened("trainer", event, services, startTrainer)
	end
end

-- Vendors --------------------------------------------------------------------

local function wares()
	return Safe.number(GetMerchantNumItems())
end

-- What a vendor takes besides money: items or a currency, by ID.
local function payments(index)
	local result = {}
	for position = 1, 5 do
		local _, amount, link = GetMerchantItemCostItem(index, position)
		link = Safe.text(link)
		if link then
			local currency = Safe.id(tonumber(link:match("|Hcurrency:(%d+)")))
			local item = not currency and Safe.id((C_Item.GetItemInfoInstant(link))) or nil
			result[#result + 1] = { item = item, currency = currency, count = Safe.number(amount) }
			Capture.wantItem(item, "vendor", "MERCHANT_SHOW")
		end
	end
	return result[1] and result or nil
end

local function ware(window, index)
	local id = Safe.id(GetMerchantItemID(index))
	local info = Safe.table(C_MerchantFrame.GetItemInfo(index))
	if not id or not info then
		return false
	end
	-- Whether this character may use or buy it is not taken.
	local stock = Safe.number(info.numAvailable)
	local facts = { stack = Safe.number(info.stackCount), limited = stock and stock >= 0 or nil }
	if Safe.flag(info.hasExtendedCost) then
		facts.pays = payments(index)
	end
	if not World.offer("goods", id, "vendor", window.event, window.by, Safe.number(info.price), facts) then
		return false
	end
	Capture.wantItem(id, "vendor", window.event)
	return true
end

local function startVendor()
	local window, total = World.vendor, wares()
	if window and total and total > 0 then
		local filter = Safe.number(GetMerchantFilter())
		window.filter = filter == nil or filter ~= LE_LOOT_FILTER_ALL
		read("vendor", window, "vendor", total, ware)
	end
end

function World.openVendor(event)
	if World.support().vendor then
		opened("vendor", event, wares, startVendor)
	end
end

-- Quests ---------------------------------------------------------------------

-- Spells a quest teaches and currencies it gives. Both lists may be missing.
function World.questRewards(record, quest, event)
	if type(C_QuestInfoSystem) ~= "table" then
		return
	end
	local spells = Safe.table(C_QuestInfoSystem.GetQuestRewardSpells(quest)) or {}
	for index = 1, 10 do
		local id = Safe.id(spells[index])
		if not id then
			break
		end
		local info = Safe.table(C_QuestInfoSystem.GetQuestRewardSpellInfo(quest, id))
		if info and (Safe.flag(info.isSpellLearned) or Safe.flag(info.isTradeskill)) then
			World.offer("lesson", id, "quest", event, "quest:" .. quest, 0, { name = Safe.text(info.name, LIMITS.name) })
			Capture.wantSpell(id, "quest", event)
		end
	end
	local currencies, result = Safe.table(C_QuestInfoSystem.GetQuestRewardCurrencies(quest)) or {}, {}
	for index = 1, 10 do
		local currency = Safe.table(currencies[index])
		local id = currency and Safe.id(currency.currencyID)
		if not id then
			break
		end
		result[index] = { id = id, count = Safe.number(currency.baseRewardAmount) or 0 }
	end
	if result[1] then
		record.currencies = result
	end
end

-- Names of all classes and of the own professions. The rank stays unread.
local function basics(event)
	local function note(kind, id, name, file)
		if id and name and not Store.get(kind, id) then
			local record = Capture.begin("client", event)
			record.name, record.file = name, file
			Capture.save(kind, id, record)
		end
	end
	if type(C_CreatureInfo) == "table" then
		for id = 1, 20 do
			local class = Safe.table(C_CreatureInfo.GetClassInfo(id))
			if class then
				note("class", Safe.id(class.classID), Safe.text(class.className, LIMITS.name), Safe.text(class.classFile, 40))
			end
		end
	end
	if type(GetProfessions) == "function" then
		local slots = { GetProfessions() }
		for position = 1, 10 do
			local index = Safe.id(slots[position])
			if index then
				local name, _, _, _, _, _, line = GetProfessionInfo(index)
				note("profession", Safe.id(line), Safe.text(name, LIMITS.name))
			end
		end
	end
end

Queue.handlers.basics = function(job)
	if not PDC.off.basics and not pcall(basics, job.data.ev) then
		PDC.fault("basics")
	end
end

-- Start or end of combat with a window already open: its event is long gone.
function World.catchUp(event)
	local manager = C_PlayerInteractionManager
	if type(manager) ~= "table" then
		return
	end
	if Safe.flag(manager.IsInteractingWithNpcOfType(Enum.PlayerInteractionType.Trainer)) then
		World.interaction(event, Enum.PlayerInteractionType.Trainer)
	elseif Safe.flag(manager.IsInteractingWithNpcOfType(Enum.PlayerInteractionType.Merchant))
		or (Enum.PlayerInteractionType.Vendor and Safe.flag(manager.IsInteractingWithNpcOfType(Enum.PlayerInteractionType.Vendor))) then
		World.interaction(event, Enum.PlayerInteractionType.Merchant)
	elseif Safe.flag(manager.IsInteractingWithNpcOfType(Enum.PlayerInteractionType.QuestGiver)) then
		local giver = Capture.notePartner("questnpc", "world", event, "quest")
		if not giver then
			Capture.notePartner("npc", "world", event, "quest")
		end
		if (Safe.number(GetNumAvailableQuests()) or 0) > 0 then
			World.greeting(event)
		end
		if Capture.questCatchUp then
			Capture.questCatchUp(event)
		end
	elseif Safe.flag(manager.IsInteractingWithNpcOfType(Enum.PlayerInteractionType.Gossip)) then
		World.gossip(event)
	end
end

-- Read-only lookup of a locally observed unlimited-stock copper vendor offer.
-- Excludes limited-stock, barter/currency, changed/unknown bundles and
-- legacy multi-vendor prices without a price-to-bundle binding.
function World.supplyPrice(itemId)
	if not itemId or not Store.shelf then
		return nil
	end
	local record = Store.get("goods", itemId)
	if not record or record.limited or record.pays or record.varies or record.more
		or type(record.from) ~= "table" or type(record.stack) ~= "number"
		or record.stack < 1 or record.stack ~= math.floor(record.stack) then
		return nil
	end
	local best
	for vendor, price in pairs(record.from) do
		if best ~= nil or vendor == "unknown" or type(price) ~= "number" or price <= 0 then
			return nil
		end
		best = price
	end
	if not best then
		return nil
	end
	return best, record.stack
end

-- Read-only lookup of locally observed unlearned cooking trainer offers (if any
-- exist in SavedVariables). Never queries the game and never modifies storage.
function World.cookingOffers(skillName, skillNow, knownIds, knownNames)
	if not skillName or not skillNow or not Store.shelf then
		return 0, nil
	end
	local nowCount, nextRank = 0, nil
	for _, kind in ipairs({ "lesson", "craft" }) do
		for id, record in pairs(Store.shelf[kind] or {}) do
			if record.skill == skillName then
				local alreadyKnown = (kind == "lesson" and knownIds and knownIds[id])
					or (record.name and knownNames and knownNames[record.name])
				if not alreadyKnown then
					local rank = record.skillRank or 0
					if rank <= skillNow then
						nowCount = nowCount + 1
					elseif not nextRank or rank < nextRank then
						nextRank = rank
					end
				end
			end
		end
	end
	return nowCount, nextRank
end
