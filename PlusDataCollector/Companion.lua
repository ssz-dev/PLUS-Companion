local _, PDC = ...

-- PLUS Companion: a small overview of cooking, opened by hand. It only shows.
-- It stores, sends, loads, crafts and buys nothing, and it neither needs nor
-- starts the Collector. While its window is closed it listens to nothing.
local Safe, Gate = PDC.Safe, PDC.Gate
local Companion = {}
PDC.Companion = Companion

local SLOTS, CHOICES = 20, 10 -- ingredients of a recipe, items that fit one of them

local reading -- what the open cooking window showed, in memory only
local stale   -- the window has something newer
local planned

-- Skill ----------------------------------------------------------------------

-- The same way as the profession book of this client: the fifth value is
-- cooking, and the plain rank is used while the profession info is still empty.
local function readSkill()
	local _, _, _, _, slot = GetProfessions()
	local index, why = Safe.id(slot)
	if not index then
		return { none = why == "unavailable" }
	end
	local name, _, rank, highest, _, _, line = GetProfessionInfo(index)
	local skill = { line = Safe.id(line) }
	local info = skill.line and Safe.table(C_TradeSkillUI.GetProfessionInfoBySkillLineID(skill.line)) or {}
	local profession = Safe.number(info.profession)
	if profession and profession ~= Enum.Profession.Cooking then
		return {} -- the order has changed: better nothing than the wrong profession
	end
	skill.name = Safe.text(name, PDC.LIMITS.name)
	local now, max = Safe.number(info.skillLevel), Safe.number(info.maxSkillLevel)
	if not now or not max or max == 0 then
		now, max = Safe.number(rank), Safe.number(highest)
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

-- The required ingredients, or nil when one of them cannot be read.
local function readParts(id)
	local plan = Safe.table(C_TradeSkillUI.GetRecipeSchematic(id, false))
	local slots = plan and Safe.table(plan.reagentSlotSchematics)
	if not slots then
		return nil
	end
	local parts = {}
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
			if not part.need or not choices then
				return nil
			end
			for position = 1, CHOICES + 1 do
				local choice, gap = Safe.table(choices[position])
				if not choice and gap == "unavailable" then
					break
				end
				local item = choice and Safe.id(choice.itemID)
				if not item or position > CHOICES then
					return nil
				end
				part.items[position] = item
			end
			if #part.items == 0 then
				return nil
			end
			parts[#parts + 1] = part
		end
	end
	return nil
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
-- Only the recipes with the best chance for a point are kept as steps.
local function readRecipes(skill)
	if not PDC.Capture.ownProfession() then
		return nil
	end
	local base = Safe.table(C_TradeSkillUI.GetBaseProfessionInfo()) or {}
	if Safe.number(base.profession) ~= Enum.Profession.Cooking
		and not (skill.line and Safe.id(base.professionID) == skill.line) then
		return nil
	end
	local ids = Safe.table(C_TradeSkillUI.GetFilteredRecipeIDs())
	if not ids then
		return nil
	end
	local result = { now = skill.now, max = skill.max, known = 0, steps = {} }
	local seen, best, unread = {}, nil, false
	for index = 1, PDC.LIMITS.kinds.recipe + 1 do
		local id, why = Safe.id(ids[index])
		if not id or index > PDC.LIMITS.kinds.recipe then
			-- An empty list means: still loading.
			unread = unread or index == 1 or id ~= nil or why ~= "unavailable"
			break
		end
		local info = not seen[id] and Safe.table(C_TradeSkillUI.GetRecipeInfo(id))
		local learned = info and Safe.flag(info.learned)
		if learned then
			result.known = result.known + 1
			local rises, disabled = Safe.flag(info.canSkillUp), Safe.flag(info.disabled)
			if rises == nil or disabled == nil then
				unread = true
			elseif rises and not disabled then
				local chance = chanceOf(info.relativeDifficulty)
				if chance and (not best or chance < best) then
					best, result.steps = chance, {}
				end
				if chance and chance == best then
					table.insert(result.steps, { id = id, chance = chance, name = Safe.text(info.name, PDC.LIMITS.name) })
				end
			end
		elseif learned == nil and not seen[id] then
			unread = true
		end
		seen[id] = true
	end
	for _, step in ipairs(result.steps) do
		step.parts = readParts(step.id)
	end
	result.gap = filtered() and "gap_filter" or unread and "gap_unread" or nil
	return result
end

-- The next step ----------------------------------------------------------------

-- What lies in the bags for one ingredient. Several items can fit it.
local function count(part)
	local have = 0
	for _, item in ipairs(part.items) do
		local number = Safe.number(C_Item.GetItemCount(item))
		if not number then
			return nil
		end
		have = have + number
	end
	return have
end

local function missing(step)
	if not step.parts then
		return nil
	end
	local total = 0
	for _, part in ipairs(step.parts) do
		local have = count(part)
		if not have then
			return nil
		end
		total = total + math.max(0, part.need - have)
	end
	return total
end

-- Best chance first (already chosen), then the fewest missing ingredients.
local function nextStep()
	local best, least
	for _, step in ipairs(reading.steps) do
		local lack = missing(step) or math.huge
		if not best or lack < least or lack == least and step.id < best.id then
			best, least = step, lack
		end
	end
	return best
end

-- Window -------------------------------------------------------------------------

local function partLine(part)
	local item = part.items[1]
	local name = Safe.text(C_Item.GetItemNameByID(item), PDC.LIMITS.name) or PDC.text("part_name", item)
	local have = count(part)
	if not have then
		return PDC.text("part_unknown", name, part.need)
	elseif have < part.need then
		return PDC.text("part_missing", name, have, part.need, part.need - have)
	end
	return PDC.text("part_there", name, have, part.need)
end

local function update()
	local ok, skill = pcall(readSkill)
	skill = ok and skill or {}
	if reading and (reading.now ~= skill.now or reading.max ~= skill.max) then
		reading, stale = nil, true -- the chances have moved on
	end
	if stale then
		local fine, fresh = pcall(readRecipes, skill)
		if fine and fresh then
			reading, stale = fresh, fresh.gap ~= nil
		end
	end
	return skill
end

-- The overview as lines. Only called while the game may be asked.
function Companion.lines()
	local skill = update()
	if skill.none then
		return { PDC.text("skill_none") }, skill.name
	end
	local unknown = PDC.text("unknown")
	local lines = { skill.now and PDC.text("skill", skill.now, skill.max) or PDC.text("skill_unknown") }
	local full = skill.now and skill.now == skill.max
	if full then
		lines[#lines + 1] = PDC.text("skill_full")
	end
	if not reading then
		lines[#lines + 1] = PDC.text("known", unknown)
	else
		lines[#lines + 1] = PDC.text(reading.gap and "known_least" or "known", reading.known)
	end
	lines[#lines + 1] = " "
	if full then
		lines[#lines + 1] = PDC.text("step", PDC.text("step_none"))
	elseif not reading then
		lines[#lines + 1] = PDC.text("step", unknown)
		lines[#lines + 1] = PDC.text("open_cooking")
	elseif reading.gap then
		lines[#lines + 1] = PDC.text("step", unknown)
		lines[#lines + 1] = PDC.text(reading.gap)
	else
		local ok, step = pcall(nextStep)
		if not ok then
			lines[#lines + 1] = PDC.text("step", unknown)
		elseif not step then
			lines[#lines + 1] = PDC.text("step", PDC.text("step_none"))
		else
			lines[#lines + 1] = PDC.text("step", step.name or PDC.text("step_name", step.id))
			lines[#lines + 1] = PDC.text("chance", PDC.text(CHANCES[step.chance]))
			lines[#lines + 1] = PDC.text(step.parts and "parts" or "parts_unknown")
			for _, part in ipairs(step.parts or {}) do
				lines[#lines + 1] = "  " .. partLine(part)
			end
		end
	end
	return lines, skill.name
end

-- Collector notifications only repaint these controls, never the cooking data.
function Companion.refreshCollector()
	local main = Companion.frame
	if not main or not main:IsShown() then return end
	main.collect:SetText(PDC.text(PDC.running and "collect_stop" or "collect_start"))
	main.collect:SetEnabled(not PDC.locked)
	if PDC.locked then
		main.status:SetText(PDC.lockText)
		return
	end
	local detail = PDC.busy() and "work_pending" or PDC.interrupted and "work_partial" or "work_idle"
	main.status:SetText(PDC.text("collect_status", PDC.Window.stateText(), PDC.Queue.size)
		.. "\n" .. PDC.text(detail))
end

function Companion.refresh()
	local main = Companion.frame
	if not main or not main:IsShown() then
		return
	end
	local reason = Gate.reason()
	if reason then
		main.body:SetText(PDC.text("state_" .. reason))
		return
	end
	local ok, lines, name = pcall(Companion.lines)
	main.title:SetText("PLUS Companion: " .. (ok and name or PDC.text("cooking")))
	main.body:SetText(ok and table.concat(lines, "\n") or PDC.text("unknown"))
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

local EVENTS = {
	BAG_UPDATE_DELAYED = plan,
	ITEM_DATA_LOAD_RESULT = plan,
	SKILL_LINES_CHANGED = plan,
	TRADE_SKILL_LIST_UPDATE = function()
		stale = true
		plan()
	end,
	NEW_RECIPE_LEARNED = function()
		reading, stale = nil, true
		plan()
	end,
	PLAYER_REGEN_DISABLED = function()
		Companion.frame.body:SetText(PDC.text("state_combat"))
	end,
	PLAYER_REGEN_ENABLED = plan,
	ADDON_RESTRICTION_STATE_CHANGED = plan,
}
Companion.EVENTS = EVENTS

local function build()
	local main = PDC.Window.panel(380, 380)
	main:SetPoint("RIGHT", -60, 40)
	main.title = main:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	main.title:SetPoint("TOPLEFT", 16, -14)
	main.title:SetText("PLUS Companion: " .. PDC.text("cooking"))
	main.body = main:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	main.body:SetPoint("TOPLEFT", 16, -44)
	main.body:SetPoint("TOPRIGHT", -16, -44)
	main.body:SetJustifyH("LEFT")
	main.body:SetPoint("BOTTOMLEFT", 16, 108)
	main.body:SetJustifyV("TOP")
	main.more = main:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	main.more:SetPoint("BOTTOMLEFT", 16, 44)
	main.more:SetJustifyH("LEFT")
	main.more:SetText(PDC.text("more"))
	main.status = main:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	main.status:SetPoint("BOTTOMLEFT", 16, 74)
	main.status:SetPoint("BOTTOMRIGHT", -16, 74)
	main.status:SetJustifyH("LEFT")
	main.collect = PDC.Window.button(main, 16, PDC.Window.toggleCollector)
	main.collect:SetWidth(200)
	main.close = PDC.Window.button(main, 254, function()
		main:Hide()
	end)
	main.close:SetText(PDC.text("button_close"))
	main:SetScript("OnShow", function()
		Companion.refreshCollector()
		reading, stale = nil, true
		for event in pairs(EVENTS) do
			if C_EventUtils.IsEventValid(event) then
				main:RegisterEvent(event)
			end
		end
		Companion.refresh()
	end)
	main:SetScript("OnHide", function()
		reading = nil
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

local launcher = CreateFrame("Button", nil, UIParent, "UIPanelButtonTemplate")
launcher:SetSize(56, 24)
if Minimap then
	launcher:SetPoint("TOP", Minimap, "BOTTOM", 0, -3)
else
	launcher:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -16, -170)
end
launcher:SetFrameStrata("MEDIUM")
launcher:SetClampedToScreen(true)
launcher:SetText("PLUS")
launcher:SetScript("OnClick", Companion.toggle)
Companion.launcher = launcher

SLASH_PLUSCOMPANION1 = "/pluscompanion"
SlashCmdList.PLUSCOMPANION = Companion.toggle
