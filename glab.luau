--!strict
-- GitLab, through its CLI (glab) as you're signed in to it on this Mac: the
-- plugin runs it (`zeron.run`, "commands": ["glab"]) and asks GitLab's own
-- API, REST and GraphQL, on whichever host a repository lives (gitlab.com
-- or your own, `--hostname`). What it reads is kept in the plugin's
-- database (`zeron.db`), so a merge request opens at once and is asked
-- again behind it.
--
--   glab.graphql(host, query, variables, { background })
--                                     a task of the answer's `data`
--   glab.rest(host, method, path, body?, { background })
--                                     a task of the answer, decoded
--   glab.cached(key, ok)              what's kept for `key` (nil, or the
--                                     value and when it was kept), then `ok`
--   glab.keep(key, value)             keeps it
--
-- A task is GitLab's answer to come: `task:after(ok, failed)`, `failed`
-- told what went wrong in words a person can act on.

export type Task = { after: (self: Task, ok: (value: any) -> (), failed: ((why: string) -> ())?) -> Task }

return function(zeron: any)
	local M = {}

	-- A value to come: `start(resolve, reject)` runs at once; whoever asks
	-- after it settles hears straight away.
	local function task(start: (resolve: (value: any) -> (), reject: (why: string) -> ()) -> ()): Task
		local settled, ok, value = false, false, nil :: any
		local waiting: { { ok: (value: any) -> (), failed: ((why: string) -> ())? } } = {}
		local function settle(good: boolean, v: any)
			if settled then
				return
			end
			settled, ok, value = true, good, v
			for _, w in waiting do
				if good then
					w.ok(v)
				elseif w.failed then
					(w.failed :: (why: string) -> ())(v)
				end
			end
			waiting = {}
		end
		local t = {} :: any
		function t.after(self: Task, on_ok: (value: any) -> (), on_failed: ((why: string) -> ())?): Task
			if not settled then
				table.insert(waiting, { ok = on_ok, failed = on_failed })
			elseif ok then
				on_ok(value)
			elseif on_failed then
				on_failed(value)
			end
			return self
		end
		start(function(v: any)
			settle(true, v)
		end, function(why: string)
			settle(false, why)
		end)
		return t :: Task
	end
	M.task = task

	function M.failed(why: string): Task
		return task(function(_, reject)
			reject(why)
		end)
	end

	local function decoded(text: string?): any
		if type(text) ~= "string" or string.match(text, "^%s*$") then
			return nil
		end
		local ok, value = pcall(ui.json.decode, text)
		return if ok then value else nil
	end

	-- GitLab's own message in an answer: `{"message": "..."}`, `{"error":
	-- "..."}`, or a message per field (`{"message": {"title": ["..."]}}`).
	local function message_of(answer: any): string?
		if type(answer) ~= "table" then
			return nil
		end
		local m = answer.message or answer.error
		if type(m) == "string" then
			return m
		elseif type(m) == "table" then
			local parts: { string } = {}
			for k, v in m do
				local said = if type(v) == "table" then table.concat(v :: any, ", ") else tostring(v)
				table.insert(parts, if type(k) == "string" then `{k} {said}` else said)
			end
			table.sort(parts)
			return table.concat(parts, "; ")
		end
		return nil
	end

	-- What went wrong, in words to act on: glab missing, not signed in, or
	-- GitLab's own message.
	local function plain(why: string): string
		local text = string.gsub(why, "^%s+", "")
		text = string.gsub(text, "%s+$", "")
		local lower = string.lower(text)
		if string.find(lower, "isn't installed", 1, true) or string.find(lower, "not found on", 1, true) then
			return zeron.s("glab.no_cli")
		elseif string.find(lower, "glab auth login", 1, true) or string.find(lower, "401", 1, true) or string.find(lower, "unauthorized", 1, true) or string.find(lower, "no token", 1, true) then
			return zeron.s("glab.sign_in")
		elseif string.find(lower, "404", 1, true) then
			return zeron.s("glab.not_found")
		elseif string.find(lower, "429", 1, true) or string.find(lower, "rate limit", 1, true) then
			return zeron.s("glab.rate_limit")
		end
		text = string.gsub(text, "^glab: ", "")
		return if text ~= "" then text else zeron.s("glab.no_answer")
	end
	M.plain = plain

	-- glab runs three at a time at most. What you asked for goes ahead of
	-- what the plugin asks on its own (`background`: the badges' watch).
	local MAX_RUNNING = 3
	local running = 0
	local waiting: { { start: () -> (), background: boolean } } = {}
	local function next_waiting()
		while running < MAX_RUNNING and #waiting > 0 do
			local w = table.remove(waiting, 1) :: any
			running += 1
			w.start()
		end
	end
	local function queued(start: (finished: () -> ()) -> (), background: boolean?)
		local function go()
			local done = false
			start(function()
				if not done then
					done = true
					running -= 1
					next_waiting()
				end
			end)
		end
		local entry = { start = go, background = background == true }
		if background then
			table.insert(waiting, entry)
		else
			local at = #waiting + 1
			for i, w in waiting do
				if w.background then
					at = i
					break
				end
			end
			table.insert(waiting, at, entry)
		end
		next_waiting()
	end

	-- The same read asked again while it's on its way is that one ask.
	local in_flight: { [string]: Task } = {}

	-- glab with `args` (and `stdin`): a task of what it printed. `share`: a
	-- read, joined by the same read asked meanwhile.
	local function run(args: { string }, stdin: string?, share: boolean?, background: boolean?): Task
		local key = if share then table.concat(args, "\0") .. "\0" .. (stdin or "") else nil
		if key and in_flight[key] then
			return in_flight[key]
		end
		local t = task(function(resolve, reject)
			queued(function(finished: () -> ())
				zeron.run("glab", args, { stdin = stdin, timeout = 60, env = { NO_COLOR = "1" } }):after(function(r: any)
					finished()
					if key then
						in_flight[key] = nil
					end
					if type(r) == "table" and r.status == 0 then
						resolve(r.stdout or "")
					else
						-- (GitLab's message comes as JSON on stdout, glab's
						-- summary of it on stderr.)
						local said = message_of(decoded(if type(r) == "table" then r.stdout else nil))
						if not said and type(r) == "table" then
							said = if r.stderr and r.stderr ~= "" then r.stderr else r.stdout
						end
						reject(plain(tostring(said or "glab didn't answer")))
					end
				end, function(err: any)
					finished()
					if key then
						in_flight[key] = nil
					end
					reject(plain(if type(err) == "table" and err.message then tostring(err.message) else tostring(err)))
				end)
			end, background)
		end)
		if key then
			in_flight[key] = t
		end
		return t
	end

	local JSON = { "-H", "Content-Type: application/json" }

	function M.graphql(host: string, query: string, variables: { [string]: any }?, opts: { background: boolean? }?): Task
		return task(function(resolve, reject)
			local body = ui.json.encode({ query = query, variables = variables or {} })
			local read = not string.match(query, "^%s*mutation")
			local args = { "api", "graphql", "--hostname", host, "--input", "-", JSON[1], JSON[2] }
			run(args, body, read, opts and opts.background):after(function(out: string)
				local answer = decoded(out)
				if type(answer) ~= "table" then
					reject(zeron.s("glab.unreadable"))
				elseif answer.errors and answer.errors[1] and answer.data == nil then
					reject(plain(tostring(answer.errors[1].message or zeron.s("glab.said_no"))))
				else
					resolve(answer.data or {})
				end
			end, reject)
		end)
	end

	function M.rest(host: string, method: string, path: string, body: { [string]: any }?, opts: { background: boolean? }?): Task
		return task(function(resolve, reject)
			local args = { "api", "--hostname", host, "--method", method, path }
			local stdin: string? = nil
			if body then
				table.insert(args, "--input")
				table.insert(args, "-")
				table.insert(args, JSON[1])
				table.insert(args, JSON[2])
				stdin = ui.json.encode(body)
			end
			run(args, stdin, method == "GET", opts and opts.background):after(function(out: string)
				local answer = decoded(out)
				resolve(if answer == nil then {} else answer)
			end, reject)
		end)
	end

	-- The cache: one table, made once; every read and write waits for it.
	local ready = task(function(resolve, reject)
		zeron.db.exec("CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, value TEXT NOT NULL, at INTEGER NOT NULL)"):after(function()
			resolve(true)
		end, function(err: any)
			reject(tostring(if type(err) == "table" and err.message then err.message else err))
		end)
	end)

	-- What's been read or kept this run, by key: told at once.
	local memory: { [string]: { value: any, at: number } } = {}

	function M.cached(key: string, ok: (value: any?, at: number?) -> ())
		local known = memory[key]
		if known then
			ok(known.value, known.at)
			return
		end
		ready:after(function()
			zeron.db.query("SELECT value, at FROM cache WHERE key = ?", { key }):after(function(rows: any)
				local row = type(rows) == "table" and rows[1] or nil
				if row then
					local ok_decode, value = pcall(ui.json.decode, row.value)
					if ok_decode and value ~= nil and not memory[key] then
						memory[key] = { value = value, at = row.at }
					end
					ok(if ok_decode then value else nil, row.at)
				else
					ok(nil, nil)
				end
			end, function()
				ok(nil, nil)
			end)
		end, function()
			ok(nil, nil)
		end)
	end

	function M.keep(key: string, value: any)
		memory[key] = { value = value, at = os.time() }
		ready:after(function()
			zeron.db.exec("INSERT OR REPLACE INTO cache (key, value, at) VALUES (?, ?, ?)", { key, ui.json.encode(value), os.time() })
		end)
	end

	return M
end
