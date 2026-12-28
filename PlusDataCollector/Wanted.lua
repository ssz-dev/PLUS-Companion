local _, PDC = ...

-- What the PLUS guides still miss. Names come from the PLUS name register:
-- a German name only stands here if Blizzard has published it. Without one the
-- German record is found by the ID of the English one, never by guessing.
local Wanted = {}
PDC.Wanted = Wanted

Wanted.names = {
	{ enUS = "Rip", open = true },
	{ enUS = "Ferocious Bite", open = true },
	{ enUS = "Prowl", open = true },
	{ enUS = "Poised", open = true },
	{ enUS = "Maul", open = true },
	{ enUS = "Rebirth", open = true },
	{ enUS = "Arcane Blast", deDE = "Arkanschlag" },
	{ enUS = "Shred", deDE = "Schreddern" },
	{ enUS = "Claw", deDE = "Klaue" },
	{ enUS = "Rake", deDE = "Krallenhieb" },
	{ enUS = "Cat Form", deDE = "Katzengestalt" },
	{ enUS = "Shifting Power", deDE = "Machtverschiebung" },
	{ enUS = "Bear Form", deDE = "Bärengestalt" },
	{ enUS = "Growl", deDE = "Knurren" },
	{ enUS = "Swipe", deDE = "Prankenhieb" },
	{ enUS = "Primal Bite", deDE = "Urtümlicher Biss" },
	{ enUS = "Frenzied Regeneration", deDE = "Rasende Regeneration" },
	{ enUS = "Fireball", deDE = "Feuerball" },
	{ enUS = "Scorch", deDE = "Versengen" },
	{ enUS = "Fire Blast", deDE = "Feuerschlag" },
}

-- These only change the order of work. They are never stored.
local FIRST_CLASS = { DRUID = true, MAGE = true }
local FIRST_LINE = { ["Feral"] = true, ["Feral Combat"] = true, ["Wildkampf"] = true, ["Wilder Kampf"] = true }

function Wanted.rank(name, line)
	if line and FIRST_LINE[line] then
		return 1
	end
	for _, entry in ipairs(Wanted.names) do
		if name and (name == entry.enUS or name == entry.deDE) then
			return 1
		end
	end
	local class = PDC.Safe.text((UnitClassBase("player")), 40)
	return class and FIRST_CLASS[class] and 2 or 3
end

-- Calls "found" for every wanted name in one language. One pass over the
-- records, because an open status window asks again every few seconds. Talents
-- without a spell of their own count too.
local function search(shelf, wanted, found)
	for id, record in pairs(shelf.spell or {}) do
		if wanted[record.name or false] then
			found(wanted[record.name], "spell", id)
		end
	end
	for id, record in pairs(shelf.talent or {}) do
		for _, entry in ipairs(record.entries or {}) do
			if wanted[entry.name or false] then
				found(wanted[entry.name], "talent", id, entry.id)
			end
		end
	end
end

local function named(shelf, kind, id, entryId)
	local record = shelf[kind] and shelf[kind][id]
	if not record or not entryId then
		return record and record.name ~= nil or false
	end
	for _, entry in ipairs(record.entries or {}) do
		if entry.id == entryId then
			return entry.name ~= nil
		end
	end
	return false
end

-- For every name: which languages are there, joined by the ID.
function Wanted.status()
	local db = PlusDataCollectorDB
	local build = db and db.builds[PDC.Store.build]
	local locales = build and build.locales or {}
	local german = locales.deDE or {}
	local result, english, translated = {}, {}, {}
	for index, entry in ipairs(Wanted.names) do
		result[index] = { name = entry.enUS, open = entry.open, enUS = false, deDE = false }
		english[entry.enUS] = result[index]
		if entry.deDE then
			translated[entry.deDE] = result[index]
		end
	end
	search(locales.enUS or {}, english, function(entry, kind, id, entryId)
		entry.enUS = true
		entry.deDE = entry.deDE or named(german, kind, id, entryId)
	end)
	search(german, translated, function(entry)
		entry.deDE = true
	end)
	return result
end
