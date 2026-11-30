-- Merge requests: a page of the GitLab plugin's own, in the sidebar
-- ("pages.add"): a project's GitLab project, its open merge requests under
-- three filters (yours, waiting for your review, all), searched as you
-- type, newest updates first, a page at a time; a row opens the merge
-- request in the page's own panel, the viewer drawing it (viewer.luau).
--
-- What it was looking at (the project, the filter) is kept between runs
-- (`zeron.store`).

local git = require("@ds/git")
local Badge = require("@ds/badge")
local ListRow = require("@ds/list_row").ListRow
local Button = require("@ds/button")
local IconButton = require("@ds/icon_button").IconButton
local Text = require("@ds/text")
local Tabs = require("@ds/tabs")
local Dropdown = require("@ds/dropdown")
local SearchField = require("@ds/search_field")
local FadeText = require("@ds/fade_text")
local EmptyState = require("@ds/empty_state")
local banner = require("@ds/banner")
local skeleton = require("@ds/skeleton")
local people = require("@ds/people")
local control = require("@ds/control")

local FILTER_KEYS = { "authored", "reviewing", "all" }
local FRESH_SECONDS = 2 * 60
local NARROW = 640

local T: any = nil

local function status(item: any): string
	local out = {}
	if item.draft then
		table.insert(out, T.s("board.status.draft"))
	end
	if item.conflicts then
		table.insert(out, T.s("board.status.conflicts"))
	elseif item.mergeStatus == "mergeable" then
		table.insert(out, T.s("board.status.mergeable"))
	end
	if (item.comments or 0) > 0 then
		table.insert(out, T.s("board.status.comments", { n = item.comments }))
	end
	return table.concat(out, " · ")
end

local function matches(item: any, query: string): boolean
	local text = string.lower(`{item.title} !{item.iid} {item.source or ""} {status(item)} {(item.author and item.author.username) or ""}`)
	for word in string.gmatch(string.lower(query), "%S+") do
		if not string.find(text, word, 1, true) then
			return false
		end
	end
	return true
end

local function who(user: any): any
	local name = (type(user) == "table" and user.username) or "someone"
	local src = type(user) == "table" and type(user.avatar_url) == "string" and string.match(user.avatar_url, "^https://") and user.avatar_url or nil
	return {
		id = name,
		name = name,
		src = if src
			then function(): string?
				return src
			end
			else nil,
	}
end

local function row_body(item: any): Node
	local login = item.author and item.author.username
	local s = status(item)
	return ui.column {
		w_full = true,
		px = "$space.4",
		py = "$space.3",
		gap = "$space.1",
		ui.row {
			w_full = true,
			gap = "$space.2",
			items = "center",
			FadeText { item.title, grow = 1, min_w = 0, text_size = "$font.size.md", weight = "$font.weight.medium", color = "$text.primary" },
			Badge.PullRequest { state = (if item.draft then "draft" else "open") :: any, number = item.iid },
		},
		ui.row {
			w_full = true,
			gap = "$space.1",
			items = "center",
			ui.show(login ~= nil, people.face(who(item.author), 16)),
			Text { if s ~= "" then `{login or ""} · {s}` else (login or ""), style = "caption", tone = "tertiary", truncate = true, grow = 1, min_w = 0 },
		},
	}
end

return function(zeron: any, mrs: any): (props: { page: any, panel: any? }) -> Node
	T = zeron
	return ui.component(function(props: { page: any, panel: any? }): Node
		local kept = zeron.store("board", { project = nil :: string?, filter = "authored" })
		local query = ui.use_state("")
		local project = ui.use_state(nil :: any)
		local items = ui.use_state({} :: { any })
		local next_page = ui.use_state(nil :: number?)
		local state = ui.use_state("idle")
		local failed = ui.use_state(nil :: string?)
		local open = ui.use_state(nil :: any)
		local width = ui.use_state(0)
		local asked = 0

		local chosen = { project = (kept:peek() or {}).project, filter = (kept:peek() or {}).filter or "authored" }
		local project_value = ui.use_state(chosen.project :: string?)
		local filter_value = ui.use_state(chosen.filter)

		local function load(how: { refresh: boolean?, more: boolean?, quiet: boolean? }?)
			local h = how or {}
			local p = project:peek()
			if not p then
				return
			end
			asked += 1
			local mine = asked
			if not h.more and not h.quiet then
				state:set("loading")
			end
			mrs.list(p, {
				filter = chosen.filter,
				page = if h.more then next_page:peek() else 1,
				refresh = h.refresh == true,
				cached = not h.more and not h.refresh,
			}):after(function(result: any)
				if mine ~= asked then
					return
				end
				local list = if h.more then table.clone(items:peek()) else {}
				for _, item in result.items or {} do
					table.insert(list, item)
				end
				items:set(list)
				next_page:set(result.nextPage)
				failed:set(nil)
				state:set("ready")
				if not h.more and not h.refresh and type(result.fetchedAt) == "number" and os.time() - result.fetchedAt > FRESH_SECONDS then
					load({ refresh = true, quiet = true })
				end
			end, function(err: any)
				if mine ~= asked then
					return
				end
				if h.quiet and state:peek() == "ready" then
					return
				end
				failed:set(if type(err) == "table" and err.message then tostring(err.message) else tostring(err))
				state:set("failed")
			end)
		end

		local function find_project()
			local p = chosen.project
			project:set(nil)
			items:set({})
			open:set(nil)
			if not p then
				state:set("idle")
				return
			end
			state:set("loading")
			local folder = (zeron.context_of("project", p) or {}).path
			mrs.project(folder):after(function(found: any)
				if chosen.project ~= p then
					return
				end
				project:set(found)
				load()
			end, function()
				if chosen.project == p then
					state:set("noproject")
				end
			end)
		end
		find_project()

		local function choose(p: string)
			if p == chosen.project then
				return
			end
			chosen.project = p
			kept:set({ project = p, filter = chosen.filter })
			find_project()
		end
		local function set_filter(f: string)
			if f == chosen.filter then
				return
			end
			chosen.filter = f
			kept:set({ project = chosen.project, filter = f })
			load()
		end

		local function project_options(): { any }
			local sorted: { { value: string, label: string } } = {}
			for id, p in zeron.projects() do
				table.insert(sorted, { value = id, label = p.name or id })
			end
			table.sort(sorted, function(a, b)
				return string.lower(a.label) < string.lower(b.label)
			end)
			return sorted
		end

		local function head(): Node
			return ui.column {
				w_full = true,
				gap = "$space.2",
				ui.row {
					w_full = true,
					gap = "$space.3",
					items = "center",
					Text { zeron.t("board.title"), style = "title", heading = 1, grow = 1, min_w = 0 },
					IconButton {
						icon = "refresh",
						label = zeron.s("board.refresh"),
						tone = "quiet",
						disabled = function(): boolean
							return project:get() == nil
						end,
						on_click = function()
							load({ refresh = true, quiet = state:peek() == "ready" })
						end,
					},
				},
				ui.row {
					w_full = true,
					gap = "$space.2",
					items = "center",
					Dropdown {
						value = project_value,
						items = project_options,
						label = zeron.s("board.project"),
						icon = "folder",
						tone = "ghost",
						placeholder = zeron.s("board.choose_project"),
						search = zeron.s("board.search_projects"),
						on_choose = function(id: string)
							choose(id)
						end,
					},
					Text {
						function(): string
							local p = project:get()
							return if p then `{p.host}/{p.path}` else zeron.s("board.hint")
						end,
						style = "caption",
						tone = "tertiary",
						truncate = true,
						grow = 1,
						min_w = 0,
					},
				},
			}
		end

		local function filters(): Node
			local options = {}
			for _, f in FILTER_KEYS do
				table.insert(options, { value = f, label = zeron.s(`board.filters.{f}`) })
			end
			return ui.div {
				id = "gitlab-board-filters",
				w_full = true,
				Tabs {
					value = filter_value,
					options = options,
					label = zeron.s("board.filter"),
					on_change = function(f: any)
						set_filter(f)
					end,
				},
			}
		end

		local function search(): Node
			return ui.div {
				w_full = true,
				shrink = 0,
				p = "$space.1",
				theme = { radius = { md = control.nest(git.RADIUS, git.EDGE, "$space.1") } },
				SearchField { value = query, placeholder = zeron.s("board.search"), name = zeron.s("board.search"), size = "sm", quiet = true, w_full = true },
			}
		end

		local function row(item: any): Node
			return ListRow {
				class = "gitlab-board-row",
				label = `!{item.iid} {item.title}`,
				selected = function(): boolean
					local now = open:get()
					return now ~= nil and now.url == item.url
				end,
				on_click = function()
					open:set(item)
					if props.panel then
						props.panel.open_tab {
							kind = "gitlab-mr",
							title = if item.title ~= "" then item.title else `!{item.iid}`,
							icon = "pull-request",
							data = { url = item.url, number = item.iid },
						}
					else
						zeron.open_url(item.url)
					end
				end,
				row_body(item),
			}
		end

		local function rows(): Node
			return ui.presence(function(): string
				local q = query:get()
				local shown = 0
				for _, item in items:get() do
					if matches(item, q) then
						shown += 1
					end
				end
				return `{chosen.filter}:{q}:{shown}:{#items:get()}`
			end, function(): Node
				local q = query:peek()
				local list: { Node } = {}
				for _, item in items:peek() do
					if matches(item, q) then
						if #list > 0 then
							table.insert(list, git.rule())
						end
						table.insert(list, row(item))
					end
				end
				if #list == 0 then
					local said = if q ~= ""
						then { zeron.s("board.empty.nomatch_title", { q = q }), zeron.s("board.empty.nomatch_body") }
						else { zeron.s(`board.empty.{chosen.filter}_title`), zeron.s(`board.empty.{chosen.filter}_body`) }
					return ui.column {
						w_full = true,
						py = "$space.6",
						px = "$space.4",
						EmptyState { icon = if q ~= "" then "search" else "pull-request", title = said[1], body = said[2] },
					}
				end
				return ui.column { w_full = true, table.unpack(list) }
			end, { w_full = true })
		end

		local function list(): Node
			return ui.presence(function(): string
				return state:get()
			end, function(key: string): Node
				if key == "idle" then
					return EmptyState { icon = "pull-request", title = zeron.s("board.empty.choose_title"), body = zeron.s("board.empty.choose_body"), fill = true }
				elseif key == "loading" then
					local skeletons: { Node } = {}
					for _ = 1, 4 do
						table.insert(skeletons, skeleton.Row { lead = 24, title = 220, line = 140, trail = 48 })
					end
					return git.card(nil, skeletons)
				elseif key == "noproject" then
					return EmptyState { icon = "git-branch", title = zeron.s("board.empty.noproject_title"), body = zeron.s("board.empty.noproject_body"), fill = true }
				elseif key == "failed" then
					return banner.Callout {
						tone = "danger",
						title = zeron.s("board.failed_title"),
						body = failed:peek() or "",
						action = {
							label = zeron.s("board.try_again"),
							on_click = function()
								load({ refresh = true })
							end,
						},
					}
				end
				return ui.column {
					id = "gitlab-board-list",
					w_full = true,
					gap = "$space.3",
					git.card(search(), { rows() }),
					ui.row {
						w_full = true,
						gap = "$space.3",
						items = "center",
						Text {
							function(): string
								return zeron.s("board.count", { shown = #items:get() })
							end,
							style = "caption",
							tone = "tertiary",
							grow = 1,
						},
						ui.show(
							function(): boolean
								return next_page:get() ~= nil
							end,
							Button {
								zeron.t("board.load_more"),
								tone = "ghost",
								size = "sm",
								on_click = function()
									load({ more = true })
								end,
							}
						),
					},
				}
			end, { w_full = true, grow = 1, enter = { opacity = { 0, 1 }, duration = 120 }, exit = { opacity = 0, duration = 60 }, mode = "wait" })
		end

		local function gutter(): string
			local w = width:get()
			return if w > 0 and w < NARROW then "$space.4" else "$space.6"
		end

		local locale = ui.shared("zeron.locale", "en")
		return ui.presence(function(): string
			local l = locale:get()
			return if type(l) == "string" then l else "en"
		end, function(): Node
			return ui.column {
				class = "gitlab-board",
				w_full = true,
				h_full = true,
				selectable = true,
				on_resize = function(size)
					local w = math.floor(size.w)
					if w > 0 and w ~= width:peek() then
						width:set(w)
					end
				end,
				ui.scroll {
					w_full = true,
					h_full = true,
					fade = { 16, 16 },
					fade_overflow = true,
					ui.column {
						w_full = true,
						min_h = "100%",
						items = "center",
						px = gutter,
						pt = gutter,
						pb = "$space.6",
						ui.column {
							w_full = true,
							max_w = ui.raw(960, "the gallery's git window"),
							gap = "$space.5",
							head(),
							filters(),
							list(),
						},
					},
				},
			}
		end, { w_full = true, h_full = true })
	end)
end
