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

-- Name by ID for one language. Talents without a spell of their own count too.
local function names(shelf)
	local result = {}
	for id, record in pairs(shelf and shelf.spell or {}) do
		result["spell:" .. id] = record.name
	end
	for _, record in pairs(shelf and shelf.talent or {}) do
		for _, entry in ipairs(record.entries or {}) do
			result["talent:" .. entry.id] = entry.name
		end
	end
	return result
end

-- For every name: which languages are there, joined by the ID.
function Wanted.status()
	local db = PlusDataCollectorDB
	local build = db and db.builds[PDC.Store.build]
	local locales = build and build.locales or {}
	local english, german = names(locales.enUS), names(locales.deDE)
	local result = {}
	for _, entry in ipairs(Wanted.names) do
		local hasEnglish, hasGerman = false, false
		for key, name in pairs(english) do
			if name == entry.enUS then
				hasEnglish = true
				hasGerman = hasGerman or german[key] ~= nil
			end
		end
		for _, name in pairs(german) do
			hasGerman = hasGerman or name == entry.deDE
		end
		result[#result + 1] = { name = entry.enUS, open = entry.open, enUS = hasEnglish, deDE = hasGerman }
	end
	return result
end
