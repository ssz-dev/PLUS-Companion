local _, PDC = ...

-- Decides whether the game may be asked at all right now.
local Gate = {}
PDC.Gate = Gate

function Gate.available()
	return type(InCombatLockdown) == "function"
		and type(C_RestrictedActions) == "table"
		and type(C_RestrictedActions.GetAddOnRestrictionState) == "function"
		and type(Enum) == "table"
		and type(Enum.AddOnRestrictionType) == "table"
		and type(Enum.AddOnRestrictionState) == "table"
end

local function restricted(kind)
	local state = PDC.Safe.number(C_RestrictedActions.GetAddOnRestrictionState(kind))
	-- An unreadable state counts as restricted. "Activating" does too.
	return state ~= Enum.AddOnRestrictionState.Inactive
end

-- Returns nil when reading is fine, otherwise "combat" or "restricted".
-- The chat restriction is left out: nothing here reads or sends chat.
function Gate.reason()
	if InCombatLockdown() then
		return "combat"
	end
	if restricted(Enum.AddOnRestrictionType.Combat) then
		return "combat"
	end
	if restricted(Enum.AddOnRestrictionType.Encounter)
		or restricted(Enum.AddOnRestrictionType.ChallengeMode)
		or restricted(Enum.AddOnRestrictionType.PvPMatch)
		or restricted(Enum.AddOnRestrictionType.Map) then
		return "restricted"
	end
	return nil
end
