--!strict
-- Merge requests, from GitLab's own API through glab (glab.luau): which
-- GitLab project a folder on this Mac is, one merge request whole (what the
-- viewer shows), its diffs, what you do to it (comment, approve, merge,
-- close, reopen, mark ready), and a project's open merge requests (the
-- board).
--
-- A project is `{ host, path }`: `gitlab.com` and `group/sub/repo`. GitLab's
-- REST API names it by its path, encoded (`group%2Fsub%2Frepo`).
--
-- What's read is kept (the plugin's database): a merge request shows at
-- once from what was kept, then as GitLab has it now.

local Glab = require("./glab")

export type Project = { host: string, path: string }

-- A path's parts as an address keeps them, `/` too (a project's id).
local function encoded(path: string): string
	return (string.gsub(path, "[^%w%-%._~]", function(c: string): string
		return string.format("%%%02X", string.byte(c))
	end))
end

-- A query string's value.
local function q(value: string): string
	return encoded(value)
end

-- A merge request's host, project path and number, from its address:
-- `https://gitlab.com/group/repo/-/merge_requests/12`.
local function parse(url: string?): (string?, string?, number?)
	local host, path, iid = string.match(url or "", "^https?://([^/]+)/(.-)/%-/merge_requests/(%d+)")
	return host, path, tonumber(iid)
end

-- Whether `host` is a GitLab: gitlab.com, any host with "gitlab" in its
-- name, or one you named in the plugin's settings.
local function is_gitlab(host: string, extra: { [string]: boolean }): boolean
	local h = string.lower(host)
	return h == "gitlab.com" or string.find(h, "gitlab", 1, true) ~= nil or extra[h] == true
end

-- The GitLab project a remote's address names, or nil:
-- `https://gitlab.com/g/s/r.git`, `git@gitlab.com:g/r.git`,
-- `ssh://git@gitlab.example.com:2222/g/r.git`.
local function gitlab_remote(url: string?, extra: { [string]: boolean }): Project?
	if type(url) ~= "string" then
		return nil
	end
	local host, path = string.match(url, "^%a[%w+.-]*://[^@/]*@?([^/:]+):?%d*/(.+)$")
	if not host then
		-- scp-like: user@host:path
		host, path = string.match(url, "^[^@/]+@([^:/]+):(.+)$")
	end
	if not host or not path then
		return nil
	end
	path = string.gsub(path :: string, "%.git/?$", "")
	path = string.gsub(path :: string, "/+$", "")
	if path == "" or not string.find(path :: string, "/", 1, true) or not is_gitlab(host :: string, extra) then
		return nil
	end
	return { host = string.lower(host :: string), path = path :: string }
end

-- The project of a folder from `git remote -v`: origin, upstream or gitlab
-- first, else the only GitLab project its remotes name.
local function remote_project(listing: string?, extra: { [string]: boolean }): Project?
	local by_remote: { [string]: Project } = {}
	local distinct: { [string]: Project } = {}
	local count = 0
	for line in string.gmatch(listing or "", "[^\n]+") do
		local remote, url = string.match(line, "^(%S+)%s+(%S+)")
		local p = gitlab_remote(url, extra)
		if remote and p then
			by_remote[remote] = by_remote[remote] or p
			local k = `{p.host}/{p.path}`
			if not distinct[k] then
				distinct[k] = p
				count += 1
			end
		end
	end
	for _, remote in { "origin", "upstream", "gitlab" } do
		if by_remote[remote] then
			return by_remote[remote]
		end
	end
	if count == 1 then
		local _, only = next(distinct)
		return only
	end
	return nil
end

-- Where its pipeline stands, in one word (the badge's and the board's).
local function ci_of(status: string?): string?
	local s = string.lower(status or "")
	if s == "success" then
		return "passed"
	elseif s == "failed" then
		return "failed"
	elseif s == "running" or s == "pending" or s == "created" or s == "preparing" or s == "waiting_for_resource" or s == "scheduled" then
		return "pending"
	end
	return nil
end

-- Its state as the badge says it: open, merged, closed, draft.
local function state_of(state: string?, draft: boolean?): string
	local s = string.lower(state or "opened")
	if s == "merged" then
		return "merged"
	elseif s == "closed" or s == "locked" then
		return "closed"
	end
	return if draft then "draft" else "open"
end

-- What a file's diff adds and takes away, counted from its lines.
local function stat(diff: string?): (number, number)
	local add, del = 0, 0
	for line in string.gmatch(diff or "", "[^\n]*") do
		local c = string.sub(line, 1, 1)
		if c == "+" then
			add += 1
		elseif c == "-" then
			del += 1
		end
	end
	return add, del
end

return function(zeron: any)
	local glab = Glab(zeron)
	local M = {}
	M.task = glab.task
	M.parse = parse
	M.encoded = encoded
	M.ci_of = ci_of
	M.state_of = state_of
	M.stat = stat

	-- The hosts you named in the settings (self-managed GitLabs whose name
	-- doesn't say so), lower-case.
	local function extra_hosts(): { [string]: boolean }
		local out: { [string]: boolean } = {}
		local ok, value = pcall(function()
			return zeron.setting("hosts"):peek()
		end)
		for h in string.gmatch(if ok and type(value) == "string" then value else "", "[^%s,;]+") do
			h = string.gsub(h, "^https?://", "")
			h = string.gsub(h, "/.*$", "")
			out[string.lower(h)] = true
		end
		return out
	end
	M.gitlab_remote = function(url: string?): Project?
		return gitlab_remote(url, extra_hosts())
	end
	M.remote_project = function(listing: string?): Project?
		return remote_project(listing, extra_hosts())
	end

	-- Which GitLab project the folder at `path` (on this Mac) is, kept once
	-- known.
	function M.project(path: string?): Glab.Task
		if type(path) ~= "string" or path == "" then
			return glab.failed(zeron.s("mrs.no_folder"))
		end
		local key = `project:{path}`
		return glab.task(function(resolve, reject)
			glab.cached(key, function(value: any?)
				if type(value) == "table" and value.host and value.path then
					resolve(value)
					return
				end
				zeron.run("git", { "remote", "-v" }, { cwd = path, timeout = 30 }):after(function(r: any)
					local p = if type(r) == "table" and r.status == 0 then M.remote_project(r.stdout) else nil
					if p then
						glab.keep(key, p)
						resolve(p)
					else
						reject(zeron.s("mrs.no_project"))
					end
				end, function(err: any)
					reject(tostring(if type(err) == "table" and err.message then err.message else err))
				end)
			end)
		end)
	end

	-- Who you are on `host` (your username), asked once a run.
	local me: { [string]: Glab.Task } = {}
	function M.me(host: string): Glab.Task
		if not me[host] then
			me[host] = glab.task(function(resolve, reject)
				glab.rest(host, "GET", "user"):after(function(u: any)
					resolve(type(u) == "table" and u.username or nil)
				end, function(why: string)
					me[host] = nil
					reject(why)
				end)
			end)
		end
		return me[host]
	end

	-- Many projects' branches in one GraphQL ask, on one host: each
	-- branch's merge requests, newest first. `asks` is { { path, branches } };
	-- the answer `{ [path]: { [branch]: { node } } }` and your username.
	local FIELDS = "iid title webUrl state draft sourceBranch targetBranch sourceProjectId projectId approved headPipeline { status }"
	function M.by_branches(host: string, asks: { { path: string, branches: { string } } }): Glab.Task
		local vars: { [string]: any } = {}
		local defs: { string } = {}
		local parts: { string } = {}
		for i, a in asks do
			vars[`p{i}`] = a.path
			table.insert(defs, `$p{i}: ID!`)
			local inner: { string } = {}
			for k, b in a.branches do
				vars[`b{i}_{k}`] = { b }
				table.insert(defs, `$b{i}_{k}: [String!]`)
				table.insert(inner, `b{i}_{k}: mergeRequests(sourceBranches: $b{i}_{k}, sort: UPDATED_DESC, first: 5) \{ nodes \{ {FIELDS} \} \}`)
			end
			table.insert(parts, `p{i}: project(fullPath: $p{i}) \{ id {table.concat(inner, " ")} \}`)
		end
		local query = `query({table.concat(defs, ", ")}) \{ currentUser \{ username \} {table.concat(parts, " ")} \}`
		return glab.task(function(resolve, reject)
			glab.graphql(host, query, vars, { background = true }):after(function(data: any)
				local out: { [string]: { [string]: { any } } } = {}
				for i, a in asks do
					local project = data[`p{i}`]
					local per: { [string]: { any } } = {}
					local pid = if type(project) == "table" then tonumber(string.match(tostring(project.id or ""), "(%d+)$")) else nil
					for k, b in a.branches do
						local list: { any } = {}
						local conn = if type(project) == "table" then project[`b{i}_{k}`] else nil
						for _, n in (if type(conn) == "table" and type(conn.nodes) == "table" then conn.nodes else {}) do
							-- (Its own branch's: one from a fork's branch of the
							-- same name is someone else's.)
							if n.sourceBranch == b and (pid == nil or n.sourceProjectId == nil or n.sourceProjectId == pid) then
								table.insert(list, n)
							end
						end
						per[b] = list
					end
					out[a.path] = per
				end
				resolve({ projects = out, me = data.currentUser and data.currentUser.username })
			end, reject)
		end)
	end

	-- How long what was kept stands as GitLab's word without asking again.
	local FRESH_SECONDS = 2 * 60

	-- The merge request at `url`, whole: itself, its approvals, what was
	-- said on it (its notes) and its pipeline's jobs. Unless `refresh`, what
	-- was kept is told first (`kept`), so it shows at once.
	function M.mr(url: string, refresh: boolean?, kept: ((d: any) -> ())?): Glab.Task
		local host, path, iid = parse(url)
		if not host then
			return glab.failed(zeron.s("mrs.not_mr"))
		end
		local id = encoded(path :: string)
		local base = `projects/{id}/merge_requests/{iid}`
		local key = `mr:{host}/{path}!{iid}`
		return glab.task(function(resolve, reject)
			local function ask()
				glab.rest(host :: string, "GET", base):after(function(mr: any)
					if type(mr) ~= "table" or not mr.iid then
						reject(zeron.s("mrs.not_found"))
						return
					end
					local d: any = {
						host = host,
						project = path,
						url = mr.web_url or url,
						iid = mr.iid,
						title = mr.title or "",
						description = mr.description or "",
						state = mr.state,
						draft = mr.draft == true or mr.work_in_progress == true,
						author = mr.author,
						source = mr.source_branch,
						target = mr.target_branch,
						createdAt = mr.created_at,
						mergedAt = mr.merged_at,
						mergedBy = mr.merged_by or mr.merge_user,
						closedAt = mr.closed_at,
						sha = mr.sha,
						mergeStatus = mr.detailed_merge_status,
						conflicts = mr.has_conflicts == true,
						canMerge = type(mr.user) == "table" and mr.user.can_merge == true,
						squash = mr.squash == true,
						squashOnMerge = mr.squash_on_merge == true,
						removeSource = mr.force_remove_source_branch == true or mr.should_remove_source_branch == true,
						autoMerge = mr.merge_when_pipeline_succeeds == true,
						pipeline = if type(mr.head_pipeline) == "table" then { id = mr.head_pipeline.id, status = mr.head_pipeline.status, url = mr.head_pipeline.web_url } else nil,
						changes = tonumber(string.match(tostring(mr.changes_count or ""), "%d+")),
						jobs = {},
						notes = {},
						approvals = nil,
					}
					local left = 3
					local function one_done()
						left -= 1
						if left == 0 then
							glab.keep(key, d)
							resolve(d)
						end
					end
					glab.rest(host :: string, "GET", `{base}/approvals`):after(function(a: any)
						if type(a) == "table" then
							local by: { any } = {}
							for _, x in (if type(a.approved_by) == "table" then a.approved_by else {}) do
								if type(x) == "table" and x.user then
									table.insert(by, x.user)
								end
							end
							d.approvals = {
								approved = a.approved == true,
								required = a.approvals_required,
								left = a.approvals_left,
								by = by,
								mine = a.user_has_approved == true,
								can = a.user_can_approve == true,
							}
						end
						one_done()
					end, one_done)
					glab.rest(host :: string, "GET", `{base}/notes?sort=asc&order_by=created_at&per_page=100`):after(function(list: any)
						d.notes = if type(list) == "table" then list else {}
						one_done()
					end, one_done)
					if d.pipeline and d.pipeline.id then
						glab.rest(host :: string, "GET", `projects/{id}/pipelines/{d.pipeline.id}/jobs?per_page=100&include_retried=false`):after(function(list: any)
							d.jobs = if type(list) == "table" then list else {}
							one_done()
						end, one_done)
					else
						one_done()
					end
				end, reject)
			end
			if refresh or not kept then
				ask()
				return
			end
			glab.cached(key, function(value: any?, at: number?)
				if value then
					(kept :: (d: any) -> ())(value)
					if at and os.time() - at < FRESH_SECONDS then
						resolve(value)
						return
					end
				end
				ask()
			end)
		end)
	end

	-- Its files and their diffs: { path, old, status, add, del, diff }.
	function M.diffs(url: string, sha: string?): Glab.Task
		local host, path, iid = parse(url)
		if not host then
			return glab.failed(zeron.s("mrs.not_mr"))
		end
		local key = `diffs:{host}/{path}!{iid}@{sha or ""}`
		return glab.task(function(resolve, reject)
			local function ask()
				glab.rest(host :: string, "GET", `projects/{encoded(path :: string)}/merge_requests/{iid}/diffs?per_page=100`):after(function(list: any)
					local files: { any } = {}
					for _, f in (if type(list) == "table" then list else {}) do
						local add, del = stat(f.diff)
						table.insert(files, {
							path = f.new_path or f.old_path,
							old = f.old_path,
							status = if f.new_file then "added" elseif f.deleted_file then "deleted" elseif f.renamed_file then "renamed" else "modified",
							add = add,
							del = del,
							diff = f.diff or "",
							too_large = f.too_large == true or f.collapsed == true,
						})
					end
					if sha then
						glab.keep(key, files)
					end
					resolve(files)
				end, reject)
			end
			if sha then
				glab.cached(key, function(value: any?)
					if type(value) == "table" then
						resolve(value)
					else
						ask()
					end
				end)
			else
				ask()
			end
		end)
	end

	local function act(url: string, method: string, suffix: string, body: { [string]: any }?): Glab.Task
		local host, path, iid = parse(url)
		if not host then
			return glab.failed(zeron.s("mrs.not_mr"))
		end
		return glab.rest(host :: string, method, `projects/{encoded(path :: string)}/merge_requests/{iid}{suffix}`, body)
	end

	-- A comment on the merge request, as you.
	function M.comment(url: string, body: string): Glab.Task
		return act(url, "POST", "/notes", { body = body })
	end

	function M.approve(url: string, sha: string?): Glab.Task
		return act(url, "POST", "/approve", if sha then { sha = sha } else {})
	end

	function M.unapprove(url: string): Glab.Task
		return act(url, "POST", "/unapprove", {})
	end

	-- Merged: squashed or not, its source branch removed after or not, now
	-- or (`auto`) once its pipeline passes.
	function M.merge(url: string, o: { squash: boolean, remove: boolean, sha: string?, auto: boolean? }): Glab.Task
		return act(url, "PUT", "/merge", {
			squash = o.squash,
			should_remove_source_branch = o.remove,
			sha = o.sha,
			merge_when_pipeline_succeeds = o.auto == true,
		})
	end

	function M.close(url: string): Glab.Task
		return act(url, "PUT", "", { state_event = "close" })
	end

	function M.reopen(url: string): Glab.Task
		return act(url, "PUT", "", { state_event = "reopen" })
	end

	-- A draft marked ready, or back to a draft: GitLab reads it from the
	-- title's "Draft:" prefix.
	function M.set_draft(url: string, title: string, draft: boolean): Glab.Task
		local bare = string.gsub(title, "^%s*%[?[Dd][Rr][Aa][Ff][Tt]%]?:?%s*", "")
		bare = string.gsub(bare, "^%s*%(?[Dd][Rr][Aa][Ff][Tt]%)%s*", "")
		return act(url, "PUT", "", { title = if draft then `Draft: {bare}` else bare })
	end

	-- A project's open merge requests, newest updates first, a page at a
	-- time: yours, waiting for your review, or all. `cached`: what was kept
	-- of the first page, if any, instead of asking.
	function M.list(p: Project, opts: { filter: string?, page: number?, refresh: boolean?, cached: boolean? }?): Glab.Task
		local o = opts or {}
		local filter = o.filter or "authored"
		local page = o.page or 1
		local per = 30
		local key = `list:{p.host}/{p.path}:{filter}`
		return glab.task(function(resolve, reject)
			local function ask(username: string?)
				local path = `projects/{encoded(p.path)}/merge_requests?state=opened&order_by=updated_at&sort=desc&per_page={per}&page={page}`
				if filter == "authored" and username then
					path ..= `&author_username={q(username)}`
				elseif filter == "reviewing" and username then
					path ..= `&reviewer_username={q(username)}`
				end
				glab.rest(p.host, "GET", path):after(function(list: any)
					local items: { any } = {}
					for _, mr in (if type(list) == "table" then list else {}) do
						if type(mr) == "table" and mr.iid then
							table.insert(items, {
								iid = mr.iid,
								title = mr.title or "",
								url = mr.web_url,
								author = mr.author,
								draft = mr.draft == true or mr.work_in_progress == true,
								conflicts = mr.has_conflicts == true,
								mergeStatus = mr.detailed_merge_status,
								source = mr.source_branch,
								target = mr.target_branch,
								updatedAt = mr.updated_at,
								comments = mr.user_notes_count,
							})
						end
					end
					local result = { items = items, nextPage = if #items >= per then page + 1 else nil, fetchedAt = os.time() }
					if page == 1 then
						glab.keep(key, result)
					end
					resolve(result)
				end, reject)
			end
			local function go()
				if filter == "all" then
					ask(nil)
				else
					M.me(p.host):after(ask, reject)
				end
			end
			if o.cached and page == 1 and not o.refresh then
				glab.cached(key, function(value: any?)
					if type(value) == "table" then
						resolve(value)
					else
						go()
					end
				end)
			else
				go()
			end
		end)
	end

	M.cached = glab.cached
	M.keep = glab.keep
	M.plain = glab.plain
	return M
end
