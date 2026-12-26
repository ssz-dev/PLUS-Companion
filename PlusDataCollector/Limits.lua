local _, PDC = ...

PDC.VERSION = "1.1.2"
PDC.SCHEMA = 1
PDC.TESTED_INTERFACE = 16001

-- Hard limits. Reaching one stops or skips, it never deletes anything.
PDC.LIMITS = {
	bytes = 3 * 1024 * 1024, -- estimated size of the whole database
	record = 16 * 1024,      -- one record
	text = 2000,             -- one text field, in bytes
	name = 160,
	lines = 40,              -- lines of one tooltip
	builds = 4,
	kinds = { -- records per build and language
		spell = 2000,
		talent = 900,
		item = 2500,
		recipe = 1200,
		quest = 1200,
		npc = 1200,
		object = 400,
		loot = 2500,
	},
	queue = 1500,            -- waiting lookups
	perTick = 2,             -- lookups per tick
	tick = 0.25,             -- seconds
	attempts = 3,            -- tries for data the client has not loaded yet
	retry = 2,               -- seconds between tries
	requests = 400,          -- load requests per run
	runSeconds = 4 * 3600,   -- a run ends by itself, also across a reload
	slots = 1000,            -- spell book slots
	nodes = 400,             -- talent nodes
	ranks = 10,
	sources = 30,            -- loot sources per item
	lootSlots = 40,
	corpses = 500,           -- in memory only
	errors = 10,             -- then the run stops
	export = 100 * 1024,     -- text in the copy window
}
