local _, PDC = ...

local Safe, Store, Queue = PDC.Safe, PDC.Store, PDC.Queue
local LIMITS = PDC.LIMITS
local put = Safe.put

local Capture = {}
PDC.Capture = Capture

-- Forgotten at every start: corpse IDs only prevent double counting.
function Capture.reset()
	Capture.corpses = {}
	Capture.corpseRing = {}
	Capture.corpseCount = 0
	Capture.window = nil
	Capture.lootLive = false
	Capture.ignored = {}
	Capture.refsChecked = {}
	Capture.session = { saved = 0, refused = 0, secret = 0, skipped = 0, fresh = {} }
end
Capture.reset()

local function begin(source, event)
	return { src = source, ev = event, t = Store.stamp() }
end

local function save(kind, id, record)
	for _, why in pairs(record.miss or {}) do
		if why == "secret" then
			Capture.session.secret = Capture.session.secret + 1
		end
	end
	local ok, why = Store.put(kind, id, record)
	if ok then
		Capture.session.saved = Capture.session.saved + 1
		if why then
			Capture.session.fresh[kind] = (Capture.session.fresh[kind] or 0) + 1
			PDC.Backlog.news(kind)
		end
	elseif why == "full" then
		PDC.stop("full")
	else
		Capture.session.refused = Capture.session.refused + 1
	end
	return ok
end

local function copy(record)
	local result = {}
	for key, value in pairs(record or {}) do
		result[key] = value
	end
	if record and record.miss then
		result.miss = {}
		for key, value in pairs(record.miss) do
			result.miss[key] = value
		end
	end
	return result
end
Capture.begin, Capture.save, Capture.copy = begin, save, copy

local function wantSpell(id, source, event, name, line)
	if id and not Store.complete("spell", id) then
		Queue.add("spell", id, { src = source, ev = event, line = line }, PDC.Wanted.rank(name, line))
	end
end

local function wantItem(id, source, event)
	if id and not Store.complete("item", id) then
		Queue.add("item", id, { src = source, ev = event }, 3)
	end
end
Capture.wantSpell, Capture.wantItem = wantSpell, wantItem

-- Tooltip ------------------------------------------------------------------

-- Lines about other people or about one owner are left out.
local function droppedLine(kind)
	local types = Enum.TooltipDataLineType
	return kind == types.UnitName or kind == types.UnitThreat or kind == types.UnitOwner
		or kind == types.QuestPlayer or kind == types.AuraCaster or kind == types.TradeTimeRemaining
end

-- Reads tooltip data by ID. No tooltip window is opened, hooked or changed.
local function tooltipLines(data, why, id)
	local tooltip
	tooltip, why = Safe.table(data)
	if not tooltip then
		return nil, why
	end
	if Safe.id(tooltip.id) ~= id then
		return nil, "other-id"
	end
	local lines
	lines, why = Safe.table(tooltip.lines)
	if not lines then
		return nil, why
	end
	local result = {}
	for index = 1, LIMITS.lines do
		local line, lineWhy = Safe.table(lines[index])
		if not line then
			if lineWhy == "secret" then
				return nil, "secret"
			end
			break
		end
		local kind = Safe.number(line.type)
		if kind and not droppedLine(kind) then
			local left, leftWhy = Safe.text(line.leftText)
			local right, rightWhy = Safe.text(line.rightText)
			if leftWhy == "secret" or rightWhy == "secret" then
				return nil, "secret"
			end
			if left or right then
				result[#result + 1] = { k = kind, l = left, r = right }
			end
		end
	end
	if #result == 0 then
		return nil, "unavailable"
	end
	return result
end

-- Spells -------------------------------------------------------------------

local function spellCost(id)
	local costs, why = Safe.table(C_Spell.GetSpellPowerCost(id))
	if not costs then
		return nil, why
	end
	local result = {}
	for index = 1, 5 do
		local cost = Safe.table(costs[index])
		if not cost then
			break
		end
		local entry = {}
		put(entry, "type", Safe.number(cost.type))
		put(entry, "cost", Safe.number(cost.cost))
		put(entry, "percent", Safe.number(cost.costPercent))
		result[#result + 1] = entry
	end
	if #result == 0 then
		return nil, "unavailable"
	end
	return result
end

Queue.handlers.spell = function(job)
	local id = job.id
	if Store.complete("spell", id) then
		return
	end
	local cached = Safe.flag(C_Spell.IsSpellDataCached(id))
	if not cached and not job.last then
		if Queue.mayRequest() then
			C_Spell.RequestLoadSpellData(id)
		end
		return "wait"
	end
	local record = begin(job.data.src, job.data.ev)
	record.line = job.data.line
	local info, why = Safe.table(C_Spell.GetSpellInfo(id))
	if info then
		put(record, "name", Safe.text(info.name, LIMITS.name))
		put(record, "icon", Safe.id(info.iconID))
		put(record, "castMs", Safe.number(info.castTime))
		put(record, "minRange", Safe.number(info.minRange))
		put(record, "maxRange", Safe.number(info.maxRange))
	else
		put(record, "name", nil, why)
	end
	if not record.name and record.miss.name ~= "secret" then
		if not job.last then
			return "wait"
		end
		put(record, "name", nil, "not-loaded")
	end
	put(record, "sub", Safe.text(C_Spell.GetSpellSubtext(id), LIMITS.name))
	put(record, "desc", Safe.text(C_Spell.GetSpellDescription(id)))
	put(record, "level", Safe.number(C_Spell.GetSpellLevelLearned(id)))
	put(record, "passive", Safe.flag(C_Spell.IsSpellPassive(id)))
	put(record, "cost", spellCost(id))
	put(record, "lines", tooltipLines(C_TooltipInfo.GetSpellByID(id), nil, id))
	if not cached and record.miss and record.miss.desc == "unavailable" then
		record.miss.desc = "not-loaded"
	end
	save("spell", id, record)
end

-- Only the player's own spell book, one tab per step. No search over ID ranges.
Queue.handlers.book = function(job)
	local line = Safe.table(C_SpellBook.GetSpellBookSkillLineInfo(job.id))
	if not line or Safe.flag(line.isGuild) ~= false or Safe.flag(line.shouldHide) ~= false then
		return
	end
	local name = Safe.text(line.name, LIMITS.name)
	local first, count = Safe.number(line.itemIndexOffset), Safe.number(line.numSpellBookItems)
	if not first or not count then
		return
	end
	for slot = first + 1, math.min(first + count, LIMITS.slots) do
		local entry = Safe.table(C_SpellBook.GetSpellBookItemInfo(slot, Enum.SpellBookSpellBank.Player))
		local kind = entry and Safe.number(entry.itemType)
		if kind == Enum.SpellBookItemType.Spell or kind == Enum.SpellBookItemType.FutureSpell then
			wantSpell(Safe.id(entry.spellID), "spellbook", job.data.ev, Safe.text(entry.name, LIMITS.name), name)
		end
	end
end

-- Talents ------------------------------------------------------------------

-- The chosen ranks and the name of the build belong to the character and are
-- neither read into a record nor stored.
local function talentConfig()
	local group = Safe.id(C_SpecializationInfo.GetActiveSpecGroup())
	local config = group and Safe.id(C_SpecializationInfo.GetCombatConfigIDForSpecGroup(group))
	local info = config and Safe.table(C_Traits.GetConfigInfo(config))
	if not info or Safe.number(info.type) ~= Enum.TraitConfigType.CamelotCombat then
		return nil
	end
	return config, Safe.table(info.treeIDs)
end

Queue.handlers.trees = function(job)
	local config, trees = talentConfig()
	if not trees then
		return
	end
	for index = 1, 10 do
		local tree = Safe.id(trees[index])
		if not tree then
			break
		end
		local groups = {}
		local displays = Safe.table(C_Traits.GetGroupDisplayInfoByTreeID(tree)) or {}
		for position = 1, 10 do
			local display = Safe.table(displays[position])
			local group = display and Safe.id(display.groupID)
			if not group then
				break
			end
			groups[group] = {
				name = Safe.text(display.displayName, LIMITS.name),
				line = Safe.id(display.skillLineID),
				order = Safe.number(display.orderIndex),
			}
		end
		local nodes = Safe.table(C_Traits.GetTreeNodes(tree)) or {}
		for position = 1, LIMITS.nodes do
			local node = Safe.id(nodes[position])
			if not node then
				break
			end
			if not Store.complete("talent", node) then
				Queue.add("talent", node, { ev = job.data.ev, config = config, tree = tree, groups = groups }, 2)
			end
		end
	end
end

local function talentGates(config, conditions)
	local result = {}
	for index = 1, 10 do
		local id = Safe.id(conditions[index])
		if not id then
			break
		end
		local info = Safe.table(C_Traits.GetConditionInfo(config, id))
		if info then
			local gate = { level = Safe.number(info.playerLevel), spent = Safe.number(info.spentAmountRequired) }
			if gate.level or gate.spent then
				result[#result + 1] = gate
			end
		end
	end
	return result
end

local function talentEntry(config, id, job, treeName)
	local info, why = Safe.table(C_Traits.GetEntryInfo(config, id))
	if not info then
		return nil, why
	end
	local entry = { id = id }
	put(entry, "max", Safe.number(info.maxRanks))
	local definition = Safe.id(info.definitionID)
	local details = definition and Safe.table(C_Traits.GetDefinitionInfo(definition)) or {}
	entry.spell = Safe.id(details.spellID)
	local name, nameWhy = Safe.text(details.overrideName, LIMITS.name)
	if not name and nameWhy ~= "secret" and entry.spell then
		name, nameWhy = Safe.text(C_Spell.GetSpellName(entry.spell), LIMITS.name)
	end
	put(entry, "name", name, nameWhy)
	entry.ranks = {}
	for rank = 1, math.min(entry.max or 0, LIMITS.ranks) do
		local text, textWhy = Safe.text(C_Traits.GetTraitDescription(id, rank))
		if not text and textWhy == "unavailable" and not job.last then
			return "wait"
		end
		entry.ranks[rank] = text or ""
		if not text then
			put(entry, "rank" .. rank, nil, textWhy == "unavailable" and "not-loaded" or textWhy)
		end
	end
	if entry.spell then
		wantSpell(entry.spell, "talents", job.data.ev, name, treeName)
	end
	return entry
end

Queue.handlers.talent = function(job)
	local data = job.data
	local info = Safe.table(C_Traits.GetNodeInfo(data.config, job.id))
	if not info or Safe.flag(info.isVisible) ~= true then
		return
	end
	local record = begin("talents", data.ev)
	record.tree = data.tree
	for index = 1, 10 do
		local group = Safe.id((Safe.table(info.groupIDs) or {})[index])
		if not group then
			break
		end
		if data.groups[group] then
			record.group = group
			record.line = data.groups[group].name
			record.skillLine = data.groups[group].line
			record.order = data.groups[group].order
		end
	end
	put(record, "x", Safe.number(info.posX))
	put(record, "y", Safe.number(info.posY))
	put(record, "max", Safe.number(info.maxRanks))
	record.gates = talentGates(data.config, Safe.table(info.conditionIDs) or {})
	record.leadsTo = {}
	local edges = Safe.table(info.visibleEdges) or {}
	for index = 1, 10 do
		local edge = Safe.table(edges[index])
		local target = edge and Safe.id(edge.targetNode)
		if not target then
			break
		end
		record.leadsTo[index] = target
	end
	record.entries = {}
	local entries = Safe.table(info.entryIDs) or {}
	for index = 1, 5 do
		local id = Safe.id(entries[index])
		if not id then
			break
		end
		local entry, why = talentEntry(data.config, id, job, record.line)
		if entry == "wait" then
			return "wait"
		end
		if entry then
			record.entries[#record.entries + 1] = entry
			for _, reason in pairs(entry.miss or {}) do
				put(record, "entries" .. index, nil, reason)
			end
		else
			put(record, "entries" .. index, nil, why)
		end
	end
	save("talent", job.id, record)
end

-- Items --------------------------------------------------------------------

Queue.handlers.item = function(job)
	local id = job.id
	if Store.complete("item", id) then
		return
	end
	local cached = Safe.flag(C_Item.IsItemDataCachedByID(id))
	if not cached and not job.last then
		if Queue.mayRequest() then
			C_Item.RequestLoadItemDataByID(id)
		end
		return "wait"
	end
	local record = begin(job.data.src, job.data.ev)
	local name, _, quality, level, minLevel, kind, subKind, stack, slot, icon, price, class, subclass, bind =
		C_Item.GetItemInfo(id)
	local text, why = Safe.text(name, LIMITS.name)
	if not text and why ~= "secret" and why ~= "private" and why ~= "too-long" then
		if not job.last then
			if Queue.mayRequest() then
				C_Item.RequestLoadItemDataByID(id)
			end
			return "wait"
		end
		why = "not-loaded"
	end
	put(record, "name", text, not cached and why == "unavailable" and "not-loaded" or why)
	put(record, "quality", Safe.number(quality))
	put(record, "itemLevel", Safe.number(level))
	put(record, "minLevel", Safe.number(minLevel))
	put(record, "type", Safe.text(kind, LIMITS.name))
	put(record, "subtype", Safe.text(subKind, LIMITS.name))
	put(record, "stack", Safe.number(stack))
	put(record, "slot", Safe.text(slot, LIMITS.name))
	put(record, "icon", Safe.id(icon))
	put(record, "price", Safe.number(price))
	put(record, "class", Safe.number(class))
	put(record, "subclass", Safe.number(subclass))
	put(record, "bind", Safe.number(bind))
	put(record, "lines", tooltipLines(C_TooltipInfo.GetItemByID(id), nil, id))
	if not cached and record.miss and record.miss.lines == "unavailable" then
		record.miss.lines = "not-loaded"
	end
	save("item", id, record)
end

-- Recipes ------------------------------------------------------------------

local function ownProfession()
	local ui = C_TradeSkillUI
	return Safe.flag(ui.IsTradeSkillReady()) == true
		and Safe.flag(ui.IsDataSourceChanging()) == false
		and Safe.flag((ui.IsTradeSkillLinked())) == false
		and Safe.flag(ui.IsTradeSkillGuild()) == false
		and Safe.flag(ui.IsTradeSkillGuildMember()) == false
		and Safe.flag(ui.IsNPCCrafting()) == false
end
Capture.ownProfession = ownProfession

-- The open profession window of the player, nothing else.
function Capture.recipes(event)
	if not ownProfession() then
		return
	end
	local ids = Safe.table(C_TradeSkillUI.GetFilteredRecipeIDs())
	local profession = Safe.table(C_TradeSkillUI.GetBaseProfessionInfo()) or {}
	local data = {
		ev = event,
		profession = Safe.id(profession.professionID),
		professionName = Safe.text(profession.professionName, LIMITS.name),
	}
	for index = 1, ids and LIMITS.kinds.recipe or 0 do
		local id = Safe.id(ids[index])
		if not id then
			break
		end
		if not Capture.ignored[id] and not Capture.refsChecked[id] then
			Queue.add("recipe", id, data, 3)
		end
	end
end

Queue.handlers.recipe = function(job)
	local id = job.id
	-- A linked window or another profession may have replaced the source since the event.
	if not ownProfession() then return end
	local base = Safe.table(C_TradeSkillUI.GetBaseProfessionInfo())
	local profession = base and Safe.id(base.professionID)
	if not profession or (job.data.profession and job.data.profession ~= profession) then return end
	local info = Safe.table(C_TradeSkillUI.GetRecipeInfo(id))
	if not info then return end
	local learned = Safe.flag(info.learned)
	if learned ~= true then
		if learned == false then Capture.ignored[id] = true end
		return
	end
	local old = Store.get("recipe", id)
	if old and Store.complete("recipe", id) and old.profession == profession and type(old.reagents) == "table" then
		-- Recover pending item lookups lost to a stop/logout without rewriting the saved recipe.
		for index = 1, math.min(20, #old.reagents) do
			local slot = old.reagents[index]
			local items = type(slot) == "table" and slot.items
			for i = 1, type(items) == "table" and math.min(10, #items) or 0 do
				wantItem(Safe.id(items[i]), "profession", job.data.ev)
			end
		end
		wantItem(Safe.id(old.output), "profession", job.data.ev)
		Capture.refsChecked[id] = true
		return
	end
	local record = begin("profession", job.data.ev)
	put(record, "name", Safe.text(info.name, LIMITS.name))
	put(record, "profession", profession)
	put(record, "professionName", Safe.text(base.professionName, LIMITS.name))
	put(record, "trivial", Safe.number(info.maxTrivialLevel))
	local plan, why = Safe.table(C_TradeSkillUI.GetRecipeSchematic(id, false))
	if plan then
		put(record, "output", Safe.id(plan.outputItemID))
		put(record, "min", Safe.number(plan.quantityMin))
		put(record, "max", Safe.number(plan.quantityMax))
		record.reagents = {}
		local slots = Safe.table(plan.reagentSlotSchematics) or {}
		for index = 1, 20 do
			local slot = Safe.table(slots[index])
			if not slot then
				break
			end
			local reagent = { items = {} }
			put(reagent, "count", Safe.number(slot.quantityRequired))
			put(reagent, "required", Safe.flag(slot.required))
			local choices = Safe.table(slot.reagents) or {}
			for position = 1, 10 do
				local choice = Safe.table(choices[position])
				local item = choice and Safe.id(choice.itemID)
				if not item then
					break
				end
				reagent.items[position] = item
				wantItem(item, "profession", job.data.ev)
			end
			record.reagents[index] = reagent
		end
		wantItem(record.output, "profession", job.data.ev)
	else
		put(record, "output", nil, why)
		put(record, "reagents", nil, why)
	end
	if save("recipe", id, record) and plan then Capture.refsChecked[id] = true end
end

-- Quests, characters and objects ---------------------------------------------

-- Only the kind and the ID are taken from the identifier. The rest of it names
-- a server, a place and one single creature and is thrown away here.
local function partner(unit)
	if Safe.flag(UnitExists(unit)) ~= true then
		return nil, nil, "unavailable"
	end
	if Safe.flag(UnitIsPlayer(unit)) ~= false or Safe.flag(UnitPlayerControlled(unit)) ~= false then
		return nil, nil, "private"
	end
	if Safe.flag(UnitIsGameObject(unit)) == true then
		local guid, why = Safe.text(UnitGUID(unit), 200)
		if not guid then
			return nil, nil, why
		end
		local kind, _, _, _, _, id = strsplit("-", guid)
		id = kind == "GameObject" and Safe.id(tonumber(id)) or nil
		return id and "object", id, not id and "unavailable" or nil
	end
	local id, why = Safe.id(UnitCreatureID(unit))
	return id and "npc", id, why
end

local function notePartner(unit, source, event, role)
	local kind, id, why = partner(unit)
	if not kind then
		return nil, why
	end
	local old = Store.get(kind, id)
	local record = old and copy(old) or begin(source, event)
	if not old then
		put(record, "name", Safe.publicText((UnitName(unit)), LIMITS.name))
	end
	-- The extra facts are a bonus: if they fail, the name is still kept.
	local fine, more = true, false
	if not PDC.off.facts then
		fine, more = pcall(PDC.World.describe, record, kind, unit, role)
	end
	if not fine then
		PDC.fault("facts")
	end
	if fine and more or not old then
		save(kind, id, record)
	end
	return kind .. ":" .. id
end
Capture.partner, Capture.notePartner = partner, notePartner

local function questItems(group, count, source, event)
	local result = {}
	for index = 1, math.min(Safe.number(count) or 0, 20) do
		local name, _, amount, _, _, id = GetQuestItemInfo(group, index)
		id = Safe.id(id)
		if id then
			result[#result + 1] = { id = id, count = Safe.number(amount) or 1 }
			wantItem(id, source, event)
		end
	end
	return result
end

-- The story text is not stored: it belongs to Blizzard and can contain the
-- name of the character.
function Capture.quest(event, startItem)
	local id = Safe.id(GetQuestID())
	if not id then
		return
	end
	local old = Store.get("quest", id)
	local record = old and copy(old) or begin("quest", event)
	local miss = record.miss or {}
	record.miss = miss
	local function fill(key, value, why)
		if value ~= nil then
			record[key] = value
			miss[key] = nil
		elseif record[key] == nil then
			miss[key] = why or "unavailable"
		end
	end
	fill("name", Safe.publicText(GetTitleText(), LIMITS.name))
	fill("level", Safe.number(C_QuestLog.GetQuestDifficultyLevel(id)))
	if event == "QUEST_DETAIL" then
		local item = Safe.id(startItem)
		if item then
			fill("giver", "item:" .. item)
			wantItem(item, "quest", event)
		else
			fill("giver", notePartner("questnpc", "quest", event))
		end
		fill("goal", Safe.publicText((GetObjectiveText())))
	else
		fill("ender", notePartner("questnpc", "quest", event))
	end
	if event == "QUEST_PROGRESS" then
		fill("needs", questItems("required", GetNumQuestItems(), "quest", event))
	else
		fill("choices", questItems("choice", GetNumQuestChoices(), "quest", event))
		fill("rewards", questItems("reward", GetNumQuestRewards(), "quest", event))
		fill("money", Safe.number(GetRewardMoney()))
		if not PDC.off.rewards and not pcall(PDC.World.questRewards, record, id, event) then
			PDC.fault("rewards")
		end
	end
	if next(miss) == nil then
		record.miss = nil
	end
	save("quest", id, record)
end

-- Catch-up for an already-open quest page on START/RESUME without guessing
-- giver vs ender unless required turn-in items prove QUEST_PROGRESS.
function Capture.questCatchUp(event)
	local id = Safe.id(GetQuestID())
	if not id then
		return
	end
	local old = Store.get("quest", id)
	local record = old and copy(old) or begin("quest", event)
	local name, nameWhy = Safe.publicText(GetTitleText(), LIMITS.name)
	if name ~= nil then
		record.name = name
		if record.miss then record.miss.name = nil end
	elseif record.name == nil then
		put(record, "name", nil, nameWhy)
	end
	local level = Safe.number(C_QuestLog.GetQuestDifficultyLevel(id))
	if level ~= nil then
		record.level = level
		if record.miss then record.miss.level = nil end
	end
	local reqCount = Safe.number(GetNumQuestItems()) or 0
	if reqCount > 0 then
		local ender = notePartner("questnpc", "quest", event) or notePartner("npc", "quest", event)
		if ender then
			record.ender = ender
			if record.miss then record.miss.ender = nil end
		end
		record.needs = questItems("required", reqCount, "quest", event)
	else
		local goal = Safe.publicText((GetObjectiveText()))
		if goal then
			record.goal = goal
			if record.miss then record.miss.goal = nil end
		end
		local choiceCount = Safe.number(GetNumQuestChoices()) or 0
		if choiceCount > 0 then
			record.choices = questItems("choice", choiceCount, "quest", event)
		end
		local rewardCount = Safe.number(GetNumQuestRewards()) or 0
		if rewardCount > 0 then
			record.rewards = questItems("reward", rewardCount, "quest", event)
		end
		local money = Safe.number(GetRewardMoney())
		if money ~= nil then
			record.money = money
			if record.miss then record.miss.money = nil end
		end
		if not PDC.off.rewards and not pcall(PDC.World.questRewards, record, id, event) then
			PDC.fault("rewards")
		end
	end
	if record.miss and next(record.miss) == nil then
		record.miss = nil
	end
	save("quest", id, record)
end

-- Loot ---------------------------------------------------------------------

-- The API of this build does not say where loot comes from. Kept is what can be
-- observed: the dead creature that was the target and still had loot.
local function lootTarget()
	if Safe.flag(IsFishingLoot()) ~= false then
		return "fishing"
	end
	if Safe.flag(UnitExists("target")) ~= true or Safe.flag(UnitIsDead("target")) ~= true then
		return "unknown"
	end
	local kind, id = partner("target")
	local guid = Safe.text(UnitGUID("target"), 200)
	if kind ~= "npc" or not guid or Safe.flag((CanLootUnit(guid))) ~= true then
		return "unknown"
	end
	return "npc:" .. id, guid
end

local function readSlots(window)
	for slot = 1, math.min(Safe.number(GetNumLootItems()) or 0, LIMITS.lootSlots) do
		if not window.slots[slot] and Safe.number(GetLootSlotType(slot)) == Enum.LootSlotType.Item then
			local _, _, quantity = GetLootSlotInfo(slot)
			local link = Safe.text((GetLootSlotLink(slot)))
			local id = link and Safe.id((C_Item.GetItemInfoInstant(link)))
			if id then
				window.slots[slot] = { id = id, count = Safe.number(quantity) or 1 }
			end
		end
	end
end

local function commitLoot(event, window)
	if window.guid and not window.corpseCounted then
		if Capture.corpses[window.guid] then
			return -- the same corpse, opened again
		end
		window.corpseCounted = true
		-- A ring: a long evening does not grow, only the oldest is forgotten.
		local place = Capture.corpseCount % LIMITS.corpses + 1
		local oldest = Capture.corpseRing[place]
		if oldest then
			Capture.corpses[oldest] = nil
		end
		Capture.corpseRing[place] = window.guid
		Capture.corpses[window.guid] = true
		Capture.corpseCount = Capture.corpseCount + 1
		notePartner("target", "loot", event)
		local kind, id = strsplit(":", window.source)
		local npc = copy(Store.get(kind, tonumber(id)))
		if npc.src then
			npc.windows = (npc.windows or 0) + 1
			save(kind, tonumber(id), npc)
		end
	end
	local delta = {}
	for slotIndex, slot in pairs(window.slots) do
		if not window.saved[slotIndex] then
			window.saved[slotIndex] = true
			delta[slot.id] = (delta[slot.id] or 0) + slot.count
		end
	end
	for id, added in pairs(delta) do
		local old = Store.get("loot", id)
		local firstInWindow = not window.countedItems[id]
		if firstInWindow then
			window.priorMin[id] = old and old.min or nil
		end
		window.countedItems[id] = true
		local total = (window.totals[id] or 0) + added
		window.totals[id] = total
		local record = old and copy(old) or begin("loot", event)
		if firstInWindow then
			record.windows = (record.windows or 0) + 1
		end
		local baseMin = window.priorMin[id]
		record.min = baseMin and math.min(baseMin, total) or total
		record.max = math.max(record.max or total, total)
		local from, sources = {}, 0
		for source, seen in pairs(record.from or {}) do
			from[source] = seen
			sources = sources + 1
		end
		if firstInWindow and (from[window.source] or sources < LIMITS.sources) then
			from[window.source] = (from[window.source] or 0) + 1
		end
		record.from = from
		save("loot", id, record)
		wantItem(id, "loot", event)
	end
end

-- LOOT_READY comes first and is the only chance with fast auto loot.
function Capture.lootReady(event)
	Capture.lootLive = true
	if not Capture.window then
		local source, guid = lootTarget()
		Capture.window = { slots = {}, saved = {}, countedItems = {}, totals = {}, priorMin = {}, source = source, guid = guid }
	end
	readSlots(Capture.window)
	if Capture.window.opened then
		commitLoot(event or "LOOT_READY", Capture.window)
	end
end

function Capture.lootOpened(event, fromItem)
	Capture.lootReady(event)
	local window = Capture.window
	if window.opened then
		return
	end
	window.opened = true
	if Safe.flag(fromItem) ~= false then
		window.source, window.guid = "container", nil
	end
	commitLoot(event, window)
end

-- Safely catches up a loot window that opened during combat/restriction and is
-- still open once the restriction ends. Never attributes to a corpse target.
function Capture.lootCatchUp(event)
	if not Capture.lootLive or Capture.window or not PDC.collecting() then
		return
	end
	local source = Safe.flag(IsFishingLoot()) ~= false and "fishing" or "unknown"
	Capture.window = { slots = {}, saved = {}, countedItems = {}, totals = {}, priorMin = {}, opened = true, source = source }
	readSlots(Capture.window)
	if next(Capture.window.slots) ~= nil then
		commitLoot(event or "RESUME", Capture.window)
	end
end

function Capture.lootClosed()
	if PDC.running and PDC.blocked and not PDC.Gate.reason() then
		PDC.blocked = nil
		PDC.changed()
	end
	local window = Capture.window
	if window and not window.opened and next(window.slots) ~= nil and PDC.collecting() then
		-- Fast auto-loot may close without firing LOOT_OPENED. Only keep corpse
		-- attribution when the targeted corpse no longer has unlooted items.
		if window.guid and Safe.flag((CanLootUnit(window.guid))) == true then
			window.source, window.guid = "unknown", nil
		end
		commitLoot("LOOT_CLOSED", window)
	elseif not window and Capture.lootLive and PDC.collecting() then
		Capture.lootCatchUp("LOOT_CLOSED")
	end
	Capture.window = nil
	Capture.lootLive = false
end

-- Hover, only with its own switch ------------------------------------------------

-- Blizzard's own entry point for addons. It takes the ID and leaves the
-- tooltip as it is. The callback cannot be removed, so it checks the switch.
function Capture.enableHover()
	if Capture.hooked then
		return
	end
	Capture.hooked = true
	local function listen(kind, want)
		TooltipDataProcessor.AddTooltipPostCall(kind, function(tooltip, data)
			if tooltip ~= GameTooltip or not PDC.collecting() or not PlusDataCollectorDB.hover then
				return
			end
			local info = Safe.table(data)
			if info then
				want(Safe.id(info.id), "hover", "TOOLTIP")
			end
		end)
	end
	listen(Enum.TooltipDataType.Spell, wantSpell)
	listen(Enum.TooltipDataType.Item, wantItem)
end

-- Scan ---------------------------------------------------------------------

function Capture.scan(event)
	local lines = Safe.number(C_SpellBook.GetNumSpellBookSkillLines()) or 0
	for index = 1, math.min(lines, 20) do
		Queue.add("book", index, { ev = event }, 1)
	end
	Queue.add("trees", 1, { ev = event }, 1)
	Queue.add("basics", 1, { ev = event }, 3)
end
