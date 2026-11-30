--!strict
-- Each session's merge request, for the sidebar's badges, the hover card
-- and the panel: the merge request of the branch the session works on, from
-- GitLab through glab, kept up to date by the plugin itself.
--
-- A session's project is its folder's on this Mac (or its project's
-- folder's), read from its git remotes once and kept, and its merge
-- request is that project's own from the session's branch: never one found
-- by its branch's name alone, since every project has a `main`. A session
-- whose project can't be told here shows none.
--
-- How often a session is asked depends on how much it matters now: one on
-- screen (its row, its card, its panel) or working, every half minute; one
-- touched in the last fortnight, every ten minutes; older ones out of
-- sight, never. One GraphQL ask per host covers many projects and branches
-- (aliases). What was last heard is kept, so badges show at launch.
--
--   watch.mr(session_id)    in a build function: a function reading that
--                           session's merge request as it changes (nil:
--                           none), asked often while the build stands
--   watch.on_change(fn)     `fn(session_id)` as a session's moves
--   watch.current(id)       that session's as it stands (nil: none)

local BEAT = 30
local HOT = 1
local WARM = 20
local RECENT_DAYS = 14
-- One ask covers this many projects, and branches, at most.
local BATCH_PROJECTS, BATCH_BRANCHES = 20, 60
-- Folders looked up per round, at most.
local LOOKUPS = 8
-- After a failed ask, the next waits longer each time (beats, doubling).
local BACKOFF_FIRST, BACKOFF_MAX = 1, 30
local KEPT = "watch.v1"

return function(zeron: any, mrs: any)
	local M = {}
	local known: { [string]: any } = {}
	local cells: { [string]: any } = {}
	local function cell(id: string): any
		local c = cells[id]
		if not c then
			c = ui.state(`gitlab_mr.{id}`, if known[id] == nil then false else known[id])
			cells[id] = c
		end
		return c
	end
	local listeners: { (id: string) -> () } = {}
	-- Each folder's project (or false: none), and each session's.
	local projects: { [string]: any } = {}
	local shown: { [string]: number } = {}
	local beat = 0
	local asked_at: { [string]: number } = {}

	-- GitLab's merge request as a badge reads it.
	local function record(n: any): any
		return {
			number = tonumber(n.iid),
			title = n.title,
			url = n.webUrl,
			state = mrs.state_of(n.state, n.draft),
			base = n.targetBranch,
			head = n.sourceBranch,
			approved = n.approved == true,
			ci = mrs.ci_of(n.headPipeline and n.headPipeline.status),
		}
	end

	local failures = 0
	local resume_at = 0
	local function failed_ask()
		failures += 1
		resume_at = beat + math.min(BACKOFF_MAX, BACKOFF_FIRST * 2 ^ (failures - 1))
	end

	local function publish(changes: { [string]: any })
		local moved: { string } = {}
		for id, mr in changes do
			if known[id] == nil or ui.json.encode(known[id]) ~= ui.json.encode(mr) then
				known[id] = mr
				if cells[id] then
					cells[id]:set(mr)
				end
				table.insert(moved, id)
			end
		end
		if #moved > 0 then
			mrs.keep(KEPT, known)
			for _, id in moved do
				for _, listen in listeners do
					local ok, why = pcall(listen, id)
					if not ok then
						print(`gitlab: a merge request's listener failed: {why}`)
					end
				end
			end
		end
	end

	-- The branch a session works on: the one its latest run started on,
	-- else the one it was made on.
	local function branch_of(s: any): string?
		local b = s.source_branch or s.branch
		return if type(b) == "string" and b ~= "" then b else nil
	end

	local function every(id: string, s: any, now: number): number?
		local on_screen = (shown[id] or 0) > 0
		local working = s.status == "working" or s.status == "input"
		if on_screen or working then
			return HOT
		end
		local recent = type(s.updated) == "number" and now - s.updated < RECENT_DAYS * 86400
		return if recent then WARM else nil
	end

	type Ask = { id: string, branch: string }
	type Batch = { host: string, projects: { { path: string, sessions: { Ask } } } }

	local function ask(batch: Batch, done: () -> ())
		local asks: { { path: string, branches: { string } } } = {}
		for _, p in batch.projects do
			local seen: { [string]: boolean } = {}
			local branches: { string } = {}
			for _, s in p.sessions do
				if not seen[s.branch] then
					seen[s.branch] = true
					table.insert(branches, s.branch)
				end
			end
			table.insert(asks, { path = p.path, branches = branches })
		end
		mrs.by_branches(batch.host, asks):after(function(answer: any)
			failures = 0
			local changes: { [string]: any } = {}
			for _, p in batch.projects do
				local per = answer.projects[p.path] or {}
				for _, s in p.sessions do
					local list = per[s.branch] or {}
					-- (An open one first: a branch reused after its merge
					-- request merged shows the new one.)
					local found = nil
					for _, n in list do
						if n.state == "opened" then
							found = n
							break
						end
					end
					found = found or list[1]
					changes[s.id] = if found then record(found) else false
				end
			end
			publish(changes)
			done()
		end, function(why: string)
			print(`gitlab: asking {batch.host} failed: {why}`)			failed_ask()
			done()
		end)
	end

	local round: () -> ()
	local soon_armed = false
	local function soon()
		if not soon_armed then
			soon_armed = true
			ui.after(500, function()
				soon_armed = false
				round()
			end)
		end
	end

	-- Session `id`'s project, from its folder or its project's: "known",
	-- "looking", or "none" here.
	local looking: { [string]: boolean } = {}
	local function lookup(id: string, s: any, start: boolean): string
		local project = if s.project then zeron.context_of("project", s.project) else nil
		for _, f in { s.cwd, project and project.path } do
			if type(f) == "string" and f ~= "" and projects[f] ~= false then
				if projects[f] then
					projects[`session:{id}`] = projects[f]
					return "known"
				end
				if not looking[f] and start then
					looking[f] = true
					mrs.project(f):after(function(p: any)
						looking[f] = nil
						projects[f] = p
						soon()
					end, function()
						looking[f] = nil
						projects[f] = false
						soon()
					end)
				end
				return "looking"
			end
		end
		return "none"
	end

	local busy = false
	function round()
		if busy or beat < resume_at then
			return
		end
		local now = os.time()
		-- host -> path -> sessions due
		local due: { [string]: { [string]: { Ask } } } = {}
		local lookups = 0
		local unknown: { [string]: any } = {}
		for id, s in zeron.sessions() do
			local branch = branch_of(s)
			local period = branch and every(id, s, now)
			if not branch or not period then
				continue
			end
			if (asked_at[id] or -math.huge) + period > beat then
				continue
			end
			local p = projects[`session:{id}`]
			if not p then
				local found = lookup(id, s, lookups < LOOKUPS)
				if found == "looking" then
					lookups += 1
					continue
				end
				p = projects[`session:{id}`]
			end
			if p then
				due[p.host] = due[p.host] or {}
				due[p.host][p.path] = due[p.host][p.path] or {}
				table.insert(due[p.host][p.path], { id = id, branch = branch :: string })
				asked_at[id] = beat
			elseif known[id] ~= false then
				unknown[id] = false
			end
		end
		if next(unknown) then
			publish(unknown)
		end
		local batches: { Batch } = {}
		for host, by_path in due do
			local paths: { string } = {}
			for path in by_path do
				table.insert(paths, path)
			end
			table.sort(paths)
			local batch: Batch = { host = host, projects = {} }
			local branches = 0
			for _, path in paths do
				local sessions = by_path[path]
				if #batch.projects >= BATCH_PROJECTS or (branches + #sessions > BATCH_BRANCHES and #batch.projects > 0) then
					table.insert(batches, batch)
					batch, branches = { host = host, projects = {} }, 0
				end
				table.insert(batch.projects, { path = path, sessions = sessions })
				branches += #sessions
			end
			if #batch.projects > 0 then
				table.insert(batches, batch)
			end
		end
		if #batches == 0 then
			return
		end
		busy = true
		local left = #batches
		for _, b in batches do
			ask(b, function()
				left -= 1
				if left == 0 then
					busy = false
				end
			end)
		end
	end

	-- What was heard last time, at once; then GitLab.
	mrs.cached(KEPT, function(value: any?)
		if type(value) == "table" and next(known) == nil then
			publish(value)
		end
	end)
	soon()
	ui.every(BEAT * 1000, function()
		beat += 1
		round()
	end)
	ui.command {
		id = "refresh",
		title = zeron.s("command.refresh"),
		run = function()
			table.clear(asked_at)
			resume_at = 0
			round()
		end,
	}
	-- A session arriving, or its branch or status moving, is asked soon.
	local shape: { [string]: string } = {}
	ui.effect(function()
		local moved = false
		for id in zeron.sessions() do
			local s = zeron.context_of("session", id) or {}
			local b = `{branch_of(s) or ""}|{s.status or ""}`
			if shape[id] ~= b then
				shape[id] = b
				asked_at[id] = nil
				moved = true
			end
		end
		if moved then
			soon()
		end
	end)

	function M.mr(session: string): () -> any
		shown[session] = (shown[session] or 0) + 1
		local first = shown[session] == 1
		pcall(ui.on_cleanup, function()
			local n = (shown[session] or 1) - 1
			shown[session] = if n > 0 then n else nil
		end)
		if first and beat - (asked_at[session] or -math.huge) >= HOT then
			soon()
		end
		local mine = cell(session)
		return function(): any
			local m = mine:get()
			return if m == false then nil else m
		end
	end

	-- Asked again now (after something was done to it).
	function M.poke(session: string?)
		if session then
			asked_at[session] = nil
		else
			table.clear(asked_at)
		end
		soon()
	end

	function M.on_change(listen: (id: string) -> ())
		table.insert(listeners, listen)
	end

	function M.current(id: string): any
		return if known[id] then known[id] else nil
	end

	return M
end
