local _, PDC = ...

-- PLUS Companion: the main window behind the PLUS minimap button. Shown first
-- is the Cooking progress card with a subtle progress bar, followed by the
-- Next Recipe hero card (stock, missing amounts, point chance, target range,
-- craft estimate, local cost provenance/age, and recipe switch), the
-- Alternative card, and a compact collapsible Collector session card at the
-- bottom. The cooking helper only shows: it stores, sends, loads, crafts and
-- buys nothing, and it neither needs nor starts the Collector. While closed,
-- the window listens to nothing.
local Safe, Gate = PDC.Safe, PDC.Gate
local Companion = {}
PDC.Companion = Companion

local SLOTS, CHOICES = 20, 10 -- ingredients of a recipe, items that fit one of them
local LOGO_PATH = "Interface\\AddOns\\PlusDataCollector\\Logo.tga"

local DEFAULT_W = 456
local MIN_W, MAX_W = 340, 640
local MIN_H, MAX_H = 320, 820
local AUTO_MIN_H, AUTO_MAX_H = 320, 620
local HEADER_H, FOOTER_H = 54, 44
local OUTER_X, CARD_PAD = 14, 10

local reading -- what the open cooking window showed, in memory only
local stale   -- the window has something newer
local planned
local combatHold = false -- true between PLAYER_REGEN_DISABLED and PLAYER_REGEN_ENABLED
local ranked = {}        -- evaluated skill-up recipes, in memory only
local selectedId         -- user's chosen recipe ID when cycling options, in memory only
local lastView           -- latest structured view model for dynamic resize/layout
local boundProfession    -- last positively identified own profession; memory only
local sourcesOpen = false
local sourcesTouched = false
local userResized = false

-- Skill ----------------------------------------------------------------------

-- The same way as the profession book of this client: the fifth value is
-- cooking, and the plain rank is used while the profession info is still empty.
local function readSkill()
	local first, second, _, _, cooking = GetProfessions()
	local cookingIndex, why = Safe.id(cooking)
	local owned = {}
	local function readSlot(slot, isCooking)
		local index = Safe.id(slot)
		if not index then return end
		local ok, name, _, rank, highest, _, _, line = pcall(GetProfessionInfo, index)
		if not ok then return end
		line = Safe.id(line)
		if line then
			owned[line] = { line = line, cooking = isCooking, name = Safe.text(name, PDC.LIMITS.name),
				rank = Safe.number(rank), highest = Safe.number(highest) }
		end
		return line
	end
	local cookingLine = readSlot(cookingIndex, true)
	readSlot(first, false)
	readSlot(second, false)

	-- Positive ownership + identity is a context switch. Loss of readiness
	-- (including focus moving onto PLUS) is NOT evidence for Cooking.
	local open, current
	local ok, own = pcall(PDC.Capture.ownProfession)
	if ok and own then
		local good, base = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
		base = good and Safe.table(base)
		local line = base and Safe.id(base.professionID)
		if line and owned[line] then
			current, open = owned[line], true
		elseif not line and base and Safe.number(base.profession) == Enum.Profession.Cooking and cookingLine then
			current, open = owned[cookingLine], true
		end
	end
	if current then
		local knownName = current.name or (boundProfession and boundProfession.line == current.line and boundProfession.name)
		boundProfession = { line = current.line, name = knownName, cooking = current.cooking }
		current.name = knownName
	elseif boundProfession then
		current = owned[boundProfession.line]
		if not current then
			-- A missing/removed/secret profession cannot be substituted.
			return { line = boundProfession.line, name = boundProfession.name, cooking = boundProfession.cooking,
				contextPaused = true }
		end
	else
		current = cookingLine and owned[cookingLine]
		if not current then return { none = not cookingIndex and why == "unavailable" } end
	end
	local skill = { line = current.line, cooking = current.cooking, name = current.name or (boundProfession and boundProfession.name),
		contextPaused = boundProfession ~= nil and not open or nil }
	local good, data = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, skill.line)
	local info = good and Safe.table(data) or {}
	local profession = Safe.number(info.profession)
	if skill.cooking and profession and profession ~= Enum.Profession.Cooking then
		return {} -- the order has changed: better nothing than the wrong profession
	end
	local now, max = Safe.number(info.skillLevel), Safe.number(info.maxSkillLevel)
	if not now or not max or max == 0 then
		now, max = current.rank, current.highest
	end
	if now and max and max > 0 and now >= 0 and now <= max then
		skill.now, skill.max = now, max
	end
	return skill
end

-- Recipes --------------------------------------------------------------------

-- The client only hands out the filtered list. With a filter or a search text
-- it is not the whole truth. An unreadable answer counts as a filter.
local function filtered()
	local ui = C_TradeSkillUI
	local function off(value)
		local result, why = Safe.value(value)
		return result == false or why == "unavailable"
	end
	if not off(ui.GetOnlyShowMakeableRecipes()) or not off(ui.GetOnlyShowSkillUpRecipes())
		or not off(ui.GetOnlyShowFirstCraftRecipes()) or not off(ui.AreAnyInventorySlotsFiltered())
		or not off(ui.AnyRecipeCategoriesFiltered()) or Safe.flag(ui.GetShowLearned()) ~= true then
		return true
	end
	local search, why = Safe.text((ui.GetRecipeItemNameFilter()))
	if search or why ~= "unavailable" then
		return true
	end
	local sources = Safe.number(C_PetJournal.GetNumPetSources())
	if not sources or sources > 100 then
		return true
	end
	for source = 1, sources do
		if not off(ui.IsAnyRecipeFromSource(source)) and not off(ui.IsRecipeSourceTypeFiltered(source)) then
			return true
		end
	end
	return false
end

local function partKey(items)
	if #items == 1 then
		return tostring(items[1])
	end
	local sorted = {}
	for index, item in ipairs(items) do
		sorted[index] = item
	end
	table.sort(sorted)
	return table.concat(sorted, ",")
end

-- The required ingredients from a schematic, or nil when unreadable.
-- Required slots with the exact same item set are merged so bag stock is never
-- double-counted across duplicate slots.
local function parseParts(plan)
	local slots = plan and Safe.table(plan.reagentSlotSchematics)
	if not slots then
		return nil
	end
	local parts, byKey = {}, {}
	for index = 1, SLOTS + 1 do
		local slot, why = Safe.table(slots[index])
		if not slot then
			return why == "unavailable" and #parts > 0 and parts or nil
		end
		local required = Safe.flag(slot.required)
		if required == nil then
			return nil
		elseif required then
			local part = { need = Safe.number(slot.quantityRequired), items = {} }
			local choices = Safe.table(slot.reagents)
			if not part.need or part.need < 1 or not choices then
				return nil
			end
			local seenChoice = {}
			for position = 1, CHOICES + 1 do
				local choice, gap = Safe.table(choices[position])
				if not choice and gap == "unavailable" then
					break
				end
				local item = choice and Safe.id(choice.itemID)
				if not item or position > CHOICES then
					return nil
				end
				if not seenChoice[item] then
					seenChoice[item] = true
					part.items[#part.items + 1] = item
				end
			end
			if #part.items == 0 then
				return nil
			end
			local key = partKey(part.items)
			if byKey[key] then
				byKey[key].need = byKey[key].need + part.need
			else
				byKey[key] = part
				parts[#parts + 1] = part
			end
		end
	end
	return nil
end

local function readSchematic(id)
	local plan = Safe.table(C_TradeSkillUI.GetRecipeSchematic(id, false))
	if not plan then
		return nil
	end
	local output = Safe.id(plan.outputItemID)
	local qtyMin = Safe.number(plan.quantityMin)
	if qtyMin and (qtyMin < 1 or qtyMin ~= math.floor(qtyMin)) then qtyMin = nil end
	local qtyMax = Safe.number(plan.quantityMax)
	if qtyMax and (qtyMax < 1 or qtyMax ~= math.floor(qtyMax)) then qtyMax = nil end
	return {
		output = output,
		qtyMin = qtyMin,
		qtyMax = qtyMax,
		parts = parseParts(plan),
	}
end

local function chanceOf(value)
	local difficulty = Safe.number(value)
	local kinds = Enum.TradeskillRelativeDifficulty
	if difficulty == kinds.Optimal then
		return 1
	elseif difficulty == kinds.Medium then
		return 2
	elseif difficulty == kinds.Easy then
		return 3
	elseif difficulty == kinds.Trivial then
		return nil -- no point left
	end
	return 4
end
local CHANCES = { "chance_high", "chance_medium", "chance_low", "unknown" }

-- Reads the player's own open cooking window, or returns nil when there is none.
-- Keeps all learned recipes that can currently grant a skill point so the user
-- can compare options and alternatives cleanly.
local function readRecipes(skill)
	if not PDC.Capture.ownProfession() then
		return nil
	end
	local base = Safe.table(C_TradeSkillUI.GetBaseProfessionInfo()) or {}
	if not (skill.line and Safe.id(base.professionID) == skill.line)
		and not (skill.cooking and Safe.number(base.profession) == Enum.Profession.Cooking) then
		return nil
	end
	local ids = Safe.table(C_TradeSkillUI.GetFilteredRecipeIDs())
	if not ids then
		return nil
	end
	local result = {
		now = skill.now, max = skill.max, line = skill.line, known = 0, unlearned = 0, steps = {},
		learnedIds = {}, learnedNames = {}, unlearnedIds = {}, unlearnedNames = {}, craftables = {},
	}
	local seen, learnedList, unread = {}, {}, false
	for index = 1, PDC.LIMITS.kinds.recipe + 1 do
		local id, why = Safe.id(ids[index])
		if not id or index > PDC.LIMITS.kinds.recipe then
			-- An empty list means: still loading.
			unread = unread or index == 1 or id ~= nil or why ~= "unavailable"
			break
		end
		if not seen[id] then
			seen[id] = true
			local info = Safe.table(C_TradeSkillUI.GetRecipeInfo(id))
			local learned = info and Safe.flag(info.learned)
			if learned then
				result.known = result.known + 1
				result.learnedIds[id] = true
				local name = Safe.text(info.name, PDC.LIMITS.name)
				if name then
					result.learnedNames[name] = true
				end
				local rises, disabled = Safe.flag(info.canSkillUp), Safe.flag(info.disabled)
				local step
				if rises == nil or disabled == nil then
					unread = true
				elseif rises and not disabled then
					local chance = chanceOf(info.relativeDifficulty)
					local trivial = Safe.number(info.maxTrivialLevel)
					if trivial and trivial <= 0 then
						trivial = nil
					end
					if chance and not (trivial and skill.now and trivial <= skill.now) then
						step = {
							id = id,
							chance = chance,
							trivial = trivial,
							name = name,
						}
						table.insert(result.steps, step)
					end
				end
				learnedList[#learnedList + 1] = { id = id, name = name, disabled = disabled == true, step = step }
			elseif learned == false then
				result.unlearned = result.unlearned + 1
				local name = Safe.text(info.name, PDC.LIMITS.name)
				if name then result.unlearnedIds[id] = name; result.unlearnedNames[name] = true end
			else
				unread = true
			end
		end
	end
	for _, entry in ipairs(learnedList) do
		local sch = readSchematic(entry.id)
		if entry.step then
			entry.step.parts = sch and sch.parts or nil
		end
		if sch and sch.output then
			local bucket = result.craftables[sch.output]
			if not bucket then
				bucket = {}
				result.craftables[sch.output] = bucket
			end
			bucket[#bucket + 1] = {
				id = entry.id,
				name = entry.name,
				output = sch.output,
				qtyMin = sch.qtyMin,
				qtyMax = sch.qtyMax,
				parts = sch.parts,
				disabled = entry.disabled,
			}
		end
	end
	result.gap = filtered() and "gap_filter" or unread and "gap_unread" or nil
	return result
end

-- Evaluation, estimates, optional local vendor/AH cost, and alternatives ------

-- Queries bag stock once per unique item ID and allocates shared items across
-- overlapping slots so no item in the player's bags is ever counted twice.
local function inspectBags(parts, targetCrafts)
	local stock, usage, partialUnknown = {}, {}, false
	local partRaw = {}
	for index, part in ipairs(parts) do
		local sum, unknownPart = 0, false
		for _, item in ipairs(part.items) do
			usage[item] = (usage[item] or 0) + 1
			if stock[item] == nil then
				local n = Safe.number(C_Item.GetItemCount(item))
				stock[item] = n ~= nil and n or false
			end
			if stock[item] == false then
				unknownPart, partialUnknown = true, true
			else
				sum = sum + stock[item]
			end
		end
		partRaw[index] = not unknownPart and sum or nil
	end
	if partialUnknown then
		return partRaw, nil, nil, nil, stock, {}
	end
	local overlaps = false
	for _, seen in pairs(usage) do
		if seen > 1 then
			overlaps = true
			break
		end
	end
	if not overlaps then
		local missingOne, craftable, lackTarget, picked = 0, math.huge, {}, {}
		for index, part in ipairs(parts) do
			local have = partRaw[index]
			missingOne = missingOne + math.max(0, part.need - have)
			craftable = math.min(craftable, math.floor(have / part.need))
			if targetCrafts then
				lackTarget[index] = math.max(0, part.need * targetCrafts - have)
			end
			for _, item in ipairs(part.items) do
				if (stock[item] or 0) > 0 then
					picked[index] = item
					break
				end
			end
		end
		return partRaw, missingOne, craftable ~= math.huge and craftable or nil, lackTarget, stock, picked
	end
	local order, choiceOrder = {}, {}
	for index, part in ipairs(parts) do
		order[index] = index
		local items = {}
		for pos, item in ipairs(part.items) do
			items[pos] = item
		end
		table.sort(items, function(a, b)
			if usage[a] ~= usage[b] then
				return usage[a] < usage[b]
			end
			return a < b
		end)
		choiceOrder[index] = items
	end
	table.sort(order, function(a, b)
		if #parts[a].items ~= #parts[b].items then
			return #parts[a].items < #parts[b].items
		end
		return a < b
	end)
	local function allocateFor(multiplier)
		local pool, got, picked = {}, {}, {}
		for item, amount in pairs(stock) do
			pool[item] = amount
		end
		local full = true
		for _, index in ipairs(order) do
			local want = parts[index].need * multiplier
			local taken, bestTake = 0, 0
			for _, item in ipairs(choiceOrder[index]) do
				local take = math.min(want - taken, pool[item] or 0)
				if take > 0 then
					pool[item] = pool[item] - take
					taken = taken + take
					if take > bestTake then
						bestTake, picked[index] = take, item
					end
				end
			end
			got[index] = taken
			if taken < want then
				full = false
			end
		end
		return full, got, pool, picked
	end
	local totalStock, totalNeed = 0, 0
	for _, amount in pairs(stock) do
		totalStock = totalStock + amount
	end
	for _, part in ipairs(parts) do
		totalNeed = totalNeed + part.need
	end
	local low, high = 0, totalNeed > 0 and math.floor(totalStock / totalNeed) or 0
	while low < high do
		local mid = math.floor((low + high + 1) / 2)
		if (allocateFor(mid)) then
			low = mid
		else
			high = mid - 1
		end
	end
	local _, gotOne, restPool, pickedOne = allocateFor(1)
	for _, index in ipairs(order) do
		for _, item in ipairs(choiceOrder[index]) do
			local left = restPool[item] or 0
			if left > 0 then
				gotOne[index] = gotOne[index] + left
				pickedOne[index] = pickedOne[index] or item
				restPool[item] = 0
			end
		end
	end
	local missingOne = 0
	for index, part in ipairs(parts) do
		missingOne = missingOne + math.max(0, part.need - gotOne[index])
	end
	local lackTarget
	if targetCrafts then
		lackTarget = {}
		local _, gotTarget = allocateFor(targetCrafts)
		for index, part in ipairs(parts) do
			lackTarget[index] = math.max(0, part.need * targetCrafts - gotTarget[index])
		end
	end
	return gotOne, missingOne, low, lackTarget, stock, pickedOne
end

-- Cheapest verified local supply for `qty` units of `part`: prefers an
-- unlimited-stock copper vendor offer when cheaper or equal, otherwise a fresh
-- proven local AH price.
local function partPriceForQty(part, qty)
	local bestCost, bestSource, bestAge, bestItem
	for _, item in ipairs(part.items) do
		local vBundle, vStack
		if PDC.World and PDC.World.supplyPrice then
			vBundle, vStack = PDC.World.supplyPrice(item)
		end
		local vCost = vBundle and vStack and (math.ceil(qty / vStack) * vBundle) or nil
		local ahLow, _, ahAge = PDC.Auction.freshPrice(item)
		local aCost = ahLow and (qty * ahLow) or nil
		local cost, source, age
		if vCost and aCost then
			if vCost <= aCost then
				cost, source, age = vCost, "vendor", nil
			else
				cost, source, age = aCost, "ah", ahAge
			end
		elseif vCost then
			cost, source, age = vCost, "vendor", nil
		elseif aCost then
			cost, source, age = aCost, "ah", ahAge
		end
		if cost and (not bestCost or cost < bestCost or (cost == bestCost and source == "vendor" and bestSource ~= "vendor")) then
			bestCost, bestSource, bestAge, bestItem = cost, source, age, item
		end
	end
	return bestCost, bestSource, bestAge, bestItem
end

local function formatCopper(copper)
	copper = math.floor((copper or 0) + 0.5)
	if copper <= 0 then
		return PDC.text("currency_c", 0)
	end
	local gold = math.floor(copper / 10000)
	local silver = math.floor((copper % 10000) / 100)
	local rest = copper % 100
	if gold > 0 then
		if silver > 0 then
			return PDC.text("currency_gs", gold, silver)
		end
		return PDC.text("currency_g", gold)
	elseif silver > 0 then
		if rest > 0 then
			return PDC.text("currency_sc", silver, rest)
		end
		return PDC.text("currency_s", silver)
	end
	return PDC.text("currency_c", rest)
end

local function ageText(age)
	if age == 0 then
		return PDC.text("cost_age_0")
	elseif age == 1 then
		return PDC.text("cost_age_1")
	end
	return PDC.text("cost_age_n", age or 0)
end

local function evaluateStep(step, skill)
	local entry = {
		id = step.id,
		name = step.name,
		chance = step.chance,
		trivial = step.trivial,
		parts = step.parts,
	}
	-- Proven target ceiling: only when maxTrivialLevel is known and above current skill.
	if skill.now and skill.max and skill.now < skill.max and step.trivial and step.trivial > skill.now then
		if step.trivial < skill.max then
			entry.target = step.trivial
			entry.trivialBound = true
		else
			entry.target = skill.max
			entry.trivialBound = false
		end
		entry.points = entry.target - skill.now
		if step.chance == 1 then
			entry.estMin, entry.estMax = entry.points, entry.points
			-- Only +1 immediate point while currently Orange is guaranteed 1x;
			-- across >1 points a recipe turns yellow/green before its trivial cutoff.
			entry.exactTarget = entry.points == 1
		elseif step.chance == 2 then
			entry.estMin, entry.estMax = math.ceil(entry.points * 1.5), entry.points * 2
		elseif step.chance == 3 then
			entry.estMin, entry.estMax = entry.points * 3, entry.points * 5
		end
	end
	if not step.parts then
		return entry
	end
	local partHave, missingOne, craftable, lackTarget, _, pickedItems = inspectBags(step.parts, entry.estMin)
	entry.partHave = partHave
	entry.partItem = {}
	local costOne, costMiss, costTarget = 0, 0, 0
	local hasOnePrice = true
	local hasMissPrice = missingOne ~= nil
	local hasTargetPrice = missingOne ~= nil and entry.estMin ~= nil
	local oneVendor, oneAH, oneAge = false, false, 0
	local missVendor, missAH, missAge = false, false, 0
	for index, part in ipairs(step.parts) do
		local have = partHave[index]
		local oneCost, oneSrc, oAge, pricedItem = partPriceForQty(part, part.need)
		if oneCost then
			costOne = costOne + oneCost
			if oneSrc == "vendor" then
				oneVendor = true
			else
				oneAH = true
				if oAge and oAge > oneAge then oneAge = oAge end
			end
		else
			hasOnePrice = false
		end
		-- Pick displayed item for multi-choice slots: allocated stocked item, else cheapest priced item, else first.
		local displayItem = part.items[1]
		if #part.items > 1 then
			displayItem = (pickedItems and pickedItems[index]) or pricedItem or displayItem
		end
		entry.partItem[index] = displayItem
		if have ~= nil and missingOne ~= nil then
			local lackOne = math.max(0, part.need - have)
			if lackOne > 0 then
				local mCost, mSrc, mAge = partPriceForQty(part, lackOne)
				if mCost then
					costMiss = costMiss + mCost
					if mSrc == "vendor" then
						missVendor = true
					else
						missAH = true
						if mAge and mAge > missAge then missAge = mAge end
					end
				else
					hasMissPrice = false
				end
			end
			if hasTargetPrice and lackTarget and lackTarget[index] > 0 then
				local tCost, tSrc, tAge = partPriceForQty(part, lackTarget[index])
				if tCost then
					costTarget = costTarget + tCost
					if tSrc == "vendor" then
						missVendor = true
					else
						missAH = true
						if tAge and tAge > missAge then missAge = tAge end
					end
				else
					hasTargetPrice = false
				end
			end
		end
	end
	entry.missingOne = missingOne
	entry.craftable = craftable
	if missingOne == 0 then
		entry.buyCost = 0
		entry.usedVendor, entry.usedAH, entry.costAge = oneVendor, oneAH, oneAge
	else
		entry.usedVendor, entry.usedAH, entry.costAge = missVendor, missAH, missAge
		if hasMissPrice and missingOne ~= nil then
			entry.costMissingLow = costMiss
			entry.buyCost = costMiss
		end
	end
	if hasOnePrice then
		entry.costOneLow = costOne
	end
	if hasTargetPrice and entry.estMin then
		entry.costTargetLow = costTarget
	end
	return entry
end

-- Best chance first, then immediately craftable from bags (0 missing), then
-- known purchase price before unknown (one consistent tier), then lower
-- verified purchase cost, then fewest missing items, more bag crafts, higher proven
-- target, and lowest recipe ID.
local function rankSteps(skill)
	local list = {}
	for _, step in ipairs(reading.steps) do
		list[#list + 1] = evaluateStep(step, skill)
	end
	table.sort(list, function(a, b)
		if a.chance ~= b.chance then
			return a.chance < b.chance
		end
		local ra, rb = a.missingOne == 0, b.missingOne == 0
		if ra ~= rb then
			return ra
		end
		if not ra then
			local ka, kb = a.buyCost ~= nil, b.buyCost ~= nil
			if ka ~= kb then
				return ka
			end
			if ka and a.buyCost ~= b.buyCost then
				return a.buyCost < b.buyCost
			end
		end
		local ma, mb = a.missingOne or math.huge, b.missingOne or math.huge
		if ma ~= mb then
			return ma < mb
		end
		local ca, cb = a.craftable or -1, b.craftable or -1
		if ca ~= cb then
			return ca > cb
		end
		local ta, tb = a.target or 0, b.target or 0
		if ta ~= tb then
			return ta > tb
		end
		return a.id < b.id
	end)
	return list
end

local function activeIndexOf(list)
	if #list == 0 then
		return nil
	end
	if selectedId then
		for index, step in ipairs(list) do
			if step.id == selectedId then
				return index
			end
		end
		selectedId = nil
	end
	return 1
end

-- Understandable alternative route: when the chosen recipe lacks ingredients,
-- prefers an immediately craftable recipe, then a cheaper verified purchase (or
-- a verified purchase when the chosen price is unknown), then fewer missing
-- ingredients, otherwise the next best ranked candidate.
local function pickAlternative(list, activeIndex)
	if #list < 2 then
		return nil
	end
	local chosen = list[activeIndex]
	local chosenNeedsBuy = (chosen.missingOne or 1) > 0
	local bestReady, bestCheap, bestKnown, bestFewer
	for index, other in ipairs(list) do
		if index ~= activeIndex then
			if chosenNeedsBuy and other.craftable and other.craftable > 0 then
				if not bestReady or other.chance < bestReady.chance
					or (other.chance == bestReady.chance and other.craftable > bestReady.craftable) then
					bestReady = other
				end
			end
			if chosenNeedsBuy and other.buyCost and other.buyCost > 0 then
				if chosen.buyCost and other.buyCost < chosen.buyCost then
					if not bestCheap or other.buyCost < bestCheap.buyCost then
						bestCheap = other
					end
				elseif not chosen.buyCost then
					if not bestKnown or other.buyCost < bestKnown.buyCost then
						bestKnown = other
					end
				end
			end
			if chosenNeedsBuy and chosen.missingOne and other.missingOne and other.missingOne < chosen.missingOne then
				if not bestFewer or other.missingOne < bestFewer.missingOne then
					bestFewer = other
				end
			end
		end
	end
	if bestReady then
		return bestReady
	elseif bestCheap then
		return bestCheap
	elseif bestKnown then
		return bestKnown
	elseif bestFewer then
		return bestFewer
	end
	return activeIndex == 1 and list[2] or list[1]
end

-- Formatting & View Model ----------------------------------------------------

local function partInfo(step, index)
	local part = step.parts[index]
	local item = (step.partItem and step.partItem[index]) or part.items[1]
	local name = Safe.text(C_Item.GetItemNameByID(item), PDC.LIMITS.name) or PDC.text("part_name", item)
	local have = step.partHave and step.partHave[index]
	if have == nil then
		return { text = PDC.text("part_unknown", name, part.need), state = "unknown" }
	end
	local base, state
	if have < part.need then
		base = PDC.text("part_missing", name, have, part.need, part.need - have)
		state = "missing"
	else
		base = PDC.text("part_there", name, have, part.need)
		state = "ready"
	end
	local targetCrafts = step.estMin
	if targetCrafts and targetCrafts > 1 then
		local totalNeed = part.need * targetCrafts
		if have >= totalNeed then
			base = base .. PDC.text("part_for_target_ready", totalNeed)
		else
			base = base .. PDC.text("part_for_target_need", totalNeed, totalNeed - have)
		end
	end
	-- Alternative slots use aggregate inventory allocation. Do not attribute
	-- its missing quantity to a particular item unless there is just one.
	local targetNeed = part.need * (targetCrafts or 1)
	local missing = math.max(0, targetNeed - have)
	if missing > 0 and #part.items == 1 then
		local guideOpts = reading and reading.craftables and {
			craftables = reading.craftables,
			excludeRecipe = step.id,
			itemName = function(id) return Safe.text(C_Item.GetItemNameByID(id), PDC.LIMITS.name) end,
			itemCount = function(id) return Safe.number(C_Item.GetItemCount(id)) end,
			partPrice = partPriceForQty,
			allocate = function(parts, crafts) local _, _, _, lacks = inspectBags(parts, crafts); return lacks end,
		} or nil
		local route = PDC.Guide.material(item, missing, formatCopper, ageText, guideOpts)
		if route then base = base .. "\n" .. route end
	elseif missing > 0 then
		base = base .. "\n" .. PDC.text("guide_choice_unknown")
	end
	return { text = base, state = state }
end

local function costInfo(step)
	local vendor, ah = step.usedVendor, step.usedAH
	if step.missingOne == 0 and step.costOneLow then
		local perCraft = formatCopper(step.costOneLow)
		if vendor and not ah then
			return PDC.text("cost_vendor_ready", perCraft), true
		elseif vendor and ah then
			return PDC.text("cost_mixed_ready", ageText(step.costAge), perCraft), true
		end
		return PDC.text("cost_line_ready", ageText(step.costAge), perCraft), true
	elseif step.costMissingLow and step.costMissingLow > 0 then
		local oneText = formatCopper(step.costMissingLow)
		if vendor and not ah then
			if step.costTargetLow then
				local key = step.exactTarget and "cost_vendor_need" or "cost_vendor_need_min"
				return PDC.text(key, oneText, formatCopper(step.costTargetLow)), true
			end
			return PDC.text("cost_vendor_need_notarget", oneText), true
		elseif vendor and ah then
			local age = ageText(step.costAge)
			if step.costTargetLow then
				local key = step.exactTarget and "cost_mixed_need" or "cost_mixed_need_min"
				return PDC.text(key, age, oneText, formatCopper(step.costTargetLow)), true
			end
			return PDC.text("cost_mixed_need_notarget", age, oneText), true
		else
			local age = ageText(step.costAge)
			if step.costTargetLow then
				local key = step.exactTarget and "cost_line_need" or "cost_line_need_min"
				return PDC.text(key, age, oneText, formatCopper(step.costTargetLow)), true
			elseif not step.target then
				return PDC.text("cost_line_need_notarget", age, oneText), true
			end
			return PDC.text("cost_line_need_one", age, oneText), true
		end
	end
	return PDC.text("cost_line_unknown"), false
end

local function altLine(alt)
	local name = alt.name or PDC.text("step_name", alt.id)
	local chance = PDC.text(CHANCES[alt.chance])
	local stock
	if alt.craftable and alt.craftable > 0 then
		stock = PDC.text("alt_ready", alt.craftable)
	elseif alt.missingOne then
		stock = PDC.text("alt_need", alt.missingOne)
	else
		stock = PDC.text("alt_parts_unknown")
	end
	local price
	if alt.missingOne == 0 then
		if alt.costOneLow then
			price = PDC.text("alt_no_buy")
		else
			price = PDC.text("price_unknown")
		end
	elseif alt.buyCost and alt.buyCost > 0 then
		local amount = formatCopper(alt.buyCost)
		if alt.usedVendor and not alt.usedAH then
			price = PDC.text("alt_cost_vendor", amount)
		elseif alt.usedVendor and alt.usedAH then
			price = PDC.text("alt_cost_mixed", amount)
		else
			price = PDC.text("alt_cost", amount)
		end
	else
		price = PDC.text("price_unknown")
	end
	return PDC.text("alt_line", name, chance, stock, price)
end

local function update()
	local ok, skill = pcall(readSkill)
	skill = ok and skill or (boundProfession and {
		line = boundProfession.line, name = boundProfession.name, cooking = boundProfession.cooking,
		contextPaused = true } or {})
	if reading and (reading.now ~= skill.now or reading.max ~= skill.max or reading.line ~= skill.line) then
		reading, stale, ranked, selectedId = nil, true, {}, nil -- the chances have moved on
	end
	if skill.contextPaused then stale = true end
	if stale and not skill.contextPaused then
		local fine, fresh = pcall(readRecipes, skill)
		if fine and fresh then
			reading, stale = fresh, fresh.gap ~= nil
		end
	end
	return skill
end

local function buildView()
	local skill = update()
	ranked = {}
	local view = { skill = skill, lines = {}, parts = {} }
	if skill.none then
		local noneText = PDC.text("skill_none")
		view.noneText = noneText
		view.lines[1] = noneText
		return view
	end
	local unknown = PDC.text("unknown")
	local full = skill.now ~= nil and skill.now == skill.max
	view.full = full
	if not skill.now then
		view.skillLine = PDC.text("skill_unknown")
	elseif full then
		view.skillLine = PDC.text("skill", skill.now, skill.max)
	else
		view.skillLine = PDC.text("skill_left", skill.now, skill.max, skill.max - skill.now)
	end
	local lines = view.lines
	lines[#lines + 1] = view.skillLine
	if full then
		view.capLine = PDC.text("skill_full")
		lines[#lines + 1] = view.capLine
	end
	if not reading then
		view.knownLine = PDC.text("known", unknown)
		lines[#lines + 1] = view.knownLine
	else
		local countKey = reading.gap and "known_least" or "known"
		if #reading.steps > 0 then
			view.knownLine = PDC.text(countKey .. "_up", reading.known, #reading.steps)
		else
			view.knownLine = PDC.text(countKey, reading.known)
		end
		lines[#lines + 1] = view.knownLine
		if reading.unlearned and reading.unlearned > 0 then
			view.unlearnedLine = PDC.text(skill.cooking and "known_unlearned" or "known_unlearned_profession", reading.unlearned)
			lines[#lines + 1] = view.unlearnedLine
		end
	end
	lines[#lines + 1] = " "
	local offersNow, nextOfferRank = 0, nil
	if skill.cooking and skill.name and skill.now and PDC.World and PDC.World.cookingOffers then
		offersNow, nextOfferRank = PDC.World.cookingOffers(
			skill.name, skill.now,
			reading and reading.learnedIds, reading and reading.learnedNames
		)
	end
	if full then
		local stepNone = PDC.text("step", PDC.text("step_none"))
		view.emptyStep = stepNone
		lines[#lines + 1] = stepNone
		if nextOfferRank then
			view.offerLine = PDC.text("alt_offers_next", nextOfferRank)
			lines[#lines + 1] = view.offerLine
		end
	elseif not reading then
		local stepUnknown = PDC.text("step", unknown)
		local hint = PDC.text(skill.cooking and "open_cooking" or "open_profession")
		view.emptyStep = stepUnknown .. "\n" .. hint
		lines[#lines + 1] = stepUnknown
		lines[#lines + 1] = hint
	elseif reading.gap then
		local stepUnknown = PDC.text("step", unknown)
		local gap = PDC.text(reading.gap)
		view.emptyStep = stepUnknown .. "\n" .. gap
		lines[#lines + 1] = stepUnknown
		lines[#lines + 1] = gap
	else
		local ok, list = pcall(rankSteps, skill)
		if not ok then
			local stepUnknown = PDC.text("step", unknown)
			view.emptyStep = stepUnknown
			lines[#lines + 1] = stepUnknown
		elseif #list == 0 then
			local stepNone = PDC.text("step", PDC.text("step_none"))
			view.emptyStep = stepNone
			lines[#lines + 1] = stepNone
			if reading.unlearned and reading.unlearned > 0 then
				view.altLine = PDC.text("alt_unlearned", reading.unlearned)
			elseif offersNow > 0 then
				view.offerLine = PDC.text("alt_offers_now", offersNow)
			elseif nextOfferRank then
				view.offerLine = PDC.text("alt_offers_next", nextOfferRank)
			else
				view.altLine = PDC.text(skill.cooking and "alt_hint_trainer" or "alt_hint_profession")
			end
			if view.altLine then lines[#lines + 1] = view.altLine end
			if view.offerLine then lines[#lines + 1] = view.offerLine end
		else
			ranked = list
			local active = activeIndexOf(list)
			local step = list[active]
			view.step = step
			view.active = active
			view.total = #list
			local stepName = step.name or PDC.text("step_name", step.id)
			if #list > 1 then
				local tag = PDC.text(active == 1 and "step_tag_rec" or "step_tag_pick", active, #list)
				view.stepHeadline = PDC.text("step_with_tag", stepName, tag)
				-- The visible switch button already shows the exact selection index.
				-- Keep the descriptive title free of a dangling fraction on narrow layouts.
				view.displayHeadline = PDC.text(active == 1 and "step_display_rec" or "step_display_pick", stepName)
			else
				view.stepHeadline = PDC.text("step", stepName)
				view.displayHeadline = view.stepHeadline
			end
			lines[#lines + 1] = view.stepHeadline
			local chanceText = PDC.text("chance", PDC.text(CHANCES[step.chance]))
			if step.target and step.points and step.points > 0 then
				if step.trivialBound then
					chanceText = chanceText .. " · " .. PDC.text("target_trivial", step.target, step.points, step.trivial)
				else
					chanceText = chanceText .. " · " .. PDC.text("target_cap", step.target, step.points)
				end
			elseif skill.now and skill.max and skill.now < skill.max then
				chanceText = chanceText .. " · " .. PDC.text("target_unknown")
			end
			view.chanceLine = chanceText
			lines[#lines + 1] = chanceText
			if step.estMin and step.craftable ~= nil then
				if step.chance == 1 then
					view.craftsLine = PDC.text(step.exactTarget and "crafts_exact" or "crafts_min", step.estMin, step.craftable)
				else
					view.craftsLine = PDC.text("crafts_range", step.estMin, step.estMax, PDC.text(CHANCES[step.chance]), step.craftable)
				end
			elseif step.craftable ~= nil then
				view.craftsLine = PDC.text("crafts_bags_only", step.craftable .. "x")
			else
				view.craftsLine = PDC.text("crafts_unknown", unknown)
			end
			lines[#lines + 1] = view.craftsLine
			view.partsTitle = PDC.text(step.parts and "parts" or "parts_unknown")
			lines[#lines + 1] = view.partsTitle
			for index = 1, step.parts and #step.parts or 0 do
				local info = partInfo(step, index)
				view.parts[index] = info
				lines[#lines + 1] = "  " .. info.text
			end
			local costText, costKnown = costInfo(step)
			view.costLine, view.costKnown = costText, costKnown
			lines[#lines + 1] = costText
			local alt = pickAlternative(list, active)
			if alt then
				view.altLine = altLine(alt)
			elseif reading.unlearned and reading.unlearned > 0 then
				view.altLine = PDC.text("alt_unlearned", reading.unlearned)
			else
				view.altLine = PDC.text("alt_none")
			end
			lines[#lines + 1] = view.altLine
			if offersNow > 0 then
				view.offerLine = PDC.text("alt_offers_now", offersNow)
				lines[#lines + 1] = view.offerLine
			elseif nextOfferRank and step.trivialBound then
				view.offerLine = PDC.text("alt_offers_next", nextOfferRank)
				lines[#lines + 1] = view.offerLine
			end
		end
	end
	local playerPos = PDC.GuideLocation and PDC.GuideLocation.read(combatHold and "combat" or nil) or { state = "off" }
	local guide = PDC.Guide.training(skill, not skill.contextPaused and reading or nil, Safe.number(UnitLevel("player")), formatCopper, playerPos)
	view.offerLine = view.offerLine and (view.offerLine .. "\n\n" .. guide) or guide
	lines[#lines + 1] = guide
	return view
end

-- The overview as lines. Only called while the game may be asked.
function Companion.lines()
	local view = buildView()
	return view.lines, view.skill.name
end

function Companion.toggleLocation()
	if not PDC.GuideLocation then return end
	PDC.GuideLocation.toggle()
	Companion.refresh()
end

function Companion.cycleRecipe()
	if #ranked < 2 then
		return
	end
	local current = activeIndexOf(ranked) or 1
	local nextIndex = (current % #ranked) + 1
	selectedId = nextIndex == 1 and nil or ranked[nextIndex].id
	Companion.refresh()
end

-- Collector status and source counters ---------------------------------------

local SOURCES = {
	{ "auction", "trade" }, { "trainer", "lesson", "craft" }, { "vendor", "goods" },
	{ "characters", "npc", "object" }, { "quests", "quest" }, { "loot", "loot" },
	{ "spells", "spell", "talent" }, { "items", "item" }, { "recipes", "recipe" },
}

local function sourceLines()
	local apis = PDC.World.support()
	apis.auction = PDC.Auction.support().browse
	local lines, fresh, storedTotal = {}, PDC.Capture.session.fresh, 0
	for index, source in ipairs(SOURCES) do
		local name, total, new = source[1], 0, 0
		for position = 2, #source do
			total = total + PDC.Store.count(source[position])
			new = new + (fresh[source[position]] or 0)
		end
		storedTotal = storedTotal + total
		lines[index] = PDC.text("count_" .. name, total, new)
		if apis[name] == false then
			lines[index] = lines[index] .. PDC.text("count_missing")
		elseif PDC.off[name] then
			lines[index] = lines[index] .. PDC.text("count_off")
		end
	end
	return table.concat(lines, "\n"), storedTotal
end

local function sessionFreshTotal()
	local total = 0
	for _, value in pairs(PDC.Capture.session.fresh) do
		total = total + value
	end
	return total
end

local function modeDetail()
	local mode = PDC.collectorMode()
	if mode == "run" then
		return PDC.text("mode_run", PDC.Window.remaining())
	end
	return PDC.text("mode_" .. mode)
end

-- One line of advice: the scan first, then the last list read, or clear inactive hint.
local function adviceLine(scan, value)
	local last = PDC.World.last
	if scan == "ask" or scan == "wait" or scan == "silent" or scan == "done" then
		return PDC.text("scan_help_" .. scan)
	elseif PDC.Auction.full then
		return PDC.text("auction_full")
	elseif scan == "read" then
		return PDC.text("scan_help_read", value)
	elseif last then
		return PDC.text(last.key, last.read, last.total)
	elseif not PDC.running and PDC.agreed() then
		return PDC.text("hint_inactive")
	end
	return ""
end

local DOT_COLORS = {
	run = { 0.30, 0.88, 0.46, 1 },
	always = { 0.30, 0.88, 0.46, 1 },
	combat = { 0.96, 0.78, 0.22, 1 },
	restricted = { 0.96, 0.78, 0.22, 1 },
	locked = { 0.92, 0.28, 0.28, 1 },
	hold = { 0.56, 0.72, 0.94, 1 },
	off_consented = { 0.62, 0.63, 0.68, 1 },
	off = { 0.46, 0.47, 0.52, 0.95 },
}

local DIFFICULTY_ACCENTS = {
	[1] = { 0.94, 0.56, 0.18, 0.96 }, -- Optimal (Orange)
	[2] = { 0.92, 0.78, 0.24, 0.96 }, -- Medium (Yellow)
	[3] = { 0.34, 0.80, 0.46, 0.96 }, -- Easy (Green)
	[4] = { 0.52, 0.54, 0.60, 0.85 }, -- Unknown
}

local PART_COLORS = {
	ready = { pip = { 0.34, 0.84, 0.48, 1 }, text = { 0.94, 0.93, 0.88 } },
	missing = { pip = { 0.94, 0.64, 0.22, 1 }, text = { 0.96, 0.84, 0.62 } },
	unknown = { pip = { 0.52, 0.54, 0.60, 1 }, text = { 0.70, 0.72, 0.76 } },
}

-- UTF-8 character counter and deterministic fallback line-wrap estimator so
-- layout never clips or overlaps even before the client finishes a paint pass.
local function utf8Len(text)
	if not text or text == "" then return 0 end
	local clean = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
	local count = 0
	for index = 1, #clean do
		local b = clean:byte(index)
		if b < 128 or b >= 192 then
			count = count + 1
		end
	end
	return count
end

local function estimateHeight(text, width, lineH, charW)
	if not text or text == "" then
		return 0
	end
	lineH = lineH or 13
	charW = charW or 6.3
	local cols = math.max(10, math.floor((width or 300) / charW))
	local totalLines = 0
	for paragraph in (text .. "\n"):gmatch("(.-)\n") do
		local chars = utf8Len(paragraph)
		if chars <= 0 then
			totalLines = totalLines + 1
		else
			totalLines = totalLines + math.max(1, math.ceil(chars / cols))
		end
	end
	return totalLines * lineH
end

local function measureString(fs, width, lineH, charW)
	if not fs then return 0 end
	fs:SetWidth(math.max(40, width))
	local text = fs:GetText() or fs.text or ""
	if text == "" then return 0 end
	local est = estimateHeight(text, width, lineH, charW)
	local real = fs:GetStringHeight()
	if type(real) == "number" and real > 0 then
		return math.max(lineH or 13, math.ceil(math.max(real, est * 0.75)))
	end
	return est
end

function Companion.refreshLauncher()
	local launcher = Companion.launcher
	local mode = PDC.collectorMode()
	local c = DOT_COLORS[mode] or DOT_COLORS.off
	if launcher and launcher.dot then
		launcher.dot:SetColorTexture(c[1], c[2], c[3], c[4])
		launcher.mode = mode
	end
	local main = Companion.frame
	if main and main.headerDot then
		main.headerDot:SetColorTexture(c[1], c[2], c[3], c[4])
		main.collectorDot:SetColorTexture(c[1], c[2], c[3], c[4])
		main.headerState:SetText(PDC.text("header_mode_" .. mode))
		main.headerState:SetTextColor(c[1], c[2], c[3])
	end
end

local function ensurePartRow(main, index)
	local row = main.partRows[index]
	if row then return row end
	row = {}
	row.pip = main.host:CreateTexture(nil, "OVERLAY")
	row.pip:SetSize(5, 5)
	row.label = main.host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.label:SetJustifyH("LEFT")
	row.label:SetJustifyV("TOP")
	row.label:SetWordWrap(true)
	main.partRows[index] = row
	return row
end

local function buttonHeight(button, width)
	return math.max(24, measureString(button.label, width - 12, 12, 6.4) + 10)
end

local function updateScrollbar(main)
	if not main or not main.scroll then return end
	local range = main.scroll:GetVerticalScrollRange()
	if type(range) ~= "number" then
		local viewH = math.max(80, (main:GetHeight() or main.height or 460) - HEADER_H - (main.footerHeight or FOOTER_H))
		range = math.max(0, (main.contentHeight or 0) - viewH)
	end
	local current = main.scroll:GetVerticalScroll() or 0
	if current > range then
		current = range
		main.scroll:SetVerticalScroll(current)
	end
	if range <= 1 then
		if current ~= 0 then main.scroll:SetVerticalScroll(0) end
		main.scrollTrack:Hide()
		main.scrollThumb:Hide()
		return
	end
	main.scrollTrack:Show()
	main.scrollThumb:Show()
	local trackH = math.max(40, (main:GetHeight() or main.height or 460) - HEADER_H - (main.footerHeight or FOOTER_H) - 12)
	local contentH = math.max(trackH + range, 1)
	local thumbH = math.max(24, math.min(trackH - 8, math.floor(trackH * (trackH / contentH))))
	local travel = math.max(0, trackH - thumbH)
	local offset = range > 0 and math.floor(travel * (current / range) + 0.5) or 0
	main.scrollThumb:ClearAllPoints()
	main.scrollThumb:SetPoint("TOPRIGHT", -6, -(HEADER_H + 6 + offset))
	main.scrollThumb:SetSize(4, thumbH)
end

-- Positions every visible card, well, button and FontString dynamically from
-- actual wrapped heights so nothing overlaps or clips at any viewport size.
function Companion.layout()
	local main = Companion.frame
	if not main then return end
	local width = math.max(MIN_W, math.min(MAX_W, math.floor((main:GetWidth() or main.width or DEFAULT_W) + 0.5)))
	local cardW = width - OUTER_X * 2
	local innerX = OUTER_X + CARD_PAD
	local innerW = cardW - CARD_PAD * 2
	local y = 8 -- content coordinates start below the sticky header

	-- Header title & right status pill adapt to narrow widths.
	local pillW = width < 390 and 112 or 132
	main.headerPill:ClearAllPoints()
	main.headerPill:SetPoint("TOPRIGHT", -12, -10)
	main.headerPill:SetSize(pillW, 22)
	main.title:ClearAllPoints()
	main.title:SetPoint("TOPLEFT", 46, -7)
	main.title:SetPoint("BOTTOMRIGHT", -(pillW + 20), 7)

	-- 1. Cooking Progress Card (+ state-only mode when paused or not learned).
	local cookTop = y
	local cy = cookTop + CARD_PAD
	if main.stateMode then
		local switchW = math.min(158, math.max(118, math.floor(innerW * 0.42)))
		local narrowHead = innerW < 310
		main.cookingHeader:ClearAllPoints()
		main.cookingHeader:SetPoint("TOPLEFT", innerX, -cy)
		main.cookingHeader:SetWidth(narrowHead and innerW or (innerW - switchW - 8))
		main.cookingHeader:Show()
		main.recipeSwitch:ClearAllPoints()
		if narrowHead then
			cy = cy + 18
			main.recipeSwitch:SetPoint("TOPLEFT", innerX, -cy)
			main.recipeSwitch:SetSize(innerW, buttonHeight(main.recipeSwitch, innerW))
		else
			main.recipeSwitch:SetPoint("TOPLEFT", innerX + innerW - switchW, -(cy - 3))
			main.recipeSwitch:SetSize(switchW, buttonHeight(main.recipeSwitch, switchW))
		end
		cy = cy + (main.recipeSwitch:GetHeight() or main.recipeSwitch.height or 24) + 4
		main.body:ClearAllPoints()
		main.body:SetPoint("TOPLEFT", innerX, -cy)
		local bodyH = math.max(18, measureString(main.body, innerW, 14, 6.4))
		main.body:SetSize(innerW, bodyH)
		cy = cy + bodyH + CARD_PAD
		main.cookingCard:ClearAllPoints()
		main.cookingCard:SetPoint("TOPLEFT", OUTER_X, -cookTop)
		main.cookingCard:SetSize(cardW, cy - cookTop)
		main.cookingCard:Show()
		y = cy + 8
	else
		main.cookingHeader:Hide()
		local pctShown = main.skillPct:IsShown()
		local pctW = pctShown and 48 or 0
		main.skillText:ClearAllPoints()
		main.skillText:SetPoint("TOPLEFT", innerX, -cy)
		local skillH = math.max(16, measureString(main.skillText, innerW - pctW - (pctShown and 8 or 0), 15, 6.8))
		if pctShown then
			main.skillPct:ClearAllPoints()
			main.skillPct:SetPoint("TOPLEFT", innerX + innerW - pctW, -(cy + 1))
			main.skillPct:SetWidth(pctW)
		end
		cy = cy + skillH + 6
		if main.progressBar:IsShown() then
			main.progressBar:ClearAllPoints()
			main.progressBar:SetPoint("TOPLEFT", innerX, -cy)
			main.progressBar:SetSize(innerW, 8)
			local v = lastView
			local ratio = v and v.skill and v.skill.now and v.skill.max and v.skill.max > 0 and (v.skill.now / v.skill.max) or nil
			local targetRatio = v and v.step and v.step.target and v.skill.max and v.skill.max > 0 and (v.step.target / v.skill.max) or nil
			PDC.Window.setProgress(main.progressBar, ratio, targetRatio, v and v.full)
			cy = cy + 14
		end
		if main.capText:IsShown() then
			main.capText:ClearAllPoints()
			main.capText:SetPoint("TOPLEFT", innerX, -cy)
			local capH = math.max(14, measureString(main.capText, innerW, 13, 6.3))
			cy = cy + capH + 4
		end
		if main.knownText:IsShown() then
			main.knownText:ClearAllPoints()
			main.knownText:SetPoint("TOPLEFT", innerX, -cy)
			local knownH = math.max(14, measureString(main.knownText, innerW, 13, 6.3))
			cy = cy + knownH
		end
		cy = cy + CARD_PAD
		main.cookingCard:ClearAllPoints()
		main.cookingCard:SetPoint("TOPLEFT", OUTER_X, -cookTop)
		main.cookingCard:SetSize(cardW, cy - cookTop)
		main.cookingCard:Show()
		y = cy + 8

		-- 2. Next Recipe Hero Card.
		local recTop = y
		local ry = recTop + CARD_PAD
		local rx = innerX + 2
		local rw = innerW - 2
		local switchW = math.min(162, math.max(124, math.floor(rw * 0.43)))
		local stackHeader = rw < 340
		if main.hasActiveStep then
			main.recipeLabel:Hide()
			main.stepTitle:ClearAllPoints()
			main.stepTitle:SetPoint("TOPLEFT", rx, -ry)
			local titleAvail = stackHeader and rw or (rw - switchW - 10)
			local stepH = math.max(18, measureString(main.stepTitle, titleAvail, 15, 6.9))
			main.recipeSwitch:ClearAllPoints()
			if stackHeader then
				ry = ry + stepH + 6
				main.recipeSwitch:SetPoint("TOPLEFT", rx, -ry)
				local switchH = buttonHeight(main.recipeSwitch, rw)
				main.recipeSwitch:SetSize(rw, switchH)
				ry = ry + switchH + 6
			else
				main.recipeSwitch:SetPoint("TOPLEFT", rx + rw - switchW, -(ry - 2))
				local switchH = buttonHeight(main.recipeSwitch, switchW)
				main.recipeSwitch:SetSize(switchW, switchH)
				ry = ry + math.max(stepH, switchH) + 8
			end
			main.chanceText:ClearAllPoints()
			main.chanceText:SetPoint("TOPLEFT", rx, -ry)
			local chanceH = math.max(14, measureString(main.chanceText, rw, 13, 6.3))
			ry = ry + chanceH + 4

			main.craftsText:ClearAllPoints()
			main.craftsText:SetPoint("TOPLEFT", rx, -ry)
			local craftsH = math.max(14, measureString(main.craftsText, rw, 13, 6.3))
			ry = ry + craftsH + 8

			-- Recessed ingredients well.
			local wellTop = ry
			local wy = wellTop + 7
			local wx = rx + 8
			local ww = rw - 16
			main.partsHeader:ClearAllPoints()
			main.partsHeader:SetPoint("TOPLEFT", wx, -wy)
			local ph = math.max(14, measureString(main.partsHeader, ww, 13, 6.3))
			wy = wy + ph + 4
			for index = 1, main.activePartCount or 0 do
				local row = main.partRows[index]
				row.pip:ClearAllPoints()
				row.pip:SetPoint("TOPLEFT", wx + 1, -(wy + 4))
				row.pip:Show()
				row.label:ClearAllPoints()
				row.label:SetPoint("TOPLEFT", wx + 11, -wy)
				local rh = math.max(14, measureString(row.label, ww - 11, 13, 6.3))
				row.label:Show()
				wy = wy + rh + 3
			end
			wy = wy + 5
			main.partsWell:ClearAllPoints()
			main.partsWell:SetPoint("TOPLEFT", rx, -wellTop)
			main.partsWell:SetSize(rw, wy - wellTop)
			main.partsWell:Show()
			ry = wy + 8

			main.costRule:ClearAllPoints()
			main.costRule:SetPoint("TOPLEFT", rx, -ry)
			main.costRule:SetSize(rw, 1)
			main.costRule:Show()
			ry = ry + 7
			main.costPip:ClearAllPoints()
			main.costPip:SetPoint("TOPLEFT", rx + 1, -(ry + 4))
			main.costPip:Show()
			main.costText:ClearAllPoints()
			main.costText:SetPoint("TOPLEFT", rx + 11, -ry)
			local costH = math.max(14, measureString(main.costText, rw - 11, 13, 6.3))
			main.costHit:ClearAllPoints()
			main.costHit:SetPoint("TOPLEFT", rx, -(ry - 2))
			main.costHit:SetSize(rw, costH + 4)
			main.costHit:Show()
			ry = ry + costH + CARD_PAD
		else
			main.recipeLabel:ClearAllPoints()
			main.recipeLabel:SetPoint("TOPLEFT", rx, -ry)
			main.recipeLabel:SetWidth(stackHeader and rw or (rw - switchW - 10))
			main.recipeLabel:Show()
			main.recipeSwitch:ClearAllPoints()
			if stackHeader then
				ry = ry + 18
				main.recipeSwitch:SetPoint("TOPLEFT", rx, -ry)
				local switchH = buttonHeight(main.recipeSwitch, rw)
				main.recipeSwitch:SetSize(rw, switchH)
				ry = ry + switchH + 4
			else
				main.recipeSwitch:SetPoint("TOPLEFT", rx + rw - switchW, -(ry - 2))
				local switchH = buttonHeight(main.recipeSwitch, switchW)
				main.recipeSwitch:SetSize(switchW, switchH)
				ry = ry + switchH + 4
			end
			main.emptyText:ClearAllPoints()
			main.emptyText:SetPoint("TOPLEFT", rx, -ry)
			local emptyH = math.max(16, measureString(main.emptyText, rw, 14, 6.3))
			main.emptyText:SetSize(rw, emptyH)
			ry = ry + emptyH + CARD_PAD
		end
		main.recipeCard:ClearAllPoints()
		main.recipeCard:SetPoint("TOPLEFT", OUTER_X, -recTop)
		main.recipeCard:SetSize(cardW, ry - recTop)
		main.recipeCard:Show()
		y = ry + 8

		-- 3. Alternative & Training Card (when present).
		if main.altCard:IsShown() then
			local altTop = y
			local ay = altTop + 8
			local ax = innerX + 2
			local aw = innerW - 2
			if main.altText:IsShown() then
				main.altText:ClearAllPoints()
				main.altText:SetPoint("TOPLEFT", ax, -ay)
				local ah = math.max(14, measureString(main.altText, aw, 13, 6.3))
				ay = ay + ah
			end
			if main.offerText:IsShown() then
				if main.altText:IsShown() then
					ay = ay + 6
					main.altRule:ClearAllPoints()
					main.altRule:SetPoint("TOPLEFT", ax, -ay)
					main.altRule:SetSize(aw, 1)
					main.altRule:Show()
					ay = ay + 7
				else
					main.altRule:Hide()
				end
				if main.locationToggle and main.locationToggle:IsShown() then
					local locW = math.min(138, aw)
					local locH = buttonHeight(main.locationToggle, locW)
					main.locationToggle:ClearAllPoints()
					main.locationToggle:SetPoint("TOPLEFT", ax, -ay)
					main.locationToggle:SetSize(locW, locH)
					ay = ay + locH + 6
				end
				main.offerText:ClearAllPoints()
				main.offerText:SetPoint("TOPLEFT", ax, -ay)
				local oh = math.max(14, measureString(main.offerText, aw, 13, 6.3))
				ay = ay + oh
			else
				main.altRule:Hide()
				if main.locationToggle then main.locationToggle:Hide() end
			end
			ay = ay + 8
			main.altCard:ClearAllPoints()
			main.altCard:SetPoint("TOPLEFT", OUTER_X, -altTop)
			main.altCard:SetSize(cardW, ay - altTop)
			y = ay + 8
		end
	end

	-- 4. Gold Section Divider.
	main.divider:ClearAllPoints()
	main.divider:SetPoint("TOPLEFT", OUTER_X + 2, -y)
	main.divider:SetPoint("TOPRIGHT", -(OUTER_X + 2), -y)
	main.divider:SetHeight(1)
	y = y + 9

	-- 5. Compact Collapsible Collector Session Card.
	local colTop = y
	local ky = colTop + CARD_PAD
	local foldW = math.min(118, math.max(98, math.floor(innerW * 0.29)))
	main.collectorDot:ClearAllPoints()
	main.collectorDot:SetPoint("TOPLEFT", innerX, -(ky + 4))
	main.collectorTitle:ClearAllPoints()
	main.collectorTitle:SetPoint("TOPLEFT", innerX + 13, -(ky + 1))
	local titleH = math.max(14, measureString(main.collectorTitle, math.max(80, innerW - foldW - 20), 13, 6.3))
	main.collectorToggle:ClearAllPoints()
	main.collectorToggle:SetPoint("TOPLEFT", innerX + innerW - foldW, -(ky - 2))
	local foldH = buttonHeight(main.collectorToggle, foldW)
	main.collectorToggle:SetSize(foldW, foldH)
	ky = ky + math.max(titleH, foldH) + 5

	main.status:ClearAllPoints()
	main.status:SetPoint("TOPLEFT", innerX, -ky)
	main.status:SetPoint("TOPRIGHT", -innerX, -ky)
	local statusH = math.max(28, measureString(main.status, innerW, 13, 6.3))
	ky = ky + statusH + 7

	local gap = 8
	local btnW = math.floor((innerW - gap) / 2)
	main.collect:ClearAllPoints()
	main.collect:SetPoint("TOPLEFT", innerX, -ky)
	local rightW = innerW - btnW - gap
	local firstH = math.max(buttonHeight(main.collect, btnW), buttonHeight(main.details, rightW))
	main.collect:SetSize(btnW, firstH)
	main.details:ClearAllPoints()
	main.details:SetPoint("TOPLEFT", innerX + btnW + gap, -ky)
	main.details:SetSize(rightW, firstH)
	ky = ky + firstH + 4

	main.always:ClearAllPoints()
	main.always:SetPoint("TOPLEFT", innerX, -ky)
	local secondH = math.max(buttonHeight(main.always, btnW), buttonHeight(main.scan, rightW))
	main.always:SetSize(btnW, secondH)
	main.scan:ClearAllPoints()
	main.scan:SetPoint("TOPLEFT", innerX + btnW + gap, -ky)
	main.scan:SetSize(rightW, secondH)
	ky = ky + secondH + 6

	if not PDC.locked then
		if sourcesOpen then
			main.sourcesSummary:Hide()
			local swTop = ky
			local sy = swTop + 6
			main.sources:ClearAllPoints()
			main.sources:SetPoint("TOPLEFT", innerX + 6, -sy)
			main.sources:SetPoint("TOPRIGHT", -(innerX + 6), -sy)
			main.sources:Show()
			local srcH = math.max(9 * 13, measureString(main.sources, innerW - 12, 13, 6.2))
			sy = sy + srcH + 6
			main.sourcesWell:ClearAllPoints()
			main.sourcesWell:SetPoint("TOPLEFT", innerX, -swTop)
			main.sourcesWell:SetSize(innerW, sy - swTop)
			main.sourcesWell:Show()
			ky = sy + 6
		else
			main.sources:Hide()
			main.sourcesWell:Hide()
			main.sourcesSummary:ClearAllPoints()
			main.sourcesSummary:SetPoint("TOPLEFT", innerX + 2, -ky)
			main.sourcesSummary:SetWidth(innerW - 4)
			main.sourcesSummary:Show()
			local sumH = math.max(14, measureString(main.sourcesSummary, innerW - 4, 13, 6.2))
			ky = ky + sumH + 4
		end
	else
		main.sources:Hide()
		main.sourcesWell:Hide()
		main.sourcesSummary:Hide()
	end

	local adviceText = main.advice:GetText() or main.advice.text or ""
	main.advice:ClearAllPoints()
	main.advice:SetPoint("TOPLEFT", innerX, -ky)
	main.advice:SetPoint("TOPRIGHT", -innerX, -ky)
	if adviceText ~= "" then
		main.advice:Show()
		local advH = math.max(16, measureString(main.advice, innerW, 13, 6.3))
		ky = ky + advH + 4
	elseif sourcesOpen then
		-- Reserve clean room at bottom of unfolded drawer so sudden filter/scan hints never jump.
		main.advice:Show()
		ky = ky + 28
	else
		main.advice:Hide()
	end

	ky = ky + CARD_PAD - 2
	main.collectorCard:ClearAllPoints()
	main.collectorCard:SetPoint("TOPLEFT", OUTER_X, -colTop)
	main.collectorCard:SetSize(cardW, ky - colTop)
	main.collectorCard:Show()

	local contentBottom = ky + 10
	main.contentHeight = contentBottom

	-- The complete guide path remains visible, including the longer narrow-width wrapping.
	local closeW = width < 380 and 84 or 98
	local moreW = math.max(120, width - OUTER_X * 2 - closeW - 28)
	local moreH = measureString(main.more, moreW, 13, 6.3)
	local footerH = math.max(FOOTER_H, moreH + 24)
	main.footerHeight = footerH
	main.footer:SetHeight(footerH - 5)
	main.scroll:ClearAllPoints()
	main.scroll:SetPoint("TOPLEFT", 0, -HEADER_H)
	main.scroll:SetPoint("BOTTOMRIGHT", 0, footerH)
	main.scrollTrack:ClearAllPoints()
	main.scrollTrack:SetPoint("TOPRIGHT", -6, -(HEADER_H + 6))
	main.scrollTrack:SetPoint("BOTTOMRIGHT", -6, footerH + 6)
	if not userResized then
		local desiredH = math.max(AUTO_MIN_H, math.min(AUTO_MAX_H, contentBottom + HEADER_H + footerH))
		local currentH = math.floor((main:GetHeight() or main.height or 0) + 0.5)
		if currentH ~= desiredH then
			main.autoSizing = true
			main:SetSize(width, desiredH)
			main.autoSizing = false
		end
	end

	main.content:SetSize(width, contentBottom)
	main.host:SetSize(width, contentBottom)

	-- Footer anchors adjust cleanly to narrow or wide widths.
	main.more:ClearAllPoints()
	main.more:SetPoint("BOTTOMLEFT", OUTER_X, 9)
	main.more:SetWidth(moreW)
	main.close:ClearAllPoints()
	main.close:SetPoint("BOTTOMRIGHT", -20, 11)
	main.close:SetSize(closeW, 22)

	updateScrollbar(main)
end

-- Collector notifications only repaint these controls, never the cooking data.
function Companion.refreshCollector()
	Companion.refreshLauncher()
	local main = Companion.frame
	if not main or not main:IsShown() then return end
	local Win = PDC.Window
	main.collect:SetText(PDC.text(PDC.running and "collect_stop" or "collect_start"))
	main.collect:SetEnabled(not PDC.locked)
	Win.styleButton(main.collect, PDC.running and "active" or "gold")

	main.always:SetText(PDC.text(PDC.always() and "always_on" or "always_off"))
	main.always:SetEnabled(not PDC.locked)
	Win.styleButton(main.always, PDC.always() and "active" or "slate")

	local scan, value = "none", nil
	if not PDC.locked then
		scan, value = PDC.Auction.scanState()
	end
	main.scan:SetText(PDC.text("scan_" .. scan, value))
	local scanActive = scan == "ready" or scan == "ask"
	main.scan:SetEnabled(scanActive)
	Win.styleButton(main.scan, scan == "ask" and "warn" or scan == "ready" and "gold" or "slate")

	main.collectorToggle:SetText(PDC.text(sourcesOpen and "sources_collapse" or "sources_expand", #SOURCES))
	main.collectorToggle:SetEnabled(not PDC.locked)
	Win.styleButton(main.collectorToggle, sourcesOpen and "gold" or "slate")

	if PDC.locked then
		main.status:SetText(PDC.lockText)
		main.status:SetTextColor(0.95, 0.56, 0.56)
		main.sources:SetText("")
		main.sourcesSummary:SetText("")
		main.advice:SetText("")
		Companion.layout()
		return
	end
	local text, storedTotal = sourceLines()
	local freshTotal = sessionFreshTotal()
	main.sources:SetText(text)
	main.sourcesSummary:SetText(PDC.text("sources_summary", storedTotal, freshTotal))
	main.advice:SetText(adviceLine(scan, value))
	local detail = PDC.busy() and "work_pending" or PDC.interrupted and "work_partial" or "work_idle"
	local session = PDC.Capture.session
	local line1 = PDC.text("collect_status", Win.stateText(), PDC.Queue.size) .. "   ·   " .. modeDetail()
	local line2 = PDC.text(detail) .. "   ·   " .. PDC.text("session_summary", freshTotal, session.skipped, session.secret)
	main.status:SetText(line1 .. "\n" .. line2)
	main.status:SetTextColor(0.90, 0.88, 0.82)
	Companion.layout()
end

local function refreshRecipeButton(main)
	if not main or not main.recipeSwitch then
		return
	end
	if #ranked > 1 then
		local active = activeIndexOf(ranked) or 1
		main.recipeSwitch:SetText(PDC.text("button_recipe", active, #ranked))
		main.recipeSwitch:SetEnabled(true)
		PDC.Window.styleButton(main.recipeSwitch, "gold")
	elseif #ranked == 1 then
		main.recipeSwitch:SetText(PDC.text("button_recipe_one"))
		main.recipeSwitch:SetEnabled(false)
		PDC.Window.styleButton(main.recipeSwitch, "slate")
	else
		main.recipeSwitch:SetText(PDC.text("button_recipe_none"))
		main.recipeSwitch:SetEnabled(false)
		PDC.Window.styleButton(main.recipeSwitch, "slate")
	end
end

local function hideRecipeDetails(main)
	main.hasActiveStep = false
	main.activePartCount = 0
	main.stepTitle:SetText("")
	main.stepTitle:Hide()
	main.chanceText:SetText("")
	main.chanceText:Hide()
	main.craftsText:SetText("")
	main.craftsText:Hide()
	main.partsHeader:SetText("")
	main.partsHeader:Hide()
	main.partsWell:Hide()
	for _, row in ipairs(main.partRows) do
		row.pip:Hide()
		row.label:SetText("")
		row.label:Hide()
	end
	main.costRule:Hide()
	main.costPip:Hide()
	main.costText:SetText("")
	main.costText:Hide()
	main.costHit:Hide()
	PDC.Window.hideOwnedTooltip(main.costHit, main.costHit.tipBlock)
	main.emptyText:SetText("")
	main.emptyText:Hide()
end

local function showStateOnly(main, text, isAlert)
	local T = PDC.Window.THEME
	main.stateMode = true
	hideRecipeDetails(main)
	main.skillText:SetText("")
	main.skillText:Hide()
	main.skillPct:SetText("")
	main.skillPct:Hide()
	main.progressBar:Hide()
	main.capText:SetText("")
	main.capText:Hide()
	main.knownText:SetText("")
	main.knownText:Hide()
	main.recipeLabel:Hide()
	main.recipeCard:Hide()
	main.altText:SetText("")
	main.altText:Hide()
	main.altRule:Hide()
	if main.locationToggle then main.locationToggle:Hide() end
	main.offerText:SetText("")
	main.offerText:Hide()
	main.altCard:Hide()
	main.body:SetText(text)
	if isAlert then
		main.body:SetTextColor(T.amber[1], T.amber[2], T.amber[3])
		PDC.Window.setCardAccent(main.cookingCard, T.amber[1], T.amber[2], T.amber[3], 0.95)
	else
		main.body:SetTextColor(T.parchment[1], T.parchment[2], T.parchment[3])
		PDC.Window.setCardAccent(main.cookingCard, nil)
	end
	main.body:Show()
end

function Companion.refresh()
	local main = Companion.frame
	if not main or not main:IsShown() then
		return
	end
	local T = PDC.Window.THEME
	local reason = (combatHold and "combat") or PDC.blocked or Gate.reason()
	if reason then
		ranked = {}
		lastView = nil
		showStateOnly(main, PDC.text("state_" .. reason), true)
		refreshRecipeButton(main)
		Companion.layout()
		return
	end
	local ok, view = pcall(buildView)
	if not ok or not view then
		ranked = {}
		lastView = nil
		main.title:SetText("PLUS Companion: " .. PDC.text("cooking"))
		showStateOnly(main, PDC.text("unknown"), false)
		refreshRecipeButton(main)
		Companion.layout()
		return
	end
	lastView = view
	main.title:SetText("PLUS Companion: " .. (view.skill.name or PDC.text("cooking")))

	if not sourcesTouched then
		local wantOpen = view.skill.none == true
		if sourcesOpen ~= wantOpen then
			sourcesOpen = wantOpen
			main.collectorToggle:SetText(PDC.text(sourcesOpen and "sources_collapse" or "sources_expand", #SOURCES))
			PDC.Window.styleButton(main.collectorToggle, sourcesOpen and "gold" or "slate")
		end
	end

	if view.skill.none then
		showStateOnly(main, view.noneText, false)
		refreshRecipeButton(main)
		Companion.layout()
		return
	end

	main.stateMode = false
	PDC.Window.setCardAccent(main.cookingCard, nil)
	main.skillText:SetText(view.skillLine or "")
	main.skillText:SetTextColor(T.goldTitle[1], T.goldTitle[2], T.goldTitle[3])
	main.skillText:Show()

	if view.skill.now and view.skill.max and view.skill.max > 0 then
		local pct = math.floor((view.skill.now / view.skill.max) * 100 + 0.5)
		main.skillPct:SetText(PDC.text("skill_pct", pct))
		if view.full then
			main.skillPct:SetTextColor(T.emerald[1], T.emerald[2], T.emerald[3])
		else
			main.skillPct:SetTextColor(T.goldLabel[1], T.goldLabel[2], T.goldLabel[3])
		end
		main.skillPct:Show()
		main.progressBar:Show()
	else
		main.skillPct:SetText("")
		main.skillPct:Hide()
		main.progressBar:Hide()
	end

	if view.capLine then
		main.capText:SetText(view.capLine)
		main.capText:SetTextColor(0.56, 0.88, 0.66)
		main.capText:Show()
	else
		main.capText:SetText("")
		main.capText:Hide()
	end

	local knownSummary = view.knownLine or ""
	if view.unlearnedLine then
		knownSummary = knownSummary .. "   ·   " .. view.unlearnedLine
	end
	if view.skill.contextPaused then
		knownSummary = knownSummary .. "\n" .. PDC.text("guide_context_paused")
	end
	main.knownText:SetText(knownSummary)
	main.knownText:SetTextColor(T.parchment[1], T.parchment[2], T.parchment[3])
	main.knownText:Show()

	if view.step then
		main.emptyText:SetText("")
		main.emptyText:Hide()
		main.body:SetText(table.concat(view.lines, "\n"))
		main.body:Hide()
		main.hasActiveStep = true
		local accent = DIFFICULTY_ACCENTS[view.step.chance] or DIFFICULTY_ACCENTS[4]
		PDC.Window.setCardAccent(main.recipeCard, accent[1], accent[2], accent[3], accent[4])

		main.stepTitle:SetText(view.displayHeadline)
		main.stepTitle:SetTextColor(T.ivory[1], T.ivory[2], T.ivory[3])
		main.stepTitle:Show()

		main.chanceText:SetText(view.chanceLine)
		main.chanceText:SetTextColor(0.94, 0.87, 0.68)
		main.chanceText:Show()

		main.craftsText:SetText(view.craftsLine)
		if view.step.craftable and view.step.craftable > 0 then
			main.craftsText:SetTextColor(0.80, 0.95, 0.84)
		else
			main.craftsText:SetTextColor(T.parchment[1], T.parchment[2], T.parchment[3])
		end
		main.craftsText:Show()

		main.partsHeader:SetText(view.partsTitle)
		main.partsHeader:SetTextColor(T.goldLabel[1], T.goldLabel[2], T.goldLabel[3])
		main.partsHeader:Show()
		main.activePartCount = #view.parts
		for index, info in ipairs(view.parts) do
			local row = ensurePartRow(main, index)
			local c = PART_COLORS[info.state] or PART_COLORS.unknown
			row.pip:SetColorTexture(c.pip[1], c.pip[2], c.pip[3], c.pip[4])
			row.label:SetText(info.text)
			row.label:SetTextColor(c.text[1], c.text[2], c.text[3])
		end
		for index = #view.parts + 1, #main.partRows do
			main.partRows[index].pip:Hide()
			main.partRows[index].label:SetText("")
			main.partRows[index].label:Hide()
		end

		if view.costKnown then
			main.costPip:SetColorTexture(T.goldLabel[1], T.goldLabel[2], T.goldLabel[3], 1)
			main.costText:SetTextColor(0.92, 0.86, 0.66)
		else
			main.costPip:SetColorTexture(0.46, 0.48, 0.54, 1)
			main.costText:SetTextColor(T.muted[1], T.muted[2], T.muted[3])
		end
		main.costText:SetText(view.costLine)
		main.costText:Show()
	else
		hideRecipeDetails(main)
		PDC.Window.setCardAccent(main.recipeCard, 0.50, 0.44, 0.28, 0.65)
		main.emptyText:SetText(view.emptyStep or "")
		main.emptyText:SetTextColor(T.parchment[1], T.parchment[2], T.parchment[3])
		main.emptyText:Show()
		main.body:SetText(table.concat(view.lines, "\n"))
		main.body:Hide()
	end

	if view.altLine or view.offerLine then
		PDC.Window.setCardAccent(main.altCard, 0.60, 0.52, 0.28, 0.72)
		if view.altLine then
			main.altText:SetText(view.altLine)
			main.altText:SetTextColor(T.parchment[1], T.parchment[2], T.parchment[3])
			main.altText:Show()
		else
			main.altText:SetText("")
			main.altText:Hide()
		end
		if view.offerLine then
			main.offerText:SetText(view.offerLine)
			main.offerText:SetTextColor(T.goldLabel[1], T.goldLabel[2], T.goldLabel[3])
			main.offerText:Show()
			if main.locationToggle and PDC.GuideLocation then
				local locOn = PDC.GuideLocation.isEnabled()
				main.locationToggle:SetText(PDC.text(locOn and "button_location_on" or "button_location_off"))
				PDC.Window.styleButton(main.locationToggle, locOn and "active" or "slate")
				main.locationToggle:Show()
			end
		else
			main.offerText:SetText("")
			main.offerText:Hide()
			if main.locationToggle then main.locationToggle:Hide() end
		end
		main.altCard:Show()
	else
		main.altText:SetText("")
		main.altText:Hide()
		main.altRule:Hide()
		if main.locationToggle then main.locationToggle:Hide() end
		main.offerText:SetText("")
		main.offerText:Hide()
		main.altCard:Hide()
	end

	refreshRecipeButton(main)
	Companion.layout()
end

function Companion.toggleSources()
	if PDC.locked then return end
	sourcesOpen = not sourcesOpen
	sourcesTouched = true
	Companion.refreshCollector()
end

local function clearTooltipFlags(main)
	if not main or not main.tipOwners then return end
	for _, widget in ipairs(main.tipOwners) do
		widget.showingTooltip = nil
	end
end

local function hideAllTooltips(main)
	if not main or not main.tipOwners then return end
	local blockFn = function() return combatHold end
	for _, widget in ipairs(main.tipOwners) do
		PDC.Window.hideOwnedTooltip(widget, blockFn)
	end
end

local function plan()
	if planned then
		return
	end
	planned = true
	C_Timer.After(0.5, function()
		planned = false
		Companion.refresh()
	end)
end

function Companion.notifyMarket()
	if Companion.frame and Companion.frame:IsShown() and not combatHold and not PDC.blocked and not Gate.reason() then
		plan()
	end
end

local EVENTS = {
	BAG_UPDATE_DELAYED = plan,
	ITEM_DATA_LOAD_RESULT = plan,
	SKILL_LINES_CHANGED = plan,
	TRADE_SKILL_LIST_UPDATE = function()
		stale = true
		plan()
	end,
	NEW_RECIPE_LEARNED = function()
		reading, stale, selectedId = nil, true, nil
		plan()
	end,
	PLAYER_REGEN_DISABLED = function()
		combatHold = true
		local main = Companion.frame
		if main then
			clearTooltipFlags(main)
			ranked = {}
			lastView = nil
			showStateOnly(main, PDC.text("state_combat"), true)
			refreshRecipeButton(main)
			Companion.layout()
		end
	end,
	PLAYER_REGEN_ENABLED = function()
		combatHold = false
		plan()
	end,
	ADDON_RESTRICTION_STATE_CHANGED = plan,
}
Companion.EVENTS = EVENTS

local function build()
	local Win = PDC.Window
	local T = Win.THEME
	local main = Win.panel(DEFAULT_W, 520)
	main:SetPoint("RIGHT", -60, 20)
	main:SetResizable(true)
	main:SetResizeBounds(MIN_W, MIN_H, MAX_W, MAX_H)
	main.tipOwners = {}
	local isCombat = function() return combatHold end
	local function addTip(widget, titleKey, bodyKey, anchor, extraFn)
		Win.bindTooltip(widget, titleKey, bodyKey, isCombat, anchor, extraFn)
		main.tipOwners[#main.tipOwners + 1] = widget
	end

	-- The viewport is physically clipped between the sticky header and footer;
	-- scrolling never puts interactive controls under either of them.
	local scroll = CreateFrame("ScrollFrame", nil, main)
	scroll:SetPoint("TOPLEFT", 0, -HEADER_H)
	scroll:SetPoint("BOTTOMRIGHT", 0, FOOTER_H)
	scroll:SetClipsChildren(true)
	scroll:EnableMouseWheel(true)
	local content = CreateFrame("Frame", nil, scroll)
	content:SetSize(DEFAULT_W, 520)
	scroll:SetScrollChild(content)
	local baseLevel = scroll:GetFrameLevel() or 1
	content:SetFrameLevel(baseLevel + 1)

	-- Visual cards live on content; interactive widgets & text live on host
	-- above the cards in unified coordinates.
	local host = CreateFrame("Frame", nil, content)
	host:SetPoint("TOPLEFT", 0, 0)
	host:SetSize(DEFAULT_W, 520)
	host:SetFrameLevel(baseLevel + 4)
	main.scroll, main.content, main.host = scroll, content, host

	-- The client may update the scroll range after a child resize/paint pass.
	scroll:SetScript("OnScrollRangeChanged", function()
		if main.scrollTrack and main.scrollThumb then updateScrollbar(main) end
	end)
	scroll:SetScript("OnVerticalScroll", function()
		if main.scrollTrack and main.scrollThumb then updateScrollbar(main) end
	end)
	scroll:SetScript("OnMouseWheel", function(self, delta)
		local range = self:GetVerticalScrollRange() or 0
		if range <= 0 then return end
		local current = self:GetVerticalScroll() or 0
		local step = (delta or 0) > 0 and -28 or 28
		local nextPos = math.max(0, math.min(range, current + step))
		self:SetVerticalScroll(nextPos)
		updateScrollbar(main)
	end)

	main.scrollTrack = main:CreateTexture(nil, "OVERLAY")
	main.scrollTrack:SetPoint("TOPRIGHT", -6, -(HEADER_H + 6))
	main.scrollTrack:SetPoint("BOTTOMRIGHT", -6, FOOTER_H + 6)
	main.scrollTrack:SetWidth(4)
	main.scrollTrack:SetColorTexture(0.08, 0.08, 0.10, 0.80)
	main.scrollTrack:Hide()
	main.scrollThumb = main:CreateTexture(nil, "OVERLAY")
	main.scrollThumb:SetSize(4, 36)
	main.scrollThumb:SetColorTexture(0.76, 0.62, 0.26, 0.78)
	main.scrollThumb:Hide()

	-- Sticky Brand Header Bar.
	local header = CreateFrame("Frame", nil, main)
	header:SetPoint("TOPLEFT", 5, -5)
	header:SetPoint("TOPRIGHT", -5, -5)
	header:SetHeight(HEADER_H - 5)
	header:SetFrameLevel(baseLevel + 8)
	header.bg = header:CreateTexture(nil, "BACKGROUND")
	header.bg:SetPoint("TOPLEFT", 0, 0)
	header.bg:SetPoint("BOTTOMRIGHT", 0, 0)
	header.bg:SetColorTexture(0.070, 0.062, 0.048, 0.98)
	header.rule = header:CreateTexture(nil, "ARTWORK")
	header.rule:SetHeight(1)
	header.rule:SetPoint("BOTTOMLEFT", 7, 0)
	header.rule:SetPoint("BOTTOMRIGHT", -7, 0)
	header.rule:SetColorTexture(T.goldRule[1], T.goldRule[2], T.goldRule[3], T.goldRule[4])
	main.header = header

	main.logoFrame = Win.card(header, "hero")
	main.logoFrame:SetPoint("TOPLEFT", 7, -4)
	main.logoFrame:SetSize(26, 26)
	-- The card is a child frame above the header's texture layers. Paint the
	-- original icon ON the card instead of behind its opaque background.
	main.logo = main.logoFrame:CreateTexture(nil, "OVERLAY")
	main.logo:SetSize(22, 22)
	main.logo:SetPoint("TOPLEFT", 2, -2)
	main.logo:SetTexture(LOGO_PATH)
	main.logo:SetTexCoord(0.06, 0.94, 0.06, 0.94)

	main.title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	main.title:SetPoint("TOPLEFT", 46, -14)
	main.title:SetPoint("TOPRIGHT", -148, -14)
	main.title:SetJustifyH("LEFT")
	main.title:SetWordWrap(true)
	main.title:SetJustifyV("MIDDLE")
	main.title:SetTextColor(T.goldTitle[1], T.goldTitle[2], T.goldTitle[3])
	main.title:SetText("PLUS Companion: " .. PDC.text("cooking"))

	local pill = CreateFrame("Button", nil, header)
	pill:SetSize(132, 22)
	pill:SetPoint("TOPRIGHT", -12, -10)
	pill.bg = pill:CreateTexture(nil, "BACKGROUND")
	pill.bg:SetPoint("TOPLEFT", 0, 0)
	pill.bg:SetPoint("BOTTOMRIGHT", 0, 0)
	pill.bg:SetColorTexture(0.048, 0.052, 0.068, 0.95)
	pill.edges = Win.addBorder(pill, 0, { 0.52, 0.43, 0.22, 0.55 })
	main.headerDot = pill:CreateTexture(nil, "OVERLAY")
	main.headerDot:SetSize(7, 7)
	main.headerDot:SetPoint("LEFT", 7, 0)
	main.headerState = pill:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.headerState:SetPoint("LEFT", 18, 0)
	main.headerState:SetPoint("RIGHT", -6, 0)
	main.headerState:SetJustifyH("LEFT")
	main.headerState:SetWordWrap(false)
	pill:SetScript("OnClick", Companion.toggleSources)
	addTip(pill, "tip_fold_title", "tip_fold_body", "ANCHOR_BOTTOMLEFT")
	main.headerPill = pill

	-- Cards on content (FrameLevel baseLevel + 2).
	main.cookingCard = Win.card(content, "default")
	main.cookingCard:SetFrameLevel(baseLevel + 2)
	addTip(main.cookingCard, "tip_skill_title", "tip_skill_body", "ANCHOR_RIGHT")

	main.recipeCard = Win.card(content, "hero")
	main.recipeCard:SetFrameLevel(baseLevel + 2)
	main.partsWell = Win.card(content, "well")
	main.partsWell:SetFrameLevel(baseLevel + 3)

	main.altCard = Win.card(content, "subtle")
	main.altCard:SetFrameLevel(baseLevel + 2)

	main.collectorCard = Win.card(content, "default")
	main.collectorCard:SetFrameLevel(baseLevel + 2)
	main.sourcesWell = Win.card(content, "well")
	main.sourcesWell:SetFrameLevel(baseLevel + 3)

	-- Cooking Card widgets on host.
	main.cookingHeader = host:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.cookingHeader:SetJustifyH("LEFT")
	main.cookingHeader:SetWordWrap(false)
	main.cookingHeader:SetTextColor(T.goldLabel[1], T.goldLabel[2], T.goldLabel[3])
	main.cookingHeader:SetText(PDC.text("section_cooking"))

	main.skillText = host:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	main.skillText:SetJustifyH("LEFT")
	main.skillText:SetWordWrap(true)

	main.skillPct = host:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.skillPct:SetJustifyH("RIGHT")
	main.skillPct:SetWordWrap(false)

	main.progressBar = Win.progressBar(host, 8)

	main.capText = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.capText:SetJustifyH("LEFT")
	main.capText:SetWordWrap(true)

	main.knownText = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.knownText:SetJustifyH("LEFT")
	main.knownText:SetWordWrap(true)

	-- Next Recipe Hero Card widgets on host.
	main.recipeLabel = host:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.recipeLabel:SetJustifyH("LEFT")
	main.recipeLabel:SetWordWrap(false)
	main.recipeLabel:SetTextColor(T.goldLabel[1], T.goldLabel[2], T.goldLabel[3])
	main.recipeLabel:SetText(PDC.text("section_recipe"))

	local function hostButton(onClick, tone)
		local result = Win.button(host, 0, onClick, tone)
		result:ClearAllPoints()
		return result
	end

	main.recipeSwitch = hostButton(Companion.cycleRecipe, "slate")
	main.recipeSwitch:SetText(PDC.text("button_recipe_none"))
	main.recipeSwitch:SetEnabled(false)
	addTip(main.recipeSwitch, "tip_switch_title", "tip_switch_body", "ANCHOR_RIGHT", function()
		if #ranked < 2 then return nil end
		local active = activeIndexOf(ranked) or 1
		local out = {}
		for index = 1, math.min(#ranked, 6) do
			local item = ranked[index]
			local rName = item.name or PDC.text("step_name", item.id)
			local cName = PDC.text(CHANCES[item.chance])
			local prefix = index == active and "* " or "  "
			out[#out + 1] = {
				text = ("%s%d/%d  %s (%s)"):format(prefix, index, #ranked, rName, cName),
				r = index == active and 0.96 or 0.78,
				g = index == active and 0.86 or 0.78,
				b = index == active and 0.52 or 0.80,
			}
		end
		return out
	end)

	main.stepTitle = host:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	main.stepTitle:SetJustifyH("LEFT")
	main.stepTitle:SetWordWrap(true)

	main.chanceText = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.chanceText:SetJustifyH("LEFT")
	main.chanceText:SetWordWrap(true)

	main.craftsText = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.craftsText:SetJustifyH("LEFT")
	main.craftsText:SetWordWrap(true)

	main.partsHeader = host:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.partsHeader:SetJustifyH("LEFT")
	main.partsHeader:SetWordWrap(true)
	main.partRows = {}

	main.costRule = host:CreateTexture(nil, "ARTWORK")
	main.costRule:SetColorTexture(T.softRule[1], T.softRule[2], T.softRule[3], T.softRule[4])
	main.costPip = host:CreateTexture(nil, "OVERLAY")
	main.costPip:SetSize(5, 5)
	main.costText = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.costText:SetJustifyH("LEFT")
	main.costText:SetWordWrap(true)
	main.costHit = CreateFrame("Frame", nil, host)
	addTip(main.costHit, "tip_cost_title", "tip_cost_body", "ANCHOR_RIGHT")

	-- Empty recipe guidance FontString (inside Recipe card) and state-only body FontString.
	main.emptyText = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.emptyText:SetJustifyH("LEFT")
	main.emptyText:SetJustifyV("TOP")
	main.emptyText:SetWordWrap(true)

	main.body = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.body:SetJustifyH("LEFT")
	main.body:SetJustifyV("TOP")
	main.body:SetWordWrap(true)

	-- Alternative & Training Card widgets on host.
	main.altText = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.altText:SetJustifyH("LEFT")
	main.altText:SetWordWrap(true)
	main.altRule = host:CreateTexture(nil, "ARTWORK")
	main.altRule:SetColorTexture(T.softRule[1], T.softRule[2], T.softRule[3], T.softRule[4])
	main.altRule:Hide()
	main.locationToggle = hostButton(Companion.toggleLocation, "slate")
	main.locationToggle:SetText(PDC.text("button_location_off"))
	main.locationToggle:Hide()
	addTip(main.locationToggle, "tip_location_title", "tip_location_body", "ANCHOR_RIGHT")
	main.offerText = host:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.offerText:SetJustifyH("LEFT")
	main.offerText:SetWordWrap(true)

	-- Gold Divider.
	main.divider = host:CreateTexture(nil, "ARTWORK")
	main.divider:SetHeight(1)
	main.divider:SetColorTexture(T.goldRule[1], T.goldRule[2], T.goldRule[3], 0.45)

	-- Collapsible Collector Session Card widgets on host.
	main.collectorDot = host:CreateTexture(nil, "OVERLAY")
	main.collectorDot:SetSize(8, 8)
	main.collectorTitle = host:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.collectorTitle:SetJustifyH("LEFT")
	main.collectorTitle:SetWordWrap(true)
	main.collectorTitle:SetTextColor(T.goldLabel[1], T.goldLabel[2], T.goldLabel[3])
	main.collectorTitle:SetText(PDC.text("section_collector"))

	main.collectorToggle = hostButton(Companion.toggleSources, "slate")
	addTip(main.collectorToggle, "tip_fold_title", "tip_fold_body", "ANCHOR_RIGHT")

	main.status = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.status:SetJustifyH("LEFT")
	main.status:SetWordWrap(true)

	main.collect = hostButton(Win.toggleCollector, "gold")
	addTip(main.collect, "tip_collect_title", "tip_collect_body", "ANCHOR_RIGHT")

	main.details = hostButton(Win.show, "slate")
	main.details:SetText(PDC.text("button_status"))
	addTip(main.details, "tip_status_title", "tip_status_body", "ANCHOR_RIGHT")

	main.always = hostButton(function()
		-- A second click on the overview only returns to the explicit notice.
		-- The consent control on that separate dialog is the GUI confirmation.
		if PDC.askedAlways and not PDC.always() then
			Win.show()
		else
			PDC.toggleAlways()
		end
	end, "slate")
	addTip(main.always, "tip_always_title", "tip_always_body", "ANCHOR_RIGHT")

	main.scan = hostButton(function()
		PDC.Auction.scanClick()
	end, "slate")
	addTip(main.scan, "tip_scan_title", "tip_scan_body", "ANCHOR_RIGHT")

	main.sourcesSummary = host:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.sourcesSummary:SetJustifyH("LEFT")
	main.sourcesSummary:SetWordWrap(true)
	main.sourcesSummary:SetTextColor(0.76, 0.74, 0.68)

	main.sources = host:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.sources:SetJustifyH("LEFT")
	main.sources:SetWordWrap(true)
	main.sources:SetTextColor(0.86, 0.85, 0.80)

	main.advice = host:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.advice:SetJustifyH("LEFT")
	main.advice:SetWordWrap(true)
	main.advice:SetTextColor(T.goldLabel[1], T.goldLabel[2], T.goldLabel[3])

	-- Sticky Footer Bar.
	local footer = CreateFrame("Frame", nil, main)
	footer:SetPoint("BOTTOMLEFT", 5, 5)
	footer:SetPoint("BOTTOMRIGHT", -5, 5)
	footer:SetHeight(FOOTER_H - 5)
	footer:SetFrameLevel(baseLevel + 8)
	footer.bg = footer:CreateTexture(nil, "BACKGROUND")
	footer.bg:SetPoint("TOPLEFT", 0, 0)
	footer.bg:SetPoint("BOTTOMRIGHT", 0, 0)
	footer.bg:SetColorTexture(0.052, 0.052, 0.064, 0.98)
	footer.rule = footer:CreateTexture(nil, "ARTWORK")
	footer.rule:SetHeight(1)
	footer.rule:SetPoint("TOPLEFT", 7, 0)
	footer.rule:SetPoint("TOPRIGHT", -7, 0)
	footer.rule:SetColorTexture(T.softRule[1], T.softRule[2], T.softRule[3], T.softRule[4])
	main.footer = footer

	main.more = footer:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.more:SetPoint("BOTTOMLEFT", OUTER_X, 9)
	main.more:SetJustifyH("LEFT")
	main.more:SetWordWrap(true)
	if main.more.SetNonSpaceWrap then main.more:SetNonSpaceWrap(true) end
	main.more:SetTextColor(0.76, 0.72, 0.60)
	main.more:SetText(PDC.text("more"))

	main.close = Win.button(footer, DEFAULT_W - OUTER_X - 108, function()
		main:Hide()
	end, "slate")
	main.close:SetSize(98, 22)
	main.close:SetText(PDC.text("button_close"))

	-- Antique-gold corner resize grip.
	local grip = CreateFrame("Button", nil, footer)
	grip:SetSize(14, 14)
	grip:SetPoint("BOTTOMRIGHT", -3, 3)
	for index = 1, 3 do
		local bar = grip:CreateTexture(nil, "OVERLAY")
		bar:SetSize(3 * index + 1, 1)
		bar:SetPoint("BOTTOMRIGHT", -1, index * 3 - 1)
		bar:SetColorTexture(0.80, 0.66, 0.28, 0.72)
	end
	grip:SetScript("OnMouseDown", function(self, mouse)
		if mouse == "RightButton" then
			userResized = false
			main:SetWidth(DEFAULT_W)
			Companion.layout()
			return
		end
		hideAllTooltips(main)
		userResized = true
		main.sizingActive = true
		main:StartSizing("BOTTOMRIGHT")
	end)
	grip:SetScript("OnMouseUp", function()
		if main.sizingActive then
			main.sizingActive = false
			main:StopMovingOrSizing()
			Companion.layout()
		end
	end)
	addTip(grip, "tip_resize_title", "tip_resize_body", "ANCHOR_TOPLEFT")
	main.grip = grip

	main:SetScript("OnSizeChanged", function(self)
		if self.autoSizing then return end
		if self.sizingActive then
			userResized = true
		end
		Companion.layout()
	end)

	main:SetScript("OnShow", function()
		combatHold = false
		reading, stale, ranked, selectedId = nil, true, {}, nil
		for event in pairs(EVENTS) do
			if C_EventUtils.IsEventValid(event) then
				main:RegisterEvent(event)
			end
		end
		Companion.refresh()
		Companion.refreshCollector()
	end)
	main:SetScript("OnHide", function()
		hideAllTooltips(main)
		combatHold = false
		main.sizingActive = false
		reading, ranked, selectedId, lastView = nil, {}, nil, nil
		for event in pairs(EVENTS) do
			main:UnregisterEvent(event)
		end
	end)
	main:SetScript("OnEvent", function(_, event)
		EVENTS[event]()
	end)
	Companion.frame = main
end

function Companion.toggle()
	if not Safe.available() or not Gate.available() then
		PDC.say(PDC.text("companion_lock"))
		return
	end
	if not Companion.frame then
		build()
	end
	if Companion.frame:IsShown() then
		Companion.frame:Hide()
	else
		Companion.frame:Show()
	end
end

-- Minimap button with the actual golden PLUS logo and live Collector status dot.
local LAUNCHER_BACKDROP = {
	bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	tile = true, tileSize = 16, edgeSize = 10,
	insets = { left = 2, right = 2, top = 2, bottom = 2 },
}

local launcher = CreateFrame("Button", nil, UIParent, "BackdropTemplate")
launcher:SetSize(34, 34)
launcher:SetBackdrop(LAUNCHER_BACKDROP)
launcher:SetBackdropColor(0.06, 0.06, 0.08, 0.96)
if Minimap then
	launcher:SetPoint("TOP", Minimap, "BOTTOM", 0, -4)
else
	launcher:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -16, -170)
end
launcher:SetFrameStrata("MEDIUM")
launcher:SetClampedToScreen(true)
launcher:SetMovable(true)
launcher:EnableMouse(true)
launcher:RegisterForDrag("LeftButton")
launcher:SetScript("OnDragStart", function(self)
	if self.showingTooltip then
		self.showingTooltip = nil
		if GameTooltip and not combatHold and not PDC.blocked and not Gate.reason() and GameTooltip.IsOwned
			and Safe.flag(GameTooltip:IsOwned(self)) then
			GameTooltip:Hide()
		end
	end
	self:StartMoving()
end)
launcher:SetScript("OnDragStop", launcher.StopMovingOrSizing)
launcher.icon = launcher:CreateTexture(nil, "ARTWORK")
launcher.icon:SetPoint("TOPLEFT", 3, -3)
launcher.icon:SetPoint("BOTTOMRIGHT", -3, 3)
launcher.icon:SetTexture(LOGO_PATH)
launcher.icon:SetTexCoord(0.06, 0.94, 0.06, 0.94)
launcher.dotBg = launcher:CreateTexture(nil, "OVERLAY")
launcher.dotBg:SetSize(10, 10)
launcher.dotBg:SetPoint("BOTTOMRIGHT", -2, 2)
launcher.dotBg:SetColorTexture(0.04, 0.04, 0.06, 0.95)
launcher.dot = launcher:CreateTexture(nil, "OVERLAY")
launcher.dot:SetSize(8, 8)
launcher.dot:SetPoint("BOTTOMRIGHT", -3, 3)
launcher.logoPath = LOGO_PATH
launcher:SetScript("OnClick", Companion.toggle)
launcher:SetScript("OnEnter", function(self)
	if not GameTooltip or not Safe.available() or not Gate.available() or combatHold or PDC.blocked or Gate.reason() then
		return
	end
	self.showingTooltip = true
	GameTooltip:SetOwner(self, "ANCHOR_LEFT")
	GameTooltip:SetText(PDC.text("minimap_title"))
	GameTooltip:AddLine(PDC.text("minimap_state", modeDetail()), 1, 1, 1)
	if PDC.locked and PDC.lockText then
		GameTooltip:AddLine(PDC.lockText, 1, 0.5, 0.5)
	elseif PDC.running then
		local session = PDC.Capture.session
		GameTooltip:AddLine(PDC.text("session_summary", sessionFreshTotal(), session.skipped, session.secret), 0.85, 0.9, 1)
	end
	GameTooltip:AddLine(PDC.text("minimap_click"), 0.8, 0.8, 0.8)
	GameTooltip:Show()
end)
launcher:SetScript("OnLeave", function(self)
	if self.showingTooltip then
		self.showingTooltip = nil
		if GameTooltip and not combatHold and not PDC.blocked and not Gate.reason() and GameTooltip.IsOwned
			and Safe.flag(GameTooltip:IsOwned(self)) then
			GameTooltip:Hide()
		end
	end
end)
Companion.launcher = launcher
Companion.refreshLauncher()

SLASH_PLUSCOMPANION1 = "/pluscompanion"
SlashCmdList.PLUSCOMPANION = Companion.toggle
