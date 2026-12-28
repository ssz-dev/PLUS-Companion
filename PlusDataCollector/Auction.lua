local _, PDC = ...

-- The auction house. Results that the player's own search has brought are read
-- along: the item ID, and the cheapest price of the day, rounded. Sellers,
-- bidders, auction numbers and single offers are never kept. Nothing is
-- searched, bid on, bought or sold here.
--
-- One thing is sent on request: the button for one complete list of the auction
-- house, for which this client documents C_AuctionHouse.ReplicateItems. It
-- needs two clicks, an open auction house and a client that reports ready.
local Safe, Store, Reader, Capture = PDC.Safe, PDC.Store, PDC.Reader, PDC.Capture
local LIMITS = PDC.LIMITS

local Auction = { epoch = 0 }
PDC.Auction = Auction
local recent = {} -- in-session daily browse observations, keyed by build:locale:itemId

function Auction.reset()
	Auction.epoch = Auction.epoch + 1
	Auction.pages = {}      -- result pages waiting to be read, in memory only
	Auction.lost = 0
	Auction.state = nil     -- of the scan: "ask", "wait", "read", "done", "silent"
	Auction.progress = 0
	Auction.full = false    -- no room for more item IDs
	Auction.lookPlanned, Auction.lastLook = nil, nil
end
Auction.reset()

function Auction.support()
	local house = type(C_AuctionHouse) == "table" and C_AuctionHouse or {}
	return {
		browse = type(house.GetBrowseResults) == "function",
		scan = type(house.ReplicateItems) == "function" and type(house.GetNumReplicateItems) == "function"
			and type(house.GetReplicateItemInfo) == "function" and type(house.IsThrottledMessageSystemReady) == "function",
	}
end

local function isOpen()
	local manager = C_PlayerInteractionManager
	return type(manager) == "table"
		and Safe.flag(manager.IsInteractingWithNpcOfType(Enum.PlayerInteractionType.Auctioneer)) == true
end

-- Items ------------------------------------------------------------------------

-- Two digits are enough to compare and say nothing about a single offer.
local function rounded(price)
	local step = 1
	while price / step >= 100 do
		step = step * 10
	end
	return math.floor(price / step + 0.5) * step
end

-- "low" and "high" are the cheapest and the dearest of the lowest prices of a
-- look, "n" counts the days on which the item was there.
function Auction.note(id, price, event)
	price = price and price > 0 and price < 1e12 and rounded(price) or nil
	local day, old = Store.day(), Store.get("trade", id)
	if day and day > 0 then
		local key = (Store.build or "") .. ":" .. (Store.locale or "") .. ":" .. id
		local seen = recent[key]
		if price then
			if not seen or seen.d ~= day or seen.scanOnly then
				recent[key] = { d = day, low = price, high = price }
			else
				seen.low = math.min(seen.low, price)
				seen.high = math.max(seen.high, price)
			end
		elseif not seen or seen.d ~= day then
			recent[key] = { d = day, scanOnly = true }
		end
	end
	if old and old.d == day and (not price or old.low and price >= old.low and price <= old.high) then
		if price and old.ev == "REPLICATE_ITEM_LIST_UPDATE" and event ~= "REPLICATE_ITEM_LIST_UPDATE" then
			local updated = Capture.copy(old)
			updated.ev = event
			return Capture.save("trade", id, updated)
		end
		return true
	end
	if not old and (Store.count("trade") >= LIMITS.kinds.trade or not PDC.Backlog.room()) then
		Auction.full = true
		return false
	end
	local record = old and Capture.copy(old) or { src = "auction", ev = event, t = day, n = 0 }
	if record.d ~= day then
		record.d, record.n = day, record.n + 1
		record.ev = event
	elseif price and record.ev == "REPLICATE_ITEM_LIST_UPDATE" then
		record.ev = event
	end
	if price then
		record.low = math.min(record.low or price, price)
		record.high = math.max(record.high or price, price)
	end
	return Capture.save("trade", id, record)
end

-- Search results ------------------------------------------------------------------

local function readPages()
	Reader.start("auction", function()
		local page = Auction.pages[1]
		if not page then
			return false
		end
		page.index = page.index + 1
		local row = page.index <= LIMITS.browse and Safe.table(page.rows[page.index])
		local key = row and Safe.table(row.itemKey)
		local id = key and Safe.id(key.itemID)
		if id then
			Auction.note(id, Safe.number(row.minPrice), page.event)
		elseif not row then
			table.remove(Auction.pages, 1)
			if #Auction.pages == 0 and PDC.Companion and PDC.Companion.notifyMarket then
				PDC.Companion.notifyMarket()
			end
		end
		return true
	end)
end

local function addPage(event, rows)
	if #Auction.pages >= LIMITS.batches then
		Auction.lost = Auction.lost + 1
		return
	end
	Auction.pages[#Auction.pages + 1] = { event = event, rows = rows, index = 0 }
	if not Reader.has("auction") then
		readPages()
	end
end

-- The next page of a list the player scrolls through.
function Auction.added(event, rows)
	rows = Safe.table(rows)
	if rows and not PDC.off.auction then
		addPage(event, rows)
	end
end

-- A new list. The client repeats this event with the same list again and again,
-- so the list is fetched at most every few seconds.
function Auction.updated(event)
	if Auction.lookPlanned or PDC.off.auction or not Auction.support().browse then
		return
	end
	Auction.lookPlanned = true
	local epoch = Auction.epoch
	local wait = math.max(0.3, (Auction.lastLook or -60) + LIMITS.browseEvery - GetTime())
	C_Timer.After(wait, function()
		if epoch ~= Auction.epoch then
			return
		end
		Auction.lookPlanned = nil
		if not PDC.collecting() then
			return
		end
		Auction.lastLook = GetTime()
		local ok, rows = pcall(C_AuctionHouse.GetBrowseResults)
		if not ok then
			PDC.fault("auction")
			return
		end
		Auction.added(event, rows)
	end)
end

-- One complete list, on request ------------------------------------------------------

local function scanLocked()
	local db, now = PlusDataCollectorDB, Safe.number(GetServerTime())
	local last = db and db.scanAt
	if not now or not last then
		return nil
	end
	local left = last + LIMITS.scanPause - now
	return left > 0 and left <= 2 * LIMITS.scanPause and left or nil
end

-- What the button says. "ready" and "ask" are the only states that react.
function Auction.scanState()
	if not Auction.support().scan then
		return "none"
	elseif PDC.off.scan then
		return "silent"
	elseif not PDC.running or not Safe.number(GetServerTime()) then
		return "off"
	elseif Auction.state == "read" and not Reader.has("scan") then
		Auction.state = "done"
	elseif Auction.state == "wait" or Auction.state == "read" then
		return Auction.state, Auction.progress
	end
	local left = scanLocked()
	if left then
		return Auction.state == "done" and "done" or Auction.state == "silent" and "silent" or "locked", math.ceil(left / 3600)
	elseif PDC.blocked then
		return "off"
	elseif not isOpen() then
		return "closed"
	elseif Safe.flag(C_AuctionHouse.IsThrottledMessageSystemReady()) ~= true then
		return "busy"
	end
	return Auction.state == "ask" and "ask" or "ready"
end

-- Called by a click on the button and by nothing else.
function Auction.scanClick()
	if not PDC.collecting() then
		return
	end
	local state = Auction.scanState()
	local epoch = Auction.epoch
	if state == "ready" then
		Auction.state = "ask"
		C_Timer.After(LIMITS.scanConfirm, function()
			if epoch == Auction.epoch and Auction.state == "ask" then
				Auction.state = nil
				PDC.changed()
			end
		end)
	elseif state == "ask" then
		-- Noted before the request: whatever happens next, it is not repeated.
		PlusDataCollectorDB.scanAt = Store.stamp()
		Auction.state, Auction.progress = "wait", 0
		C_Timer.After(LIMITS.scanWait, function()
			if epoch == Auction.epoch and Auction.state == "wait" then
				Auction.state = "silent"
				PDC.changed()
			end
		end)
		if not pcall(C_AuctionHouse.ReplicateItems) then
			Auction.state = "silent"
			PDC.fault("scan")
		end
	end
	PDC.changed()
end

-- The answer. The event comes again for every item the client then loads, so
-- only the first one with a list counts. The numbering starts at 0.
function Auction.replicated(event)
	if Auction.state ~= "wait" then
		return
	end
	local total = Safe.number(C_AuctionHouse.GetNumReplicateItems())
	if not total or total < 1 then
		return
	end
	Auction.state = "read"
	local most, index = math.min(total, LIMITS.scanEntries), -1
	Reader.start("scan", function()
		index = index + 1
		if index >= most or Safe.number(C_AuctionHouse.GetNumReplicateItems()) ~= total then
			Auction.state = "done"
			return false
		end
		-- Only the 17th value, the item, is taken. The unnamed ones before it
		-- include sellers and bidders and are dropped here.
		local _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, id = C_AuctionHouse.GetReplicateItemInfo(index)
		id = Safe.id(id)
		if id then
			Auction.note(id, nil, "REPLICATE_ITEM_LIST_UPDATE")
		end
		Auction.progress = math.floor((index + 1) / most * 100)
		return true
	end)
end

-- At the start, and after combat: what an open auction house already shows.
function Auction.catchUp(event)
	Auction.replicated(event)
	if isOpen() then
		Auction.updated(event)
	end
end

-- Read-only lookup of a locally observed, recent AH lowest price (within 2 days)
-- for the current build and locale. A persisted multi-day aggregate cannot
-- prove a price on its latest day (even equal extrema); only a session browse
-- or a single-day persisted range is evidence. No AH query or storage change.
function Auction.freshPrice(itemId)
	if not itemId or not Store.shelf then
		return nil
	end
	local record = Store.get("trade", itemId)
	if not record or not record.low or record.low <= 0 or not record.d then
		return nil
	end
	local today = Store.day()
	if not today or today <= 0 or record.d > today then
		return nil
	end
	local age = math.floor((today - record.d) / 86400)
	if age > 2 then
		return nil
	end
	local key = (Store.build or "") .. ":" .. (Store.locale or "") .. ":" .. itemId
	local seen = recent[key]
	if seen and seen.d == record.d then
		if seen.scanOnly then
			return nil
		end
		return seen.low, seen.high or seen.low, age
	end
	if record.ev == "REPLICATE_ITEM_LIST_UPDATE" then
		return nil
	end
	if record.t ~= record.d then
		return nil
	end
	return record.low, record.high or record.low, age
end
