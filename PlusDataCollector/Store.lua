local _, PDC = ...

-- PlusDataCollectorDB:
--   schema, addon, consent, run, hover
--   layout, always, hold, scanAt: since 1.2.0, unknown to and left alone by 1.1.2
--   builds[version] = { interface, locales[locale][kind][id] = record }
local Store = { bytes = 0, counts = {} }
PDC.Store = Store

local LOCALES = { deDE = true, enUS = true }

local function sizeOf(value, depth)
	local kind = type(value)
	if kind == "string" then
		return #value + 10
	elseif kind == "table" then
		if depth > 12 then -- the deepest record of our own ends at 10
			return PDC.LIMITS.bytes
		end
		local total = 8
		for key, inner in pairs(value) do
			total = total + sizeOf(key, depth + 1) + sizeOf(inner, depth + 1)
		end
		return total
	end
	return 12
end
Store.sizeOf = function(value)
	return sizeOf(value, 0)
end

function Store.stamp()
	local now = PDC.Safe.number(GetServerTime())
	return now and math.floor(now / 60) * 60 or 0
end

-- Auction house entries only carry the day.
function Store.day()
	local now = PDC.Safe.number(GetServerTime())
	return now and math.floor(now / 86400) * 86400 or 0
end

-- Which client is this? Returns false and a reason when it cannot be used.
function Store.identify()
	local version, build, _, interface = GetBuildInfo()
	version = PDC.Safe.text(version, 40)
	build = PDC.Safe.text(build, 20)
	interface = PDC.Safe.id(interface)
	local locale = PDC.Safe.text(GetLocale(), 10)
	if not version or not build or not interface or not locale then
		return false, "client"
	end
	Store.build = version .. "." .. build
	Store.interface = interface
	Store.locale = locale
	if not LOCALES[locale] then
		return false, "locale"
	end
	return true
end

-- Checks what the last session left. A database this version does not
-- understand stays untouched and blocks collecting.
function Store.check(db)
	if db == nil then
		return true
	end
	if type(db) ~= "table" or type(db.schema) ~= "number" or type(db.builds) ~= "table" then
		return false, "broken"
	end
	if db.schema ~= PDC.SCHEMA then
		return false, "schema"
	end
	if db.layout ~= nil and (type(db.layout) ~= "number" or db.layout > PDC.LAYOUT) then
		return false, "schema"
	end
	for _, build in pairs(db.builds) do
		if type(build) ~= "table" or type(build.locales) ~= "table" then
			return false, "broken"
		end
		for _, locale in pairs(build.locales) do
			if type(locale) ~= "table" then
				return false, "broken"
			end
			for _, records in pairs(locale) do
				if type(records) ~= "table" then
					return false, "broken"
				end
				for _, record in pairs(records) do
					if type(record) ~= "table" then
						return false, "broken"
					end
				end
			end
		end
	end
	return true
end

function Store.create()
	PlusDataCollectorDB = {
		schema = PDC.SCHEMA,
		layout = PDC.LAYOUT,
		addon = PDC.VERSION,
		builds = {},
	}
end

local function buildCount(db)
	local count = 0
	for _ in pairs(db.builds) do
		count = count + 1
	end
	return count
end

-- Opens the shelf for this build and language. With "look" nothing is created.
function Store.open(look)
	local db = PlusDataCollectorDB
	local build = db.builds[Store.build]
	if look and not (build and build.locales[Store.locale]) then
		return false, "empty"
	end
	if not build then
		if buildCount(db) >= PDC.LIMITS.builds then
			return false, "builds"
		end
		build = { interface = Store.interface, locales = {} }
		db.builds[Store.build] = build
	end
	build.locales[Store.locale] = build.locales[Store.locale] or {}
	Store.shelf = build.locales[Store.locale]
	Store.bytes = sizeOf(db, 0)
	Store.counts = {}
	for kind in pairs(PDC.LIMITS.kinds) do
		local count = 0
		for _ in pairs(Store.shelf[kind] or {}) do
			count = count + 1
		end
		Store.counts[kind] = count
	end
	return true
end

function Store.close()
	Store.shelf = nil
end

function Store.get(kind, id)
	local records = Store.shelf and Store.shelf[kind]
	return records and records[id]
end

function Store.count(kind)
	return Store.counts[kind] or 0
end

-- Complete means: known, and nothing was still loading when it was written.
function Store.complete(kind, id)
	local record = Store.get(kind, id)
	if not record then
		return false
	end
	for _, why in pairs(record.miss or {}) do
		if why == "not-loaded" then
			return false
		end
	end
	return true
end

function Store.put(kind, id, record)
	if not Store.shelf then
		return false, "closed"
	end
	local size = Store.sizeOf(record)
	if size > PDC.LIMITS.record then
		return false, "record"
	end
	local old = Store.get(kind, id)
	if not old and Store.counts[kind] >= PDC.LIMITS.kinds[kind] then
		return false, "kind"
	end
	local grown = size - (old and Store.sizeOf(old) or -24)
	if Store.bytes + grown > PDC.LIMITS.bytes then
		return false, "full"
	end
	Store.shelf[kind] = Store.shelf[kind] or {}
	Store.shelf[kind][id] = record
	Store.bytes = Store.bytes + grown
	if not old then
		Store.counts[kind] = Store.counts[kind] + 1
	end
	return true, old == nil
end
