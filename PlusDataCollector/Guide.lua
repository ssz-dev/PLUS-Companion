local _, PDC = ...
-- Local, read-only profession advice. The current-build/language shelf and
-- in-memory open profession snapshot are the only sources; this module neither
-- starts gathering nor records any position.
local Guide, Safe, Store = {}, PDC.Safe, PDC.Store
PDC.Guide = Guide

local MAX_CHAIN_DEPTH = 3
local MAX_CHAIN_NODES = 12

local function positive(value)
	local n = Safe.number(value)
	return n and n > 0 and n == math.floor(n) and n or nil
end

local function npcId(key)
	if type(key) ~= "string" then return nil end
	return Safe.id(tonumber(key:match("^npc:(%d+)$")))
end

local function displayName(record, id)
	return record and Safe.text(record.name, PDC.LIMITS.name) or PDC.text("guide_npc_id", id)
end

-- The old collector infers the NPC when a targeted dead creature can be
-- looted; a count is a co-observation, NOT a measured drop rate or spawn point.
function Guide.sources(item)
	local result = {}
	local loot = Store.get("loot", item)
	if not loot or loot.src ~= "loot" or type(loot.from) ~= "table" then return result end
	for source, times in pairs(loot.from) do
		local id, count = npcId(source), positive(times)
		if id and count then
			local npc = Store.get("npc", id)
			result[#result + 1] = { id = id, count = count, name = displayName(npc, id) }
		end
	end
	table.sort(result, function(a, b)
		if a.count ~= b.count then return a.count > b.count end
		return a.id < b.id
	end)
	return result
end

local function pickIntermediate(candidates, excludeRecipe)
	local eligible = {}
	for _, recipe in ipairs(candidates) do
		if recipe.id ~= excludeRecipe then
			eligible[#eligible + 1] = recipe
		end
	end
	if #eligible == 0 then
		return nil
	end
	table.sort(eligible, function(a, b)
		local da, db = a.disabled == true, b.disabled == true
		if da ~= db then return not da end
		local pa, pb = a.parts ~= nil and positive(a.qtyMin) ~= nil, b.parts ~= nil and positive(b.qtyMin) ~= nil
		if pa ~= pb then return pa end
		return a.id < b.id
	end)
	return eligible[1]
end

local function formatSubName(itemId, opts)
	if opts and opts.itemName then
		local name = opts.itemName(itemId)
		if name then return name end
	end
	return PDC.text("part_name", itemId)
end

local function explainChain(item, quantity, money, age, opts, visited, depth, budget)
	if not opts or type(opts.craftables) ~= "table" or depth > MAX_CHAIN_DEPTH then
		return nil
	end
	if visited[item] then
		return { PDC.text("guide_craft_cycle") }
	end
	local candidates = opts.craftables[item]
	if type(candidates) ~= "table" or #candidates == 0 then
		return nil
	end
	local recipe = pickIntermediate(candidates, opts.excludeRecipe)
	if not recipe then
		return nil
	end
	if budget.left <= 0 then return nil end
	budget.left = budget.left - 1
	local recipeName = recipe.name or PDC.text("step_name", recipe.id)
	if recipe.disabled then
		return { PDC.text("guide_craft_disabled", recipeName) }
	end
	local qtyMin = positive(recipe.qtyMin)
	if not recipe.parts or not qtyMin or (recipe.qtyMax and recipe.qtyMax < qtyMin) then
		return { PDC.text("guide_craft_unknown", recipeName) }
	end
	visited[item] = true
	local crafts = math.ceil(quantity / qtyMin)
	local qtyMax = positive(recipe.qtyMax)
	local craftsLabel = (qtyMax and qtyMax > qtyMin)
		and PDC.text("guide_craft_qty_max", crafts)
		or PDC.text("guide_craft_qty", crafts)

	local lines = {}
	local missingParts = {}
	local subLines = {}
	local unknownStock = false
	local totalCost, hasAllPrices, usedVendor, usedAH, maxAge = 0, true, false, false, 0
	local hasMissing = false
	local truncated = false
	-- Reuse the already-tested bag allocation, which consumes shared inventory
	-- across overlapping slots. If not available, don't count the same item
	-- twice; overlapping choice stock is uncertain.
	local lacks = opts.allocate and opts.allocate(recipe.parts, crafts) or nil
	local counts, overlap = {}, false
	for _, part in ipairs(recipe.parts) do
		for _, subItem in ipairs(part.items) do
			if counts[subItem] then overlap = true end
			counts[subItem] = true
		end
	end

	for index, part in ipairs(recipe.parts) do
		local needTotal = part.need * crafts
		local have = 0
		local slotUnknown = false
		if lacks and positive(part.need) then
			have = needTotal - lacks[index]
		elseif opts.itemCount and not opts.allocate and not overlap and positive(part.need) then
			for _, subItem in ipairs(part.items) do
				local count = opts.itemCount(subItem)
				if count == nil then
					slotUnknown = true
					break
				end
				have = have + count
			end
		else
			slotUnknown = true
		end
		if slotUnknown then
			unknownStock = true
			hasAllPrices = false
		else
			local lack = math.max(0, needTotal - have)
			if lack > 0 then
				hasMissing = true
				local subItem = part.items[1]
				local label = #part.items == 1
					and (("%dx %s"):format(lack, formatSubName(subItem, opts)))
					or PDC.text("guide_craft_choice_need", lack)
				missingParts[#missingParts + 1] = label
				if opts.partPrice then
					local cost, src, pAge = opts.partPrice(part, lack)
					if cost then
						totalCost = totalCost + cost
						if src == "vendor" then
							usedVendor = true
						else
							usedAH = true
							if pAge and pAge > maxAge then maxAge = pAge end
						end
					else
						hasAllPrices = false
					end
				else
					hasAllPrices = false
				end
				if #part.items == 1 and depth < MAX_CHAIN_DEPTH then
					local nested
					if budget.left > 0 then nested = explainChain(subItem, lack, money, age, opts, visited, depth + 1, budget)
					else truncated = true end
					if nested then
						for _, line in ipairs(nested) do
							subLines[#subLines + 1] = "  " .. line
						end
					end
				end
			end
		end
	end

	visited[item] = nil

	if unknownStock then
		lines[#lines + 1] = PDC.text("guide_craft_stock_unknown", recipeName, craftsLabel)
	elseif not hasMissing then
		lines[#lines + 1] = PDC.text("guide_craft_ready", recipeName, craftsLabel)
	else
		local missingText = table.concat(missingParts, ", ")
		if hasAllPrices and totalCost > 0 then
			local srcTag
			if usedVendor and not usedAH then
				srcTag = PDC.text("guide_src_vendor")
			elseif usedVendor and usedAH then
				srcTag = PDC.text("guide_src_mixed", age(maxAge))
			else
				srcTag = PDC.text("guide_src_ah", age(maxAge))
			end
			lines[#lines + 1] = PDC.text("guide_craft_need_cost", recipeName, craftsLabel, missingText, money(totalCost), srcTag)
		else
			lines[#lines + 1] = PDC.text("guide_craft_need_unknown", recipeName, craftsLabel, missingText)
		end
	end
	for _, sub in ipairs(subLines) do
		lines[#lines + 1] = sub
	end
	if truncated then lines[#lines + 1] = PDC.text("guide_craft_truncated") end
	return lines
end

function Guide.craftChain(item, quantity, money, age, opts)
	if not Safe.id(item) or not positive(quantity) then return nil end
	return explainChain(item, quantity, money, age, opts, {}, 1, { left = MAX_CHAIN_NODES })
end

function Guide.material(item, quantity, money, age, opts)
	if not Safe.id(item) or not positive(quantity) then return nil end
	local lines = {}
	local vBundle, vStack
	if PDC.World and PDC.World.supplyPrice then
		vBundle, vStack = PDC.World.supplyPrice(item)
	end
	local vCost = vBundle and vStack and (math.ceil(quantity / vStack) * vBundle) or nil
	local market = Store.get("trade", item)
	local low, observedAge
	if market and market.src == "auction" then
		local lowest, _, ahAge = PDC.Auction.freshPrice(item)
		low, observedAge = lowest, ahAge
	end
	if vCost then
		lines[#lines + 1] = PDC.text("guide_buy_vendor", quantity, money(vCost))
	end
	if low then
		lines[#lines + 1] = PDC.text("guide_buy", quantity, money(low * quantity), age(observedAge))
	elseif not vCost then
		lines[#lines + 1] = PDC.text("guide_buy_unknown", quantity)
	end
	if opts and opts.craftables then
		local chain = Guide.craftChain(item, quantity, money, age, opts)
		if chain then
			for _, line in ipairs(chain) do
				lines[#lines + 1] = line
			end
		end
	end
	local sources = Guide.sources(item)
	if #sources == 0 then
		lines[#lines + 1] = PDC.text("guide_farm_unknown")
	else
		lines[#lines + 1] = PDC.text("guide_farm")
		for index = 1, math.min(3, #sources) do
			local src = sources[index]
			lines[#lines + 1] = PDC.text("guide_mob", src.name, src.count)
		end
		if #sources > 3 then lines[#lines + 1] = PDC.text("guide_more", #sources - 3) end
		lines[#lines + 1] = PDC.text("guide_farm_limits")
	end
	return table.concat(lines, "\n")
end

-- No coordinate source exists in this build's collector. Only observations
-- tied to a real NPC ID plus the skill and explicit known/unlearned reading
-- may become actionable offers. All requirements and prices remain historical.
function Guide.offers(skill, reading, level)
	local list, total = {}, 0
	local order = { now = 1, check = 2, skill = 3, level = 4 }
	local function precedes(a, b)
		if a.state ~= b.state then return order[a.state] < order[b.state] end
		if a.rank ~= b.rank then return a.rank < b.rank end
		if a.npc ~= b.npc then return a.npc < b.npc end
		return a.id < b.id
	end
	local function keep(candidate)
		total = total + 1
		if #list == 4 and not precedes(candidate, list[4]) then return end
		list[#list + 1] = candidate
		table.sort(list, precedes)
		list[5] = nil
	end
	if not skill or not skill.name or not Safe.number(skill.now)
		or not reading or reading.gap or type(reading.unlearnedIds) ~= "table"
		or type(reading.unlearnedNames) ~= "table" or not Store.shelf then return list, total end
	for _, kind in ipairs({ "lesson", "craft" }) do
		for id, record in pairs(Store.shelf[kind] or {}) do
			local name = Safe.text(record.name, PDC.LIMITS.name)
			local rank = Safe.number(record.skillRank)
			local reqLevel = Safe.number(record.level)
			if reqLevel and (reqLevel < 0 or reqLevel ~= math.floor(reqLevel)) then reqLevel = nil end
			-- A recipe must be explicitly unlearned in the own open profession.
			-- Name equality is not a proof of identity for a craft-item offer.
			local matches = kind == "lesson" and name and reading.unlearnedIds[id] == name
			if matches and name and reading.unlearnedNames[name]
				and not reading.learnedIds[id] and not reading.learnedNames[name]
				and record.src == "trainer" and record.skill == skill.name
				and rank and rank >= 0 and rank == math.floor(rank)
				and type(record.from) == "table" and record.pay ~= "points" then
				local needs = {}
				if type(record.needs) == "table" then
					for i = 1, math.min(5, #record.needs) do
						local requirement = Safe.text(record.needs[i], PDC.LIMITS.name)
						if requirement then needs[#needs + 1] = requirement end
					end
				end
				local unchecked = record.needs ~= nil
				local state = rank > skill.now and "skill"
					or reqLevel and level and reqLevel > level and "level"
					or (not reqLevel or not level or unchecked) and "check" or "now"
				for key, cost in pairs(record.from) do
					local npc = npcId(key)
					local source = npc and Store.get("npc", npc)
					if source and type(source.roles) == "table" and source.roles.trainer then
						keep({
							id = id,
							npc = npc,
							name = name,
							rank = rank,
							level = reqLevel,
							state = state,
							cost = Safe.number(cost),
							npcName = displayName(source, npc),
							needs = needs,
						})
					end
				end
			end
		end
	end
	return list, total
end

local function locationLine(offers, playerPos)
	if not playerPos or playerPos.state == "off" then
		return PDC.text("guide_no_location")
	elseif playerPos.state == "blocked" then
		return PDC.text("guide_loc_blocked")
	elseif playerPos.state == "unsupported" then
		return PDC.text("guide_loc_unsupported")
	elseif playerPos.state == "unavailable" or playerPos.state == "secret" then
		return PDC.text("guide_loc_unavailable")
	elseif playerPos.state == "ok" then
		local nearest, why
		if PDC.GuideLocation then nearest, why = PDC.GuideLocation.nearest(offers, playerPos) end
		if why == "scale" then return PDC.text("guide_loc_scale_unknown", playerPos.mapID) end
		if nearest then
			if nearest.hasScale and nearest.distance then
				local unit = PDC.text(nearest.unit == "m" and "guide_unit_m" or "guide_unit_yd")
				return PDC.text("guide_loc_nearest_dist", nearest.mapID, nearest.npcName, nearest.distance, unit, nearest.source)
			end
			return PDC.text("guide_loc_scale_unknown", playerPos.mapID)
		end
		return PDC.text("guide_loc_no_coords", playerPos.mapID)
	end
	return PDC.text("guide_no_location")
end

function Guide.training(skill, reading, level, money, playerPos)
	local offers, total = Guide.offers(skill, reading, level)
	local lines = { PDC.text("guide_training_title"), locationLine(offers, playerPos) }
	if skill and skill.now and skill.max and skill.now == skill.max then
		lines[#lines + 1] = PDC.text("guide_training_cap")
	end
	if skill and skill.contextPaused then
		lines[#lines + 1] = PDC.text("guide_training_paused")
	elseif #offers == 0 then
		lines[#lines + 1] = PDC.text("guide_training_unknown")
	else
		for index = 1, math.min(4, #offers) do
			local offer = offers[index]
			local requirement = PDC.text("guide_training_" .. offer.state, offer.rank)
			if offer.state == "level" then requirement = PDC.text("guide_training_level", offer.level) end
			local cost = offer.cost and offer.cost >= 0 and money(offer.cost) or PDC.text("unknown")
			lines[#lines + 1] = PDC.text("guide_training_offer", offer.npcName, offer.name, requirement, cost)
			if #offer.needs > 0 then lines[#lines + 1] = PDC.text("guide_training_needs", table.concat(offer.needs, ", ")) end
		end
		if total > #offers then lines[#lines + 1] = PDC.text("guide_more", total - #offers) end
		lines[#lines + 1] = PDC.text("guide_training_limits")
	end
	return table.concat(lines, "\n")
end
