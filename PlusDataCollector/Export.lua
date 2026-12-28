local _, PDC = ...

-- Writes the database as JSON for the copy window. IDs become text keys.
local Export = {}
PDC.Export = Export

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function quote(text)
	return '"' .. text:gsub('[%c"\\]', function(char)
		return ESCAPES[char] or ("\\u%04x"):format(char:byte())
	end) .. '"'
end

local function isList(value)
	local count = 0
	for key in pairs(value) do
		if type(key) ~= "number" then
			return false
		end
		count = count + 1
	end
	return count > 0 and count == #value
end

local function write(value, out)
	local kind = type(value)
	if kind == "string" then
		out[#out + 1] = quote(value)
	elseif kind == "number" then
		out[#out + 1] = value == math.floor(value) and ("%d"):format(value) or ("%.6g"):format(value)
	elseif kind == "boolean" then
		out[#out + 1] = value and "true" or "false"
	elseif kind == "table" then
		if isList(value) then
			out[#out + 1] = "["
			for index, inner in ipairs(value) do
				if index > 1 then
					out[#out + 1] = ","
				end
				write(inner, out)
			end
			out[#out + 1] = "]"
			return
		end
		local keys = {}
		for key in pairs(value) do
			keys[#keys + 1] = key
		end
		table.sort(keys, function(a, b)
			if type(a) == type(b) then
				return a < b
			end
			return type(a) == "number"
		end)
		out[#out + 1] = "{"
		for index, key in ipairs(keys) do
			if index > 1 then
				out[#out + 1] = ","
			end
			out[#out + 1] = quote(type(key) == "number" and ("%d"):format(key) or key) .. ":"
			write(value[key], out)
		end
		out[#out + 1] = "}"
	else
		error("unexpected type")
	end
end

-- Returns the text, or nil and a reason.
local function missingIngredient(db)
	for _, build in pairs(db.builds) do
		for _, shelf in pairs(build.locales) do
			for _, recipe in pairs(shelf.recipe or {}) do
				for _, slot in ipairs(type(recipe.reagents) == "table" and recipe.reagents or {}) do
					for _, id in ipairs(type(slot) == "table" and type(slot.items) == "table" and slot.items or {}) do
						local item = (shelf.item or {})[id]
						if not item or type(item.name) ~= "string" or item.name == "" then return true end
					end
				end
			end
		end
	end
	return false
end

function Export.text(partial)
	local db = PlusDataCollectorDB
	if not db or next(db.builds) == nil then
		return nil, "export_none"
	end
	if PDC.locked then return nil, "export_locked" end
	if PDC.Gate.reason() then
		return nil, "export_wait"
	end
	if PDC.busy() then return nil, "export_busy" end
	if not partial and (PDC.interrupted or PDC.Queue.dropped > 0 or PDC.Queue.errors > 0
		or PDC.Capture.session.refused > 0 or missingIngredient(db)) then return nil, "export_partial" end
	if PDC.Store.sizeOf(db.builds) > PDC.LIMITS.export * 2 then
		return nil, "export_big"
	end
	local out = {}
	write({ schema = db.schema, layout = db.layout, addon = db.addon, builds = db.builds }, out)
	local text = table.concat(out)
	if #text > PDC.LIMITS.export then
		return nil, "export_big"
	end
	return text
end
