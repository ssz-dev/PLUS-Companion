local _, PDC = ...

-- Two plain frames without global names: a small badge while collecting, and
-- the status window. Neither touches a frame of the game.
local Window = {}
PDC.Window = Window

local BACKDROP = {
	bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	tile = true, tileSize = 16, edgeSize = 14,
	insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

local function panel(width, height)
	local frame = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
	frame:SetSize(width, height)
	frame:SetBackdrop(BACKDROP)
	frame:SetBackdropColor(0.05, 0.05, 0.08, 0.95)
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
	frame:Hide()
	return frame
end

local function button(parent, x, onClick)
	local result = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	result:SetSize(110, 24)
	result:SetPoint("BOTTOMLEFT", x, 12)
	result:SetScript("OnClick", onClick)
	return result
end

Window.panel, Window.button = panel, button

function Window.stateText()
	if not PDC.running then
		return PDC.text("state_stop"), 0.7, 0.7, 0.7
	elseif PDC.blocked then
		return PDC.text("state_" .. PDC.blocked), 1, 0.8, 0.2
	end
	return PDC.text("state_run"), 0.3, 1, 0.4
end

local function buildBadge()
	local badge = panel(210, 26)
	badge:SetPoint("TOP", 0, -8)
	badge.label = badge:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	badge.label:SetPoint("CENTER")
	badge:SetScript("OnMouseUp", function(_, mouse)
		if mouse == "RightButton" then
			Window.show()
		end
	end)
	Window.badge = badge
end

-- The Companion always returns to the notice until the explicit agreement.
function Window.toggleCollector()
	if PDC.running then
		PDC.stop("user")
	elseif PDC.asked and not PDC.locked then
		Window.show()
	else
		PDC.start()
	end
end

local function buildMain()
	local main = panel(500, 380)
	main:SetPoint("CENTER")
	main:SetFrameStrata("DIALOG")
	main.title = main:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	main.title:SetPoint("TOPLEFT", 16, -14)
	main.body = main:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	main.body:SetPoint("TOPLEFT", 16, -44)
	main.body:SetPoint("TOPRIGHT", -16, -44)
	main.body:SetJustifyH("LEFT")
	main.toggle = button(main, 16, function()
		if PDC.asked and not PDC.running then
			PDC.start() -- explicit "Agree and start" button on the notice
			if PDC.running and PDC.Companion.frame and PDC.Companion.frame:IsShown() then
				main:Hide()
			end
		else
			Window.toggleCollector()
		end
	end)
	main.export = button(main, 134, function()
		Window.export()
	end)
	main.close = button(main, 374, function()
		main:Hide()
	end)

	-- The copy field lies over the status text.
	local scroll = CreateFrame("ScrollFrame", nil, main)
	scroll:SetPoint("TOPLEFT", 16, -66)
	scroll:SetPoint("BOTTOMRIGHT", -16, 46)
	local edit = CreateFrame("EditBox", nil, scroll)
	edit:SetMultiLine(true)
	edit:SetAutoFocus(false)
	edit:SetFontObject("GameFontHighlightSmall")
	edit:SetWidth(460)
	edit:SetScript("OnEscapePressed", function()
		main:Hide()
	end)
	scroll:SetScrollChild(edit)
	scroll:Hide()
	main.scroll, main.edit = scroll, edit
	main:SetScript("OnHide", function()
		edit:SetText("")
		scroll:Hide()
	end)
	Window.main = main
end

local function remaining()
	local seconds = PDC.remaining()
	return ("%d:%02d h"):format(math.floor(seconds / 3600), math.floor(seconds / 60) % 60)
end

-- The status as lines, used by the window and by the chat.
function Window.lines()
	local store, session = PDC.Store, PDC.Capture.session
	local counts = store.counts
	local function count(kind)
		return counts[kind] or 0
	end
	local lines = {
		PDC.text("row_client", store.build or "?", store.locale or "?"),
		PDC.text("row_counts", count("spell"), count("talent"), count("item"), count("recipe")),
		PDC.text("row_counts2", count("quest"), count("npc"), count("object"), count("loot")),
		PDC.text("row_queue", PDC.Queue.size, math.floor(store.bytes / PDC.LIMITS.bytes * 100)),
		PDC.text("row_missed", session.secret, session.skipped, session.refused + PDC.Queue.dropped),
	}
	local busy = PDC.busy()
	lines[#lines + 1] = PDC.text(busy and "progress_busy" or PDC.interrupted and "stopped_partial" or "progress_snapshot")
	if PDC.running then
		lines[#lines + 1] = PDC.text("row_time", remaining())
	end
	local done, open, details = 0, 0, {}
	for _, entry in ipairs(PDC.locked and {} or PDC.Wanted.status()) do
		if entry.open then
			open = open + 1
			local state = "wanted_none"
			if entry.enUS and entry.deDE then
				done = done + 1
				state = "wanted_done"
			elseif entry.enUS then
				state = "wanted_german"
			end
			details[#details + 1] = "  " .. entry.name .. ": " .. PDC.text(state)
		end
	end
	lines[#lines + 1] = " "
	lines[#lines + 1] = PDC.text("row_wanted", done, open)
	for _, detail in ipairs(details) do
		lines[#lines + 1] = detail
	end
	return lines
end

function Window.refresh()
	if PDC.running and not Window.badge then
		buildBadge()
	end
	local text, red, green, blue = Window.stateText()
	if Window.badge then
		Window.badge.label:SetText("PLUS: " .. text)
		Window.badge.label:SetTextColor(red, green, blue)
		Window.badge:SetShown(PDC.running)
	end
	local main = Window.main
	if main and main:IsShown() and not main.scroll:IsShown() then
		main.title:SetText("PLUS Data Collector: " .. text)
		if PDC.asked and not PDC.running then
			main.body:SetText(PDC.text("notice"))
			main.toggle:SetText(PDC.text("agree"))
			main.toggle:SetWidth(190)
			main.export:Hide()
		else
			main.body:SetText(table.concat(Window.lines(), "\n"))
			main.toggle:SetText(PDC.text(PDC.running and "button_stop" or "button_start"))
			main.toggle:SetWidth(110)
			main.export:Show()
		end
		main.export:SetText(PDC.text("button_export"))
		main.close:SetText(PDC.text("button_close"))
	end
end

function Window.show()
	if not Window.main then
		buildMain()
	end
	Window.main:Show()
	Window.refresh()
end

function Window.export(partial)
	local text, why = PDC.Export.text(partial)
	if not text then
		PDC.say(PDC.text(why))
		return
	end
	Window.show()
	local main = Window.main
	main.body:SetText(PDC.text(partial and "export_partial_help" or "export_help"))
	main.scroll:Show()
	main.edit:SetText(text)
	main.edit:HighlightText()
	main.edit:SetFocus()
end
