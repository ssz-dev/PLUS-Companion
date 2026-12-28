local _, PDC = ...

PDC.VERSION = "1.3.0"
PDC.SCHEMA = 1  -- the layout 1.1.2 knows. It has not changed
PDC.LAYOUT = 2  -- what 1.2.0 adds to it: new kinds and fields, nothing moved
PDC.CONSENT = 2 -- 2: also auction house, trainers, vendors, characters spoken to
PDC.TESTED_INTERFACE = 16001

-- Hard limits. Reaching one stops or skips, it never deletes anything.
PDC.LIMITS = {
	bytes = 6 * 1024 * 1024, -- estimated size of the whole database
	record = 16 * 1024,      -- one record
	text = 2000,             -- one text field, in bytes
	name = 160,
	lines = 40,              -- lines of one tooltip
	builds = 4,
	kinds = { -- records per build and language
		spell = 2000,
		talent = 900,
		item = 4000,
		recipe = 1200,
		quest = 1200,
		npc = 2500,
		object = 400,
		loot = 2500,
		trade = 8000,        -- item IDs seen in the auction house, about 100 bytes each
		lesson = 2500,       -- spells a trainer offers
		craft = 1200,        -- the same, where the trainer only names an item
		goods = 3000,        -- items a vendor offers
		class = 30,
		profession = 60,
	},
	queue = 1500,            -- waiting lookups
	perTick = 2,             -- lookups per tick
	tick = 0.25,             -- seconds
	attempts = 3,            -- tries for data the client has not loaded yet
	retry = 2,               -- seconds between tries
	requests = 6000,         -- load requests per run, never more than perTick at once
	runSeconds = 4 * 3600,   -- a run ends by itself, also across a reload
	slots = 1000,            -- spell book slots
	nodes = 400,             -- talent nodes
	ranks = 10,
	sources = 30,            -- loot sources per item
	lootSlots = 40,
	corpses = 500,           -- in memory only, the oldest makes room
	errors = 10,             -- then the run stops
	export = 100 * 1024,     -- text in the copy window
	-- Long lists from open windows are read in short steps.
	readTick = 0.1,          -- seconds
	readSeconds = 0.002,     -- working time per step, measured
	readMost = 100,          -- entries per step, whatever the clock says
	offers = 1000,           -- entries of one trainer or vendor
	restarts = 5,            -- a list that keeps changing is given up
	sellers = 60,            -- characters noted per offer
	batches = 8,             -- waiting pages of auction results
	browse = 20000,          -- entries of one page
	browseEvery = 3,         -- seconds between two looks at the whole result list
	feed = 20,               -- later details asked for at once
	feedMost = 400,          -- entries looked through per tick for them
	feedShare = 0.8,         -- of storage, items and requests, the rest is for the world
	scanEntries = 400000,
	scanWait = 120,          -- seconds until a scan without an answer is given up
	scanPause = 24 * 3600,   -- seconds between two scans, also across logins
	scanConfirm = 30,        -- seconds for the second click
}
