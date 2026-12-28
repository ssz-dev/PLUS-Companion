local _, PDC = ...

-- Works off long lists in short steps: the offers of a trainer or vendor and
-- the results of the auction house. A step ends after a measured time and after
-- a fixed number of entries, whichever comes first. The ticker only exists
-- while there is a list.
local Reader = { jobs = {}, ticks = 0 }
PDC.Reader = Reader

function Reader.reset()
	Reader.jobs = {}
	Reader.sleep()
end

function Reader.sleep()
	if Reader.ticker then
		Reader.ticker:Cancel()
		Reader.ticker = nil
	end
end

function Reader.wake()
	if not Reader.ticker and #Reader.jobs > 0 and PDC.running and not PDC.blocked then
		Reader.ticker = C_Timer.NewTicker(PDC.LIMITS.readTick, function()
			Reader.tick()
		end)
	end
end

local function find(name)
	for index, job in ipairs(Reader.jobs) do
		if job.name == name then
			return index
		end
	end
end

function Reader.has(name)
	return find(name) ~= nil
end

-- "step" reads one entry and returns true while there is more. A job with the
-- same name is replaced, so a list is never read twice at a time. A window that
-- can close at any moment goes "first".
function Reader.start(name, step, first)
	Reader.cancel(name)
	table.insert(Reader.jobs, first and 1 or #Reader.jobs + 1, { name = name, step = step })
	Reader.wake()
end

function Reader.cancel(name)
	local index = find(name)
	if index then
		table.remove(Reader.jobs, index)
	end
	if #Reader.jobs == 0 then
		Reader.sleep()
	end
end

function Reader.tick()
	if PDC.expired() then
		PDC.stop("time")
		return
	end
	local reason = PDC.Gate.reason()
	if reason then
		PDC.pause(reason)
		return
	end
	local ends = GetTimePreciseSec() + PDC.LIMITS.readSeconds
	for _ = 1, PDC.LIMITS.readMost do
		local job = Reader.jobs[1]
		if not job then
			break
		end
		local ok, more = pcall(job.step)
		if not PDC.running then
			return -- the step has ended the run
		end
		if not ok then
			PDC.fault(job.name)
		end
		if (not ok or not more) and Reader.jobs[find(job.name)] == job then
			Reader.cancel(job.name)
		end
		if GetTimePreciseSec() >= ends then
			break
		end
	end
	Reader.ticks = Reader.ticks + 1
	PDC.Backlog.feed()
	if #Reader.jobs == 0 then
		Reader.sleep()
		PDC.changed()
	elseif Reader.ticks % 10 == 0 then
		PDC.changed()
	end
end
