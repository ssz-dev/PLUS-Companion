local _, PDC = ...

-- Shared dark/antique-gold WoW frames without global names: a small status
-- badge while collecting, the status/consent/export window, and reusable UI
-- primitives (cards, progress bar, custom themed buttons, and combat-safe local
-- tooltips) for PLUS Companion. None touches any game frame.
local Window = {}
PDC.Window = Window

local BACKDROP = {
	bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	tile = true, tileSize = 16, edgeSize = 14,
	insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

local THEME = {
	windowBg = { 0.045, 0.048, 0.062, 0.96 },
	windowTrim = { 0.68, 0.55, 0.24, 0.42 },
	headerWash = { 0.12, 0.095, 0.048, 0.78 },
	goldRule = { 0.76, 0.62, 0.26, 0.52 },
	softRule = { 0.62, 0.50, 0.23, 0.24 },
	goldTitle = { 0.94, 0.82, 0.48 },
	goldLabel = { 0.85, 0.71, 0.36 },
	ivory = { 0.95, 0.92, 0.85 },
	parchment = { 0.84, 0.81, 0.74 },
	muted = { 0.62, 0.64, 0.69 },
	emerald = { 0.36, 0.84, 0.50 },
	amber = { 0.95, 0.72, 0.24 },
	crimson = { 0.92, 0.34, 0.34 },
}
Window.THEME = THEME

local CARD_STYLES = {
	default = {
		bg = { 0.066, 0.070, 0.088, 0.94 },
		border = { 0.60, 0.49, 0.23, 0.46 },
		sheen = { 0.94, 0.82, 0.44, 0.09 },
	},
	hero = {
		bg = { 0.080, 0.084, 0.106, 0.96 },
		border = { 0.78, 0.64, 0.28, 0.68 },
		sheen = { 0.96, 0.84, 0.46, 0.14 },
	},
	subtle = {
		bg = { 0.056, 0.060, 0.076, 0.92 },
		border = { 0.50, 0.42, 0.22, 0.38 },
		sheen = { 0.90, 0.78, 0.42, 0.06 },
	},
	well = {
		bg = { 0.040, 0.043, 0.056, 0.92 },
		border = { 0.44, 0.36, 0.19, 0.36 },
		sheen = { 0.0, 0.0, 0.0, 0.0 },
	},
}

local BUTTON_TONES = {
	gold = {
		bg = { 0.15, 0.12, 0.06, 0.96 },
		hoverBg = { 0.22, 0.17, 0.08, 0.98 },
		downBg = { 0.11, 0.09, 0.04, 0.98 },
		border = { 0.78, 0.63, 0.26, 0.86 },
		hoverBorder = { 0.95, 0.81, 0.40, 1.0 },
		sheen = { 0.96, 0.84, 0.46, 0.20 },
		text = { 0.96, 0.86, 0.54 },
	},
	active = {
		bg = { 0.065, 0.135, 0.095, 0.96 },
		hoverBg = { 0.09, 0.18, 0.125, 0.98 },
		downBg = { 0.05, 0.105, 0.075, 0.98 },
		border = { 0.34, 0.70, 0.44, 0.84 },
		hoverBorder = { 0.48, 0.86, 0.58, 1.0 },
		sheen = { 0.56, 0.94, 0.68, 0.16 },
		text = { 0.82, 0.96, 0.86 },
	},
	warn = {
		bg = { 0.19, 0.12, 0.05, 0.96 },
		hoverBg = { 0.26, 0.17, 0.07, 0.98 },
		downBg = { 0.14, 0.09, 0.04, 0.98 },
		border = { 0.92, 0.66, 0.22, 0.92 },
		hoverBorder = { 1.0, 0.80, 0.34, 1.0 },
		sheen = { 1.0, 0.86, 0.44, 0.22 },
		text = { 1.0, 0.90, 0.56 },
	},
	slate = {
		bg = { 0.086, 0.092, 0.116, 0.95 },
		hoverBg = { 0.13, 0.135, 0.165, 0.98 },
		downBg = { 0.065, 0.070, 0.090, 0.98 },
		border = { 0.48, 0.40, 0.23, 0.70 },
		hoverBorder = { 0.84, 0.70, 0.32, 0.95 },
		sheen = { 0.90, 0.78, 0.44, 0.12 },
		text = { 0.90, 0.86, 0.76 },
	},
	disabled = {
		bg = { 0.062, 0.065, 0.080, 0.74 },
		border = { 0.25, 0.25, 0.30, 0.50 },
		sheen = { 0.0, 0.0, 0.0, 0.0 },
		text = { 0.46, 0.47, 0.52 },
	},
}

local function addBorder(frame, inset, color)
	inset = inset or 0
	local top = frame:CreateTexture(nil, "BORDER")
	top:SetHeight(1)
	top:SetPoint("TOPLEFT", inset, -inset)
	top:SetPoint("TOPRIGHT", -inset, -inset)
	local bottom = frame:CreateTexture(nil, "BORDER")
	bottom:SetHeight(1)
	bottom:SetPoint("BOTTOMLEFT", inset, inset)
	bottom:SetPoint("BOTTOMRIGHT", -inset, inset)
	local left = frame:CreateTexture(nil, "BORDER")
	left:SetWidth(1)
	left:SetPoint("TOPLEFT", inset, -inset)
	left:SetPoint("BOTTOMLEFT", inset, inset)
	local right = frame:CreateTexture(nil, "BORDER")
	right:SetWidth(1)
	right:SetPoint("TOPRIGHT", -inset, -inset)
	right:SetPoint("BOTTOMRIGHT", -inset, inset)
	local edges = { top = top, bottom = bottom, left = left, right = right }
	if color then
		for _, edge in pairs(edges) do
			edge:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
		end
	end
	return edges
end

local function setBorderColor(edges, c)
	if not edges or not c then return end
	local r, g, b, a = c[1], c[2], c[3], c[4] or 1
	edges.top:SetColorTexture(r, g, b, a)
	edges.bottom:SetColorTexture(r, g, b, a)
	edges.left:SetColorTexture(r, g, b, a)
	edges.right:SetColorTexture(r, g, b, a)
end

Window.addBorder, Window.setBorderColor = addBorder, setBorderColor

local function panel(width, height)
	local frame = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
	frame:SetSize(width, height)
	frame:SetBackdrop(BACKDROP)
	frame:SetBackdropColor(THEME.windowBg[1], THEME.windowBg[2], THEME.windowBg[3], THEME.windowBg[4])
	frame.innerTrim = addBorder(frame, 4, THEME.windowTrim)
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
	frame:Hide()
	return frame
end

local function card(parent, styleName)
	local style = CARD_STYLES[styleName] or CARD_STYLES.default
	local box = CreateFrame("Frame", nil, parent)
	box.bg = box:CreateTexture(nil, "BACKGROUND")
	box.bg:SetPoint("TOPLEFT", 0, 0)
	box.bg:SetPoint("BOTTOMRIGHT", 0, 0)
	box.bg:SetColorTexture(style.bg[1], style.bg[2], style.bg[3], style.bg[4])
	box.edges = addBorder(box, 0, style.border)
	box.sheen = box:CreateTexture(nil, "ARTWORK")
	box.sheen:SetHeight(1)
	box.sheen:SetPoint("TOPLEFT", 1, -1)
	box.sheen:SetPoint("TOPRIGHT", -1, -1)
	box.sheen:SetColorTexture(style.sheen[1], style.sheen[2], style.sheen[3], style.sheen[4])
	box.accent = box:CreateTexture(nil, "OVERLAY")
	box.accent:SetWidth(2)
	box.accent:SetPoint("TOPLEFT", 1, -1)
	box.accent:SetPoint("BOTTOMLEFT", 1, 1)
	box.accent:Hide()
	return box
end

local function setCardAccent(box, r, g, b, a)
	if not box or not box.accent then return end
	if not r then
		box.accent:Hide()
		return
	end
	box.accent:SetColorTexture(r, g, b, a or 0.95)
	box.accent:Show()
end

local function progressBar(parent, height)
	local bar = CreateFrame("Frame", nil, parent)
	bar:SetHeight(height or 8)
	bar.bg = bar:CreateTexture(nil, "BACKGROUND")
	bar.bg:SetPoint("TOPLEFT", 0, 0)
	bar.bg:SetPoint("BOTTOMRIGHT", 0, 0)
	bar.bg:SetColorTexture(0.030, 0.033, 0.044, 0.96)
	bar.edges = addBorder(bar, 0, { 0.48, 0.39, 0.20, 0.55 })
	bar.fill = bar:CreateTexture(nil, "ARTWORK")
	bar.fill:SetPoint("TOPLEFT", 1, -1)
	bar.fill:SetPoint("BOTTOMLEFT", 1, 1)
	bar.fill:SetWidth(1)
	bar.fill:Hide()
	bar.sheen = bar:CreateTexture(nil, "OVERLAY")
	bar.sheen:SetHeight(2)
	bar.sheen:SetPoint("TOPLEFT", 1, -1)
	bar.sheen:SetWidth(1)
	bar.sheen:Hide()
	bar.marker = bar:CreateTexture(nil, "OVERLAY")
	bar.marker:SetWidth(2)
	bar.marker:Hide()
	return bar
end

local function setProgress(bar, ratio, targetRatio, isComplete)
	if not bar then return end
	local totalWidth = math.max(0, (bar:GetWidth() or bar.width or 0) - 2)
	if not ratio or totalWidth <= 0 then
		bar.fill:Hide()
		bar.sheen:Hide()
		bar.marker:Hide()
		return
	end
	local clamped = math.max(0, math.min(1, ratio))
	bar.ratio = clamped
	if clamped <= 0 then
		bar.fill:Hide()
		bar.sheen:Hide()
	else
		local fillW = math.max(2, math.floor(totalWidth * clamped + 0.5))
		bar.fill:SetWidth(fillW)
		bar.sheen:SetWidth(fillW)
		if isComplete then
			bar.fill:SetColorTexture(0.32, 0.74, 0.44, 0.94)
			bar.sheen:SetColorTexture(0.62, 0.96, 0.72, 0.30)
		else
			bar.fill:SetColorTexture(0.82, 0.65, 0.24, 0.94)
			bar.sheen:SetColorTexture(0.97, 0.86, 0.50, 0.34)
		end
		bar.fill:Show()
		bar.sheen:Show()
	end
	if targetRatio and targetRatio > clamped and targetRatio < 1 then
		local pos = math.max(2, math.min(totalWidth - 2, math.floor(totalWidth * targetRatio + 0.5)))
		bar.marker:ClearAllPoints()
		bar.marker:SetPoint("TOPLEFT", 1 + pos, -1)
		bar.marker:SetPoint("BOTTOMLEFT", 1 + pos, 1)
		bar.marker:SetColorTexture(0.96, 0.88, 0.58, 0.75)
		bar.marker:Show()
	else
		bar.marker:Hide()
	end
end

local function tooltipAllowed(extraBlockFn)
	local Safe, Gate = PDC.Safe, PDC.Gate
	if not GameTooltip or not (Safe and Safe.available()) or not (Gate and Gate.available()) then
		return false
	end
	if (extraBlockFn and extraBlockFn()) or PDC.blocked or Gate.reason() then
		return false
	end
	return true
end

local function hideOwnedTooltip(frame, extraBlockFn)
	if frame and frame.showingTooltip then
		frame.showingTooltip = nil
		if tooltipAllowed(extraBlockFn) and GameTooltip.IsOwned and PDC.Safe.flag(GameTooltip:IsOwned(frame)) then
			GameTooltip:Hide()
		end
	end
end

local function showLocalTooltip(frame, extraBlockFn)
	if not frame or not frame.tipTitle or not tooltipAllowed(extraBlockFn) then
		return
	end
	local title = type(frame.tipTitle) == "function" and frame.tipTitle() or PDC.text(frame.tipTitle)
	if not title or title == "" then
		return
	end
	frame.showingTooltip = true
	GameTooltip:SetOwner(frame, frame.tipAnchor or "ANCHOR_RIGHT")
	GameTooltip:SetText(title)
	if frame.tipBody then
		local body = type(frame.tipBody) == "function" and frame.tipBody() or PDC.text(frame.tipBody)
		if body and body ~= "" then
			GameTooltip:AddLine(body, 0.88, 0.86, 0.80, true)
		end
	end
	if frame.tipLines then
		local extra = frame.tipLines()
		for index = 1, extra and #extra or 0 do
			local row = extra[index]
			if row and row.text and row.text ~= "" then
				GameTooltip:AddLine(row.text, row.r or 0.80, row.g or 0.82, row.b or 0.86, true)
			end
		end
	end
	GameTooltip:Show()
end

local function paintButton(btn)
	if not btn or not btn.bg then return end
	if btn.enabled == false then
		local d = BUTTON_TONES.disabled
		btn.bg:SetColorTexture(d.bg[1], d.bg[2], d.bg[3], d.bg[4])
		setBorderColor(btn.edges, d.border)
		btn.sheen:SetColorTexture(d.sheen[1], d.sheen[2], d.sheen[3], d.sheen[4])
		btn.label:SetTextColor(d.text[1], d.text[2], d.text[3])
		return
	end
	local t = BUTTON_TONES[btn.tone] or BUTTON_TONES.slate
	local bg = btn.pressed and t.downBg or btn.hovered and t.hoverBg or t.bg
	local edge = (btn.hovered or btn.pressed) and t.hoverBorder or t.border
	btn.bg:SetColorTexture(bg[1], bg[2], bg[3], bg[4])
	setBorderColor(btn.edges, edge)
	btn.sheen:SetColorTexture(t.sheen[1], t.sheen[2], t.sheen[3], t.sheen[4])
	btn.label:SetTextColor(t.text[1], t.text[2], t.text[3])
end

local function styleButton(btn, tone)
	if not btn then return end
	btn.tone = tone or "slate"
	paintButton(btn)
end

local function bindTooltip(frame, title, body, extraBlockFn, anchor, extraLinesFn)
	if not frame then return end
	frame.tipTitle = title
	frame.tipBody = body
	frame.tipBlock = extraBlockFn
	frame.tipAnchor = anchor or "ANCHOR_RIGHT"
	frame.tipLines = extraLinesFn
	if not frame.isThemedButton then
		frame:EnableMouse(true)
		frame:SetScript("OnEnter", function(self)
			showLocalTooltip(self, self.tipBlock)
		end)
		frame:SetScript("OnLeave", function(self)
			hideOwnedTooltip(self, self.tipBlock)
		end)
	end
end

local function button(parent, x, onClick, tone)
	local result = CreateFrame("Button", nil, parent)
	result.isThemedButton = true
	result.enabled = true
	result.tone = tone or "slate"
	result:SetSize(110, 24)
	result:SetPoint("BOTTOMLEFT", x, 12)
	result.bg = result:CreateTexture(nil, "BACKGROUND")
	result.bg:SetPoint("TOPLEFT", 0, 0)
	result.bg:SetPoint("BOTTOMRIGHT", 0, 0)
	result.edges = addBorder(result, 0)
	result.sheen = result:CreateTexture(nil, "ARTWORK")
	result.sheen:SetHeight(1)
	result.sheen:SetPoint("TOPLEFT", 1, -1)
	result.sheen:SetPoint("TOPRIGHT", -1, -1)
	result.label = result:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	result.label:SetPoint("LEFT", 6, 0)
	result.label:SetPoint("RIGHT", -6, 0)
	result.label:SetJustifyH("CENTER")
	result.label:SetWordWrap(true)
	result.label:SetJustifyV("MIDDLE")

	local rawSetEnabled = result.SetEnabled
	function result:SetText(text)
		self.text = text or ""
		self.label:SetText(self.text)
	end
	function result:GetText()
		return self.text or ""
	end
	function result:SetEnabled(on)
		local flag = on and true or false
		self.enabled = flag
		if not flag then
			self.pressed = false
		end
		if rawSetEnabled then rawSetEnabled(self, flag) end
		paintButton(self)
	end
	result:SetScript("OnClick", function(self, mouse)
		if self.enabled == false then return end
		if onClick then onClick(self, mouse) end
	end)
	result:SetScript("OnEnter", function(self)
		self.hovered = true
		paintButton(self)
		showLocalTooltip(self, self.tipBlock)
	end)
	result:SetScript("OnLeave", function(self)
		self.hovered = false
		self.pressed = false
		paintButton(self)
		hideOwnedTooltip(self, self.tipBlock)
	end)
	result:SetScript("OnMouseDown", function(self)
		if self.enabled ~= false then
			self.pressed = true
			paintButton(self)
		end
	end)
	result:SetScript("OnMouseUp", function(self)
		self.pressed = false
		paintButton(self)
	end)
	paintButton(result)
	return result
end

Window.panel, Window.button = panel, button
Window.card, Window.setCardAccent = card, setCardAccent
Window.progressBar, Window.setProgress = progressBar, setProgress
Window.styleButton, Window.bindTooltip, Window.hideOwnedTooltip = styleButton, bindTooltip, hideOwnedTooltip

function Window.stateText()
	if PDC.locked then
		return PDC.text("header_mode_locked"), 0.92, 0.34, 0.34
	elseif not PDC.running then
		return PDC.text("state_stop"), 0.68, 0.70, 0.74
	elseif PDC.blocked then
		return PDC.text("state_" .. PDC.blocked), 0.96, 0.78, 0.24
	end
	return PDC.text("state_run"), 0.36, 0.88, 0.50
end

local function buildBadge()
	local badge = panel(216, 26)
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
	PDC.askedAlways = nil
	if PDC.running then
		PDC.stop("user")
	elseif PDC.asked and not PDC.locked then
		Window.show()
	else
		PDC.start()
	end
end

local function buildMain()
	local main = panel(512, 444)
	main:SetPoint("CENTER")
	main:SetFrameStrata("DIALOG")
	main.headerWash = main:CreateTexture(nil, "BACKGROUND")
	main.headerWash:SetHeight(36)
	main.headerWash:SetPoint("TOPLEFT", 5, -5)
	main.headerWash:SetPoint("TOPRIGHT", -5, -5)
	main.headerWash:SetColorTexture(THEME.headerWash[1], THEME.headerWash[2], THEME.headerWash[3], THEME.headerWash[4])
	main.headerRule = main:CreateTexture(nil, "ARTWORK")
	main.headerRule:SetHeight(1)
	main.headerRule:SetPoint("TOPLEFT", 12, -41)
	main.headerRule:SetPoint("TOPRIGHT", -12, -41)
	main.headerRule:SetColorTexture(THEME.goldRule[1], THEME.goldRule[2], THEME.goldRule[3], THEME.goldRule[4])
	main.title = main:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	main.title:SetPoint("TOPLEFT", 16, -13)
	main.title:SetTextColor(THEME.goldTitle[1], THEME.goldTitle[2], THEME.goldTitle[3])
	main.body = main:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	main.body:SetPoint("TOPLEFT", 16, -50)
	main.body:SetPoint("TOPRIGHT", -16, -50)
	main.body:SetJustifyH("LEFT")
	main.body:SetTextColor(THEME.ivory[1], THEME.ivory[2], THEME.ivory[3])
	main.footerRule = main:CreateTexture(nil, "ARTWORK")
	main.footerRule:SetHeight(1)
	main.footerRule:SetPoint("BOTTOMLEFT", 12, 44)
	main.footerRule:SetPoint("BOTTOMRIGHT", -12, 44)
	main.footerRule:SetColorTexture(THEME.softRule[1], THEME.softRule[2], THEME.softRule[3], THEME.softRule[4])
	main.toggle = button(main, 16, function()
		if PDC.askedAlways then
			PDC.toggleAlways() -- explicit "Agree for good" button on its own notice
			main:Hide()
		elseif PDC.asked and not PDC.running then
			PDC.start() -- explicit "Agree and start" button on the notice
			if PDC.running and PDC.Companion.frame and PDC.Companion.frame:IsShown() then
				main:Hide()
			end
		else
			Window.toggleCollector()
		end
	end, "gold")
	main.export = button(main, 134, function()
		Window.export()
	end, "slate")
	main.close = button(main, 386, function()
		main:Hide()
	end, "slate")

	-- The copy field lies over the status text in a recessed dark well.
	main.scrollWell = card(main, "well")
	main.scrollWell:SetPoint("TOPLEFT", 14, -70)
	main.scrollWell:SetPoint("BOTTOMRIGHT", -14, 50)
	main.scrollWell:Hide()
	local scroll = CreateFrame("ScrollFrame", nil, main)
	scroll:SetPoint("TOPLEFT", 20, -76)
	scroll:SetPoint("BOTTOMRIGHT", -20, 56)
	local edit = CreateFrame("EditBox", nil, scroll)
	edit:SetMultiLine(true)
	edit:SetAutoFocus(false)
	edit:SetFontObject("GameFontHighlightSmall")
	edit:SetWidth(468)
	edit:SetScript("OnEscapePressed", function()
		main:Hide()
	end)
	scroll:SetScrollChild(edit)
	scroll:Hide()
	main.scroll, main.edit = scroll, edit
	main:SetScript("OnHide", function()
		PDC.askedAlways = nil -- closing the notice is no agreement
		if not PDC.running then
			PDC.asked = false
		end
		edit:SetText("")
		scroll:Hide()
		main.scrollWell:Hide()
	end)
	Window.main = main
end

local function remaining()
	local seconds = PDC.remaining()
	return ("%d:%02d h"):format(math.floor(seconds / 3600), math.floor(seconds / 60) % 60)
end
Window.remaining = remaining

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
		PDC.text("row_counts3", count("trade"), count("lesson") + count("craft"), count("goods")),
		PDC.text("row_queue", PDC.Queue.size, math.floor(store.bytes / PDC.LIMITS.bytes * 100)),
		PDC.text("row_missed", session.secret, session.skipped, session.refused + PDC.Queue.dropped),
	}
	local busy = PDC.busy()
	lines[#lines + 1] = PDC.text(busy and "progress_busy" or PDC.interrupted and "stopped_partial" or "progress_snapshot")
	if PDC.always() then
		lines[#lines + 1] = PDC.text(PlusDataCollectorDB.hold and "row_hold" or "row_always")
	elseif PDC.running then
		lines[#lines + 1] = PDC.text("row_time", remaining())
	end
	local apis, missing = PDC.World.support(), {}
	apis.auction = PDC.Auction.support().browse
	apis.scan = PDC.Auction.support().scan
	for _, name in ipairs({ "auction", "scan", "trainer", "vendor" }) do
		if not apis[name] then
			missing[#missing + 1] = PDC.text("source_" .. name)
		end
	end
	if missing[1] then
		lines[#lines + 1] = PDC.text("row_missing", table.concat(missing, ", "))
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
		if PDC.askedAlways then
			main.body:SetText((PDC.agreed() and "" or PDC.text("notice") .. "\n\n") .. PDC.text("notice_always"))
			main.toggle:SetText(PDC.text("agree_always"))
			main.toggle:SetWidth(196)
			styleButton(main.toggle, "gold")
			main.export:Hide()
		elseif PDC.asked and not PDC.running then
			main.body:SetText(PDC.text("notice"))
			main.toggle:SetText(PDC.text("agree"))
			main.toggle:SetWidth(196)
			styleButton(main.toggle, "gold")
			main.export:Hide()
		else
			main.body:SetText(table.concat(Window.lines(), "\n"))
			main.toggle:SetText(PDC.text(PDC.running and "button_stop" or "button_start"))
			main.toggle:SetWidth(110)
			styleButton(main.toggle, PDC.running and "active" or "gold")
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
	main.scrollWell:Show()
	main.scroll:Show()
	main.edit:SetText(text)
	main.edit:HighlightText()
	main.edit:SetFocus()
end
