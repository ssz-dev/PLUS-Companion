local _, PDC = ...

-- Ephemeral, read-only, opt-in UI adapter for current local map position.
-- Default is OFF. When enabled by the user in the Companion UI, it may read
-- only C_Map.GetBestMapForUnit and C_Map.GetPlayerMapPosition outside combat
-- and restricted areas. Coordinates are never stored, logged, exported, or
-- shared with the Collector.
local Safe, Gate = PDC.Safe, PDC.Gate
local GuideLocation = {}
PDC.GuideLocation = GuideLocation

local enabled = false

-- Build-specific, explicitly verified trainer coordinate sources.
-- Empty by default for build 1.60.1.71619 because no verified, permitted
-- coordinate dataset is bundled. Arbitrary fields on Collector NPC records
-- are never trusted.
GuideLocation.verifiedSources = {}

function GuideLocation.isEnabled()
	return enabled
end

function GuideLocation.setEnabled(flag)
	enabled = flag and true or false
	return enabled
end

function GuideLocation.toggle()
	enabled = not enabled
	return enabled
end

local function mapApi()
	local ok, map = pcall(function() return C_Map end)
	if not ok or type(map) ~= "table" then
		return nil
	end
	return Safe.table(map)
end

function GuideLocation.support()
	local map = mapApi()
	return map ~= nil
		and type(map.GetBestMapForUnit) == "function"
		and type(map.GetPlayerMapPosition) == "function"
end

local function validCoord(value)
	local n = Safe.number(value)
	if not n or n ~= n or n < 0 or n > 1 then
		return nil
	end
	return n
end

local function extractXY(pos)
	local x = validCoord(pos.x)
	local y = validCoord(pos.y)
	if x and y then
		return x, y
	end
	if type(pos.GetXY) == "function" then
		local ok, gx, gy = pcall(pos.GetXY, pos)
		if ok then
			x = validCoord(gx)
			y = validCoord(gy)
			if x and y then
				return x, y
			end
		end
	end
	return nil, nil
end

-- Returns an ephemeral table describing the current read-only position state.
-- Never writes to any persistent or module-level coordinate cache.
function GuideLocation.read(blockedReason)
	if not enabled then
		return { state = "off" }
	end
	local reason = blockedReason or PDC.blocked
	if not reason then
		if not Safe.available() then return { state = "blocked" } end
		local ok, available = pcall(Gate.available)
		if not ok or not available then return { state = "blocked" } end
		local readable, gateReason = pcall(Gate.reason)
		if not readable then return { state = "blocked" } end
		reason = gateReason
	end
	if reason then
		return { state = "blocked", reason = reason }
	end
	local map = mapApi()
	if not map or type(map.GetBestMapForUnit) ~= "function" or type(map.GetPlayerMapPosition) ~= "function" then
		return { state = "unsupported" }
	end
	local okMap, rawMap = pcall(map.GetBestMapForUnit, "player")
	if not okMap then
		return { state = "unavailable" }
	end
	local mapID, mapWhy = Safe.id(rawMap)
	if not mapID then
		return { state = mapWhy == "secret" and "secret" or "unavailable" }
	end
	local okPos, rawPos = pcall(map.GetPlayerMapPosition, mapID, "player")
	if not okPos then
		return { state = "unavailable", mapID = mapID }
	end
	local pos, posWhy = Safe.table(rawPos)
	if not pos then
		return { state = posWhy == "secret" and "secret" or "unavailable", mapID = mapID }
	end
	local safeXY, x, y = pcall(extractXY, pos)
	if not safeXY or not x or not y then
		return { state = "unavailable", mapID = mapID }
	end
	return { state = "ok", mapID = mapID, x = x, y = y }
end

local function verifiedEntry(npcId, build)
	if not build or not Safe.id(npcId) then
		return nil
	end
	local entry = GuideLocation.verifiedSources[npcId]
	if type(entry) ~= "table" or entry.verified ~= true or entry.build ~= build then
		return nil
	end
	local source = Safe.text(entry.source, PDC.LIMITS.name)
	local mapID = Safe.id(entry.mapID)
	local x = validCoord(entry.x)
	local y = validCoord(entry.y)
	if not source or not mapID or not x or not y then
		return nil
	end
	local width = Safe.number(entry.mapWidth)
	local height = Safe.number(entry.mapHeight)
	local hasScale = width and height and width > 0 and height > 0 and width == width and height == height
	local unit = hasScale and (entry.unit == "m" or entry.unit == "yd") and entry.unit or nil
	hasScale = hasScale and unit ~= nil
	return {
		mapID = mapID,
		x = x,
		y = y,
		source = source,
		hasScale = hasScale and true or false,
		mapWidth = hasScale and width or nil,
		mapHeight = hasScale and height or nil,
		unit = unit,
	}
end

-- Finds the nearest trainer among candidate offers ONLY when:
-- 1. Opt-in position read succeeded with a valid current mapID + (x, y).
-- 2. The trainer has an explicitly verified, build-specific coordinate entry
--    for the exact same mapID.
-- Straight-line distance is never presented as a walking route; physical units
-- are reported only when verified map dimensions exist for that mapID.
function GuideLocation.nearest(offers, playerPos)
	if type(offers) ~= "table" or not playerPos or playerPos.state ~= "ok" or not playerPos.mapID then
		return nil
	end
	local mapID, playerX, playerY = Safe.id(playerPos.mapID), validCoord(playerPos.x), validCoord(playerPos.y)
	if not mapID or not playerX or not playerY then return nil end
	local build = PDC.Store and PDC.Store.build
	local best, referenceWidth, referenceHeight, referenceUnit
	for _, offer in ipairs(offers) do
		local entry = verifiedEntry(offer.npc, build)
		if entry and entry.mapID == mapID then
			local dx = entry.x - playerX
			local dy = entry.y - playerY
			-- Never mix dimensionless and scaled distances, units or inconsistent
			-- scale attestations. No physical closest claim without a common scale.
			if not entry.hasScale then return nil, "scale" end
			if referenceWidth and (entry.mapWidth ~= referenceWidth or entry.mapHeight ~= referenceHeight or entry.unit ~= referenceUnit) then
				return nil, "scale"
			end
			referenceWidth, referenceHeight, referenceUnit = entry.mapWidth, entry.mapHeight, entry.unit
			local px, py = dx * entry.mapWidth, dy * entry.mapHeight
			local sortDist = math.sqrt(px * px + py * py)
			local displayDist = math.floor(sortDist + 0.5)
			local better = not best
				or sortDist < best.sortDist
				or (sortDist == best.sortDist and offer.npc < best.npc)
				or (sortDist == best.sortDist and offer.npc == best.npc and offer.id < best.offer.id)
			if better then
				best = {
					offer = offer,
					npc = offer.npc,
					npcName = offer.npcName,
					mapID = mapID,
					sortDist = sortDist,
					distance = displayDist,
					hasScale = entry.hasScale,
					unit = entry.unit,
					source = entry.source,
				}
			end
		end
	end
	return best
end
