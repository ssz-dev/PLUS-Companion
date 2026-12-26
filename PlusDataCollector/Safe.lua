local _, PDC = ...

-- Every value from the game passes through here before anything else touches it.
-- A secret value is reported as "secret" and dropped. It is never compared,
-- joined, measured, stored or passed on.
local Safe = {}
PDC.Safe = Safe

function Safe.available()
	return type(issecretvalue) == "function"
		and type(canaccessvalue) == "function"
		and type(canaccesstable) == "function"
end

function Safe.value(value)
	if issecretvalue(value) then
		return nil, "secret"
	end
	if value == nil then
		return nil, "unavailable"
	end
	if not canaccessvalue(value) then
		return nil, "secret"
	end
	return value
end

function Safe.table(value)
	local result, why = Safe.value(value)
	if result == nil then
		return nil, why
	end
	if type(result) ~= "table" then
		return nil, "unavailable"
	end
	if not canaccesstable(result) then
		return nil, "secret"
	end
	return result
end

function Safe.number(value)
	local result, why = Safe.value(value)
	if result == nil then
		return nil, why
	end
	if type(result) ~= "number" or result ~= result or result > 1e15 or result < -1e15 then
		return nil, "unavailable"
	end
	return result
end

function Safe.id(value)
	local result, why = Safe.number(value)
	if result == nil then
		return nil, why
	end
	if result < 1 or result > 2147483647 or result ~= math.floor(result) then
		return nil, "unavailable"
	end
	return result
end

function Safe.flag(value)
	local result, why = Safe.value(value)
	if result == nil then
		return nil, why
	end
	if type(result) ~= "boolean" then
		return nil, "unavailable"
	end
	return result
end

function Safe.text(value, limit)
	local result, why = Safe.value(value)
	if result == nil then
		return nil, why
	end
	if type(result) ~= "string" or result == "" then
		return nil, "unavailable"
	end
	if #result > (limit or PDC.LIMITS.text) then
		return nil, "too-long"
	end
	-- A link to a player never belongs in the data.
	if result:find("|Hplayer", 1, true) or result:find("|HBNplayer", 1, true) then
		return nil, "private"
	end
	return result
end

-- Finds the name as a word of its own, so "Al" does not hide "Alles".
local function containsName(text, name)
	text, name = text:lower(), name:lower()
	local first, last = text:find(name, 1, true)
	while first do
		local before, after = text:sub(first - 1, first - 1), text:sub(last + 1, last + 1)
		if first == 1 then
			before = ""
		end
		if not before:find("[%w\128-\255]") and not after:find("[%w\128-\255]") then
			return true
		end
		first, last = text:find(name, first + 1, true)
	end
	return false
end

-- Quest texts can address the player by name. The name is only compared in
-- memory. If it cannot be read, the text counts as private.
function Safe.publicText(value, limit)
	local result, why = Safe.text(value, limit)
	if result == nil then
		return nil, why
	end
	local own = Safe.text((UnitName("player")), PDC.LIMITS.name)
	if own == nil or containsName(result, own) then
		return nil, "private"
	end
	return result
end

-- Takes the pair a Safe function returns and notes a missing value with its reason.
function Safe.put(record, key, value, why)
	if value ~= nil then
		record[key] = value
		return
	end
	record.miss = record.miss or {}
	record.miss[key] = why or "unavailable"
end
