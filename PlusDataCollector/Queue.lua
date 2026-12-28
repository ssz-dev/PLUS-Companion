local _, PDC = ...

-- Works off lookups in small steps, so that nothing is felt while playing.
-- The ticker only exists while there is work.
local Queue = { handlers = {} }
PDC.Queue = Queue

function Queue.reset()
	Queue.lists = { {}, {}, {} }
	Queue.heads = { 1, 1, 1 }
	Queue.pending = {}
	Queue.waiting = {}
	Queue.size = 0
	Queue.dropped = 0
	Queue.errors = 0
	Queue.requests = 0
	Queue.ticks = 0
	Queue.sleep()
end

function Queue.sleep()
	if Queue.ticker then
		Queue.ticker:Cancel()
		Queue.ticker = nil
	end
end

function Queue.wake()
	if not Queue.ticker and (Queue.size > 0 or PDC.Backlog.dirty) and PDC.running and not PDC.blocked then
		Queue.ticker = C_Timer.NewTicker(PDC.LIMITS.tick, function()
			Queue.tick()
		end)
	end
end

-- rank 1 first: what PLUS is waiting for. 2: druid and mage. 3: the rest.
function Queue.add(kind, id, data, rank)
	local key = kind .. ":" .. id
	if Queue.pending[key] then
		return false
	end
	if Queue.size >= PDC.LIMITS.queue then
		Queue.dropped = Queue.dropped + 1
		return false
	end
	local list = Queue.lists[rank or 3]
	local job = { kind = kind, id = id, key = key, data = data or {}, tries = 0 }
	list[#list + 1] = job
	Queue.pending[key] = job
	Queue.size = Queue.size + 1
	if Queue.size == 1 then PDC.Companion.refreshCollector() end
	Queue.wake()
	return true
end

local function nextJob()
	local now = GetTime()
	for index, job in ipairs(Queue.waiting) do
		if job.due <= now then
			table.remove(Queue.waiting, index)
			return job
		end
	end
	for rank = 1, 3 do
		local list, head = Queue.lists[rank], Queue.heads[rank]
		local job = list[head]
		if job then
			list[head] = false
			Queue.heads[rank] = head + 1
			return job
		end
		if head > 1 then
			Queue.lists[rank], Queue.heads[rank] = {}, 1
		end
	end
end

local function finish(job)
	Queue.pending[job.key] = nil
	Queue.size = Queue.size - 1
end

local function run(job)
	job.tries = job.tries + 1
	job.last = job.tries >= PDC.LIMITS.attempts
	local ok, result = pcall(Queue.handlers[job.kind], job)
	if not Queue.pending[job.key] then
		return -- the handler has ended the run
	end
	if not ok then
		finish(job)
		PDC.fault()
	elseif result == "wait" and not job.last then
		job.due = GetTime() + PDC.LIMITS.retry
		Queue.waiting[#Queue.waiting + 1] = job
	else
		finish(job)
	end
end

-- The client says that data has arrived. The auction house makes thousands of
-- these events, so the job is looked up and never searched for.
function Queue.loaded(kind, id)
	local job = id and Queue.pending[kind .. ":" .. id]
	if job and job.due then
		job.due = 0
	end
end

-- Asking the client to load something is limited per run.
function Queue.mayRequest()
	if Queue.requests >= PDC.LIMITS.requests then
		return false
	end
	Queue.requests = Queue.requests + 1
	return true
end

function Queue.tick()
	if PDC.expired() then
		PDC.stop("time")
		return
	end
	local reason = PDC.Gate.reason()
	if reason then
		PDC.pause(reason)
		return
	end
	for _ = 1, PDC.LIMITS.perTick do
		local job = nextJob()
		if not job then
			break
		end
		run(job)
		if not PDC.running then
			return
		end
	end
	Queue.ticks = Queue.ticks + 1
	PDC.Backlog.feed()
	if Queue.size == 0 and not PDC.Backlog.dirty then
		Queue.sleep()
		PDC.changed()
	elseif Queue.ticks % 8 == 0 then
		PDC.changed() -- an open status window counts along
	else
		PDC.Companion.refreshCollector()
	end
end

Queue.reset()
