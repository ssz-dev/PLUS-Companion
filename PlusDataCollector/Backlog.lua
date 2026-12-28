local _, PDC = ...

-- Nobody should have to visit a trainer twice because the lookups were not
-- finished in time. The lists already written are the memory: whatever stands
-- there without details is looked up later, also after the next login and far
-- away from the trainer, the vendor or the auction house.
local Store, Queue, LIMITS = PDC.Store, PDC.Queue, PDC.LIMITS

local Backlog = {}
PDC.Backlog = Backlog

-- The auction house comes last and only gets a share of storage and requests.
local LISTS = {
	{ from = "lesson", kind = "spell" }, { from = "goods", kind = "item", refs = true },
	{ from = "craft", kind = "item" }, { from = "quest", kind = "item", refs = true },
	{ from = "loot", kind = "item" }, { from = "trade", kind = "item", share = true },
}
local FEEDS = {}
for _, list in ipairs(LISTS) do
	FEEDS[list.from] = true
end

-- Collects item IDs referenced inside a stored quest or vendor barter record.
local function referencedItems(from, id, record)
	local ids = {}
	if from == "goods" then
		ids[1] = id
		for _, pay in ipairs(type(record.pays) == "table" and record.pays or {}) do
			local item = type(pay) == "table" and PDC.Safe.id(pay.item)
			if item then
				ids[#ids + 1] = item
			end
		end
		return ids
	end
	if from == "quest" then
		if type(record.giver) == "string" then
			local item = PDC.Safe.id(tonumber(record.giver:match("^item:(%d+)$")))
			if item then
				ids[#ids + 1] = item
			end
		end
		for _, field in ipairs({ "needs", "choices", "rewards" }) do
			for _, entry in ipairs(type(record[field]) == "table" and record[field] or {}) do
				local item = type(entry) == "table" and PDC.Safe.id(entry.id)
				if item then
					ids[#ids + 1] = item
				end
			end
		end
		return ids
	end
	ids[1] = id
	return ids
end

function Backlog.reset()
	Backlog.dirty = false -- there may be entries without details
	Backlog.found = false -- something new came in during this pass
	Backlog.asked = {}    -- each one once per run, whatever comes of it
	Backlog.list, Backlog.cursor = 1, nil
end
Backlog.reset()

function Backlog.begin()
	for kind in pairs(FEEDS) do
		Backlog.dirty = Backlog.dirty or Store.count(kind) > 0
	end
	Backlog.feed()
end

function Backlog.news(kind)
	if FEEDS[kind] then
		Backlog.dirty, Backlog.found = true, true
	end
end

-- Some storage always stays free for the world outside.
function Backlog.room()
	return Store.bytes < LIMITS.bytes * LIMITS.feedShare
end

local function open(list)
	local share = list.share and LIMITS.feedShare or 1
	return Store.count(list.kind) < LIMITS.kinds[list.kind] * share and Queue.requests < LIMITS.requests * share
		and (not list.share or Backlog.room())
end

-- Puts a few lookups into the slow queue whenever it has nearly run dry.
function Backlog.feed()
	if not Backlog.dirty or not PDC.running or PDC.blocked or Queue.size >= LIMITS.feed then
		return
	end
	for _ = 1, LIMITS.feedMost do
		local list = LISTS[Backlog.list]
		if not list then
			-- New entries may have slipped in behind the cursor: only a whole
			-- pass without one is the end.
			Backlog.dirty, Backlog.found = Backlog.found, false
			Backlog.list, Backlog.cursor = 1, nil
			break
		end
		local id, record
		local previous = Backlog.cursor
		if open(list) then
			id, record = next(Store.shelf[list.from] or {}, previous)
		end
		Backlog.cursor = id
		if not id then
			Backlog.list = Backlog.list + 1
		else
			local targets = list.refs and referencedItems(list.from, id, record) or { id }
			for _, targetId in ipairs(targets) do
				if not Backlog.asked[list.kind .. targetId] and not Store.complete(list.kind, targetId) then
					Backlog.asked[list.kind .. targetId] = true
					Queue.add(list.kind, targetId, { src = record.src, ev = record.ev }, 3)
					if Queue.size >= LIMITS.feed then
						if list.refs then
							Backlog.cursor = previous
						end
						Queue.wake()
						return
					end
				end
			end
		end
	end
	Queue.wake()
end
