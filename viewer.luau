-- A merge request in a chat's panel (the `gitlab-mr` tab), and beside the
-- board's list, drawn from Zeron's design system as it is lent to plugins
-- (`@ds/git` and friends), with what GitLab says of it through glab.
--
-- Its header: its state and number, its title, who opened it and when,
-- from which branch into which, how much it changes; then ask again, open
-- it on GitLab, copy its link, and a menu (draft or ready, close, reopen).
-- Then three tabs:
--   - Summary: its pipeline's jobs folded to a line (first, when one
--     failed), its description, its approvals (approve or revoke yours),
--     whether and how it can merge (and Merge), and a comment;
--   - Changes: each file's diff;
--   - Activity: what was said and approved, in order, and a comment.

local git = require("@ds/git")
local Badge = require("@ds/badge")
local Button = require("@ds/button")
local IconButton = require("@ds/icon_button").IconButton
local Markdown = require("@ds/markdown")
local Links = require("@ds/links")
local Settings = require("@ds/settings")
local banner = require("@ds/banner")
local TextArea = require("@ds/text_area")
local Switch = require("@ds/switch")
local Menu = require("@ds/menu")
local Glass = require("@ds/glass")
local progress = require("@ds/progress")
local EmptyState = require("@ds/empty_state")
local Icon = require("@ds/icon")
local MenuAt = require("@ds/menu_at")

-- Under this width (a side pane's), the header stacks.
local NARROW = 640
-- A diff longer than this many lines is cut, said so.
local MAX_LINES = 3000

local T: any = nil

local function reason(err: any): string
	return if type(err) == "table" and err.message then tostring(err.message) else tostring(err)
end

-- GitLab's time (`2026-11-24T10:16:13.339Z`) in seconds since the epoch.
local UTC_OFFSET = os.time() - os.time(os.date("!*t") :: any)
local function epoch(iso: string?): number?
	local y, mo, d, h, mi, se = string.match(iso or "", "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not y then
		return nil
	end
	local t = os.time({ year = tonumber(y) :: number, month = tonumber(mo) :: number, day = tonumber(d) :: number, hour = tonumber(h) :: number, min = tonumber(mi) :: number, sec = tonumber(se) :: number })
	return t + UTC_OFFSET
end

local function ago(at: number?): string
	if not at then
		return ""
	end
	local s = math.max(0, os.time() - at)
	if s < 60 then
		return T.s("time.just_now")
	elseif s < 3600 then
		return T.s("time.minutes", { n = s // 60 })
	elseif s < 86400 then
		return T.s("time.hours", { n = s // 3600 })
	end
	return T.s("time.days", { n = s // 86400 })
end

-- Someone on GitLab, as the design system's people are: their picture
-- (GitLab's, loaded with "network") over their gradient.
local function who(user: any): any
	local name = (type(user) == "table" and (user.username or user.name)) or T.s("people.someone")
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

local function prose(text: string, small: boolean?): Node
	return ui.column {
		w_full = true,
		min_w = 0,
		Markdown { text = text, small = small },
	}
end

-- A job's status, as the design system's checks say it.
local function job_state(status: string?): (string, string)
	local s = string.lower(status or "")
	local label = string.upper(string.sub(s, 1, 1)) .. string.gsub(string.sub(s, 2), "_", " ")
	if s == "success" then
		return label, "passing"
	elseif s == "failed" then
		return label, "failing"
	elseif s == "running" or s == "pending" or s == "created" or s == "preparing" or s == "waiting_for_resource" or s == "scheduled" then
		return label, "running"
	end
	return (if label == "" then "?" else label), "other"
end

return function(zeron: any, mrs: any, watch: any)
	T = zeron
	Links.opener = function(url: string): boolean
		zeron.open_url(url)
		return true
	end

	local function jobs_of(d: any): { any }
		local out: { any } = {}
		for _, j in d.jobs or {} do
			local label, kind = job_state(j.status)
			local name = if j.stage and j.stage ~= "" then `{j.stage} · {j.name or "?"}` else (j.name or T.s("viewer.pipeline.job"))
			local link = j.web_url
			table.insert(out, {
				name = name,
				state = kind,
				detail = label,
				link = if link then (if kind == "failing" then T.s("viewer.pipeline.see_failed") else T.s("viewer.pipeline.details")) else "",
				on_open = if link
					then function()
						zeron.open_url(link)
					end
					else nil,
			})
		end
		return out
	end

	-- The box to comment as you; sent, it empties at once; if GitLab says
	-- no, the words come back with why.
	local CommentBox = ui.component(function(props: { send: (body: string, failed: (why: string) -> ()) -> () }): Node
		local draft = ui.use_state("")
		local said = ui.use_state(nil :: string?)
		local function send()
			local body = draft:peek()
			if string.match(body, "%S") == nil then
				return
			end
			draft:set("")
			said:set(nil)
			props.send(body, function(why: string)
				draft:set(body)
				said:set(why)
			end)
		end
		return ui.column {
			class = "gitlab-comment-box",
			w_full = true,
			gap = "$space.3",
			TextArea { value = draft, placeholder = T.s("viewer.comment.placeholder"), name = T.s("viewer.comment.send"), rows = 3, max_rows = 8, w_full = true, on_submit = send },
			ui.row {
				w_full = true,
				gap = "$space.2",
				items = "center",
				ui.text {
					function(): string
						return said:get() or ""
					end,
					grow = 1,
					min_w = 0,
					wrap = true,
					text_size = "$font.size.sm",
					color = "$danger",
				},
				Button {
					T.t("viewer.comment.send"),
					disabled = function(): boolean
						return string.match(draft:get(), "%S") == nil
					end,
					on_click = send,
				},
			},
		}
	end)

	return ui.component(function(props: { tab: any }): Node
		local data = props.tab.data or {}
		local url = data.url
		local session = data.session
		local detail = ui.use_state(nil :: any)
		local failed = ui.use_state(nil :: string?)
		local version = ui.use_state(0)
		local tab = ui.use_state("summary")
		local width = ui.use_state(0)
		local checks_open = ui.use_state(false)
		local acting = ui.use_state(nil :: string?)
		local act_failed = ui.use_state(nil :: string?)
		local squash = ui.use_state(nil :: boolean?)
		local remove = ui.use_state(nil :: boolean?)
		local diffs = ui.use_state(nil :: { any }?)
		local diff_failed = ui.use_state(nil :: string?)
		local asked_diffs = false
		local locale = ui.shared("zeron.locale", "en")

		local function show(d: any)
			local before = detail:peek()
			if before and ui.json.encode(before) == ui.json.encode(d) then
				return
			end
			detail:set(d)
			version:set(version:peek() + 1)
		end

		local function load(refresh: boolean)
			if type(url) ~= "string" then
				failed:set(T.s("viewer.no_mr"))
				return
			end
			mrs.mr(url, refresh, function(kept: any)
				if not detail:peek() then
					show(kept)
				end
			end):after(function(d: any)
				failed:set(nil)
				show(d)
			end, function(err: any)
				if not detail:peek() then
					failed:set(reason(err))
				else
					zeron.toast(reason(err))
				end
			end)
		end
		load(false)

		local function refresh()
			asked_diffs = false
			diffs:set(nil)
			load(true)
			if session then
				watch.poke(session)
			end
		end

		-- Something done to it on GitLab (`what` names it while it's on its
		-- way); then it's read again. GitLab's no is said where it was asked.
		local function act(what: string, task: any, done: ((value: any) -> ())?)
			if acting:peek() then
				zeron.toast(T.s("viewer.busy"))
				return
			end
			acting:set(what)
			act_failed:set(nil)
			task:after(function(value: any)
				acting:set(nil)
				if done then
					done(value)
				end
				refresh()
			end, function(why: any)
				acting:set(nil)
				act_failed:set(reason(why))
			end)
		end

		local function comment(body: string, failed_with: (why: string) -> ())
			mrs.comment(url, body):after(function()
				load(true)
			end, function(why: any)
				failed_with(reason(why))
			end)
		end

		local function state_of(d: any): string
			return mrs.state_of(d.state, d.draft)
		end

		-- The header's end: ask again, GitLab, copy, and what else can be done.
		local function more_menu(d: any): Node?
			local s = state_of(d)
			if s == "merged" then
				return nil
			end
			local open = ui.use_state(false)
			local trigger = IconButton {
				icon = "more-horizontal",
				label = T.s("viewer.more"),
				size = "sm",
				tone = "quiet",
				lit = open,
				on_click = function()
					open:set(true)
				end,
			}
			local function item(icon: string, label: string, what: string, task: () -> any, danger: boolean?): Node
				return Menu.Row {
					icon = icon :: any,
					label = label,
					danger = danger,
					role = "menuitem",
					disabled = acting:peek() ~= nil,
					on_click = function()
						open:set(false)
						act(what, task())
					end,
				}
			end
			return ui.popover(Glass.style({
				open = open,
				anchor = trigger,
				label = T.s("viewer.more"),
				placement = { side = "bottom", align = "end", offset = 4 },
				w = ui.theme.get("zeron.menu.width") :: number?,
				p = 0,
				gap = 0,
				rounded = "$radius.lg",
				build = function(): Node
					local rows: { Node } = {}
					if s == "closed" then
						table.insert(rows, item("restart", T.s("viewer.menu.reopen"), "reopen", function(): any
							return mrs.reopen(url)
						end))
					else
						if d.draft then
							table.insert(rows, item("check-circle", T.s("viewer.menu.ready"), "ready", function(): any
								return mrs.set_draft(url, d.title, false)
							end))
						else
							table.insert(rows, item("pen", T.s("viewer.menu.draft"), "draft", function(): any
								return mrs.set_draft(url, d.title, true)
							end))
						end
						table.insert(rows, item("close-circle", T.s("viewer.menu.close"), "close", function(): any
							return mrs.close(url)
						end, true))
					end
					return Menu.Group(rows :: any)
				end,
			}, "menu"))
		end

		local function actions(d: any): Node
			return ui.row {
				gap = "$space.1",
				items = "center",
				shrink = 0,
				IconButton { icon = "refresh", label = T.s("viewer.refresh"), size = "sm", tone = "quiet", on_click = refresh },
				IconButton {
					icon = "copy",
					label = T.s("viewer.copy_link"),
					size = "sm",
					tone = "quiet",
					on_click = function()
						pcall(function()
							ui.clipboard.write(d.url or url)
						end)
						zeron.toast(T.s("viewer.copied"))
					end,
				},
				IconButton {
					icon = "arrow-up-right",
					label = T.s("viewer.open_gitlab"),
					role = "link",
					size = "sm",
					tone = "quiet",
					on_click = function()
						zeron.open_url(d.url or url)
					end,
				},
				more_menu(d),
			}
		end

		local function failure(): Node
			return ui.show(function(): boolean
				return act_failed:get() ~= nil
			end, banner.Callout {
				tone = "danger",
				title = T.s("glab.said_no"),
				body = function(): string
					return act_failed:get() or ""
				end,
			})
		end

		-- Approvals: who approved, how many are still needed, and yours.
		local function approvals(d: any): Node
			local a = d.approvals
			if not a then
				return ui.div {}
			end
			local names: { string } = {}
			for _, u in a.by or {} do
				table.insert(names, u.username or u.name or "?")
			end
			local line = if #names > 0 then T.s("viewer.approvals.approved_by", { names = table.concat(names, ", ") }) else T.s("viewer.approvals.none_yet")
			local sub = if (a.left or 0) > 0 then T.s("viewer.approvals.left", { n = a.left }) elseif (a.required or 0) == 0 then T.s("viewer.approvals.not_required") else nil
			local open = state_of(d) == "open" or state_of(d) == "draft"
			local control: Node? = nil
			if open and a.mine then
				control = Button {
					T.t("viewer.approvals.revoke"),
					tone = "secondary",
					size = "sm",
					disabled = function(): boolean
						return acting:get() ~= nil
					end,
					on_click = function()
						act("unapprove", mrs.unapprove(url))
					end,
				}
			elseif open and a.can then
				control = Button {
					T.t("viewer.approvals.approve"),
					size = "sm",
					disabled = function(): boolean
						return acting:get() ~= nil
					end,
					on_click = function()
						act("approve", mrs.approve(url, d.sha))
					end,
					Icon { name = "check", size = 16 },
				}
			end
			return Settings.Section {
				title = T.s("viewer.approvals.title"),
				Settings.Group {
					Settings.Row { label = line, description = sub, control = control },
				},
			}
		end

		-- Whether and how it can merge, and Merge.
		local function merge_section(d: any): Node
			local s = state_of(d)
			if s == "merged" then
				local by = d.mergedBy and (d.mergedBy.username or d.mergedBy.name)
				local when = ago(epoch(d.mergedAt))
				return banner.Callout {
					tone = "success",
					icon = "git-merge",
					title = T.s("state.merged"),
					body = if by then T.s("viewer.merge.merged_by", { who = by, when = when }) else T.s("viewer.merge.merged", { when = when }),
				}
			elseif s == "closed" then
				return ui.column {
					w_full = true,
					gap = "$space.3",
					banner.Callout {
						tone = "neutral",
						icon = "close-circle",
						title = T.s("state.closed"),
						body = T.s("viewer.merge.closed", { when = ago(epoch(d.closedAt)) }),
						action = {
							label = T.s("viewer.menu.reopen"),
							on_click = function()
								act("reopen", mrs.reopen(url))
							end,
						},
					},
					failure(),
				}
			end
			local status = d.mergeStatus or "unchecked"
			local key = `viewer.merge.status.{status}`
			local said = T.s(key)
			if said == key then
				said = T.s("viewer.merge.status.other", { status = status })
			end
			local ready = status == "mergeable"
			local pipeline_running = d.pipeline and mrs.ci_of(d.pipeline.status) == "pending"
			if squash:peek() == nil then
				squash:set(d.squash or d.squashOnMerge)
			end
			if remove:peek() == nil then
				remove:set(d.removeSource)
			end
			local rows: { Node } = {
				Settings.Row {
					label = said,
					description = if d.autoMerge then T.s("viewer.merge.auto_set") elseif not d.canMerge then T.s("viewer.merge.not_yours") else nil,
				},
			}
			if d.canMerge then
				table.insert(rows, Settings.Row {
					label = T.s("viewer.merge.squash"),
					control = Switch { value = squash, label = T.s("viewer.merge.squash") },
				})
				table.insert(rows, Settings.Row {
					label = T.s("viewer.merge.remove"),
					description = d.source,
					control = Switch { value = remove, label = T.s("viewer.merge.remove") },
				})
			end
			local parts: { Node } = { Settings.Group(rows :: any) }
			if d.canMerge and (ready or (pipeline_running and not d.autoMerge)) then
				local auto = not ready
				table.insert(parts, ui.row {
					w_full = true,
					justify = "end",
					Button {
						function(): string
							return if acting:get() == "merge" then "…" else T.s(if auto then "viewer.merge.auto" else "viewer.merge.merge")
						end,
						disabled = function(): boolean
							return acting:get() ~= nil
						end,
						on_click = function()
							act("merge", mrs.merge(url, { squash = squash:peek() == true, remove = remove:peek() == true, sha = d.sha, auto = auto }), function()
								zeron.toast(T.s(if auto then "viewer.merge.auto_set" else "viewer.merge.done"))
							end)
						end,
						Icon { name = "git-merge", size = 16 },
					},
				})
			end
			table.insert(parts, failure())
			parts.title = T.s("viewer.merge.title")
			return Settings.Section(parts :: any)
		end

		local function summary(d: any): Node
			local list = jobs_of(d)
			local any_failed = false
			for _, c in list do
				any_failed = any_failed or c.state == "failing"
			end
			local block = ui.column {
				id = "gitlab-mr-pipeline",
				w_full = true,
				git.checks_block {
					list = list,
					open = checks_open,
					summary = if #list == 0 then T.s("viewer.pipeline.none") else nil,
					empty = T.s("viewer.pipeline.none_body"),
				},
			}
			local body = d.description or ""
			local description = Settings.Section {
				title = T.s("viewer.description"),
				git.frame {
					id = "gitlab-mr-description",
					padded = true,
					if string.match(body, "%S") then prose(body) else ui.text { T.t("viewer.no_description"), text_size = "$font.size.md", color = "$text.tertiary" },
				},
			}
			return ui.column {
				w_full = true,
				gap = "$space.5",
				if any_failed then block else description,
				if any_failed then description else block,
				approvals(d),
				merge_section(d),
				CommentBox { send = comment },
			}
		end

		-- Changes: each file's diff, asked the first time the tab shows.
		local function changes(d: any, narrow: boolean): Node
			if not asked_diffs then
				asked_diffs = true
				diff_failed:set(nil)
				mrs.diffs(url, d.sha):after(function(files: any)
					diffs:set(files)
				end, function(why: any)
					diff_failed:set(reason(why))
				end)
			end
			return ui.presence(function(): string
				return if diffs:get() then "ready" elseif diff_failed:get() then "failed" else "loading"
			end, function(key: string): Node
				if key == "loading" then
					return ui.column {
						w_full = true,
						py = "$space.6",
						items = "center",
						gap = "$space.3",
						progress.ProgressRing { size = 20, tone = "neutral", label = T.s("viewer.loading") },
						ui.text { T.t("viewer.changes.loading"), text_size = "$font.size.sm", color = "$text.tertiary" },
					}
				elseif key == "failed" then
					return banner.Callout { tone = "danger", title = T.s("viewer.changes.failed"), body = diff_failed:peek() or "" }
				end
				local files = diffs:peek() or {}
				if #files == 0 then
					return EmptyState { icon = "document", title = T.s("viewer.changes.none_title"), body = T.s("viewer.changes.none_body"), size = "sm" }
				end
				local out: { Node } = {}
				for _, f in files do
					local file = { path = f.path, status = f.status, add = f.add, del = f.del }
					local link = `{d.url}/diffs`
					local open_link = IconButton {
						icon = "arrow-up-right",
						label = T.s("viewer.changes.open_file"),
						size = "sm",
						tone = "quiet",
						on_click = function()
							zeron.open_url(link)
						end,
					}
					if f.too_large or f.diff == "" then
						table.insert(out, git.frame {
							git.diff_head(file, open_link),
							ui.column {
								w_full = true,
								px = "$space.4",
								py = "$space.3",
								ui.text { T.t("viewer.changes.too_large"), text_size = "$font.size.sm", color = "$text.tertiary" },
							},
						})
					else
						table.insert(out, git.diff(file, git.parse(f.diff, MAX_LINES), { narrow = narrow, actions = open_link }))
					end
				end
				return ui.column { w_full = true, gap = "$space.4", table.unpack(out) }
			end, { w_full = true })
		end

		-- Activity: what people said, and approvals, in order.
		local function events_of(d: any): { any }
			local events: { any } = {}
			for _, n in d.notes or {} do
				local at = epoch(n.created_at) or os.time()
				local body = n.body or ""
				if n.system then
					local lower = string.lower(body)
					if lower == "approved this merge request" then
						table.insert(events, { kind = "review", at = at, who = who(n.author), verdict = "approved", verb = T.s("viewer.activity.approved") })
					elseif lower == "unapproved this merge request" then
						table.insert(events, { kind = "review", at = at, who = who(n.author), verdict = "commented", verb = T.s("viewer.activity.unapproved") })
					end
				else
					local e: any = { kind = "comment", at = at, who = who(n.author), body = body, content = prose(body, true) }
					local pos = n.position
					if type(pos) == "table" and (pos.new_path or pos.old_path) then
						local where = T.s("viewer.activity.on_line", { path = pos.new_path or pos.old_path, line = tostring(pos.new_line or pos.old_line or "?") })
						e.where = where
						e.where_label = T.s("viewer.activity.open_where", { at = where })
						local link = `{d.url}#note_{n.id}`
						e.on_where = function()
							zeron.open_url(link)
						end
					end
					table.insert(events, e)
				end
			end
			table.sort(events, function(a: any, b: any): boolean
				return a.at < b.at
			end)
			return events
		end

		local function activity(d: any): Node
			local events = events_of(d)
			return ui.column {
				id = "gitlab-mr-activity",
				w_full = true,
				gap = "$space.6",
				if #events == 0
					then EmptyState { icon = "chat-round-line", title = T.s("viewer.activity.empty_title"), body = T.s("viewer.activity.empty_body"), size = "sm" }
					else git.activity(events, { branch = d.source, base = d.target }),
				CommentBox { send = comment },
			}
		end

		local function page(d: any, narrow: boolean): Node
			local list = jobs_of(d)
			local passed, failing, running = 0, false, false
			for _, c in list do
				passed += if c.state == "passing" then 1 else 0
				failing = failing or c.state == "failing"
				running = running or c.state == "running"
			end
			local badges: { Node } = {}
			if #list > 0 then
				table.insert(badges, Badge.Checks { state = (if failing then "failing" elseif running then "running" else "passing") :: any, passed = passed, total = #list, size = "md" })
			end
			local s = state_of(d)
			if (s == "open" or s == "draft") and d.approvals then
				table.insert(badges, Badge.Review { state = (if d.approvals.approved and #(d.approvals.by or {}) > 0 then "approved" else "pending") :: any, size = "md" })
			end
			local add, del = 0, 0
			for _, f in diffs:peek() or {} do
				add += f.add or 0
				del += f.del or 0
			end
			local head = git.header({
				state = s,
				number = d.iid,
				title = d.title,
				author = who(d.author),
				opened = ago(epoch(d.createdAt)),
				branch = d.source,
				base = d.target,
				added = if diffs:peek() then add else nil,
				removed = if diffs:peek() then del else nil,
				actions = actions(d),
			}, narrow)
			local space1 = (ui.theme.get("space.1") :: number?) or 4
			local badge_pad = (ui.theme.get("zeron.space.tight") :: number?) or 6
			local tabs = ui.div {
				id = "gitlab-mr-tabs",
				w_full = true,
				git.tabs {
					value = tab,
					narrow = narrow,
					inset = Settings.inset(space1),
					trail_inset = Settings.inset(badge_pad),
					options = {
						{ value = "summary", label = T.s("viewer.tabs.summary") },
						{ value = "changes", label = T.s("viewer.tabs.changes"), count = d.changes },
						{ value = "activity", label = T.s("viewer.tabs.activity") },
					},
					badges = badges,
				},
			}
			local content = ui.presence(function(): string
				return tab:get()
			end, function(t: string): Node
				if t == "activity" then
					return activity(d)
				elseif t == "changes" then
					return changes(d, narrow)
				end
				return summary(d)
			end, { w_full = true, enter = { opacity = { 0, 1 }, duration = 120 }, exit = { opacity = 0, duration = 60 }, mode = "wait" })
			local px = if narrow then "$space.4" else "$space.6"
			return ui.scroll {
				w_full = true,
				h_full = true,
				fade = { 16, 16 },
				fade_overflow = true,
				ui.column {
					w_full = true,
					px = px,
					pt = "$space.4",
					pb = "$space.6",
					gap = "$space.5",
					ui.div { id = "gitlab-mr-head", w_full = true, px = Settings.inset(), head },
					tabs,
					content,
				},
			}
		end

		local PAGES: { [string]: () -> Node } = {
			loading = function(): Node
				return ui.column {
					w_full = true,
					h_full = true,
					items = "center",
					justify = "center",
					gap = "$space.3",
					progress.ProgressRing { size = 20, tone = "neutral", label = T.s("viewer.loading") },
					ui.text { T.t("viewer.loading_mr"), text_size = "$font.size.sm", color = "$text.tertiary" },
				}
			end,
			failed = function(): Node
				return ui.column {
					w_full = true,
					p = "$space.4",
					banner.Callout {
						tone = "danger",
						title = T.s("viewer.failed_title"),
						body = function(): string
							return failed:get() or ""
						end,
						action = {
							label = T.s("viewer.try_again"),
							on_click = function()
								failed:set(nil)
								load(true)
							end,
						},
					},
				}
			end,
			ready = function(): Node
				return ui.presence(function(): string
					local w = width:get()
					local l = locale:get()
					-- (The diffs arriving redraw the header's size; the
					-- Changes tab follows them itself.)
					return `{version:get()}|{w > 0 and w < NARROW}|{diffs:get() ~= nil}|{if type(l) == "string" then l else "en"}`
				end, function(): Node
					local d = detail:peek()
					if not d then
						return ui.div {}
					end
					local w = width:peek()
					return page(d, w > 0 and w < NARROW)
				end, { w_full = true, h_full = true })
			end,
		}

		return ui.column {
			class = "gitlab-mr",
			w_full = true,
			h_full = true,
			selectable = true,
			on_resize = function(size)
				local w = math.floor(size.w)
				if w > 0 and (width:peek() == 0 or (w < NARROW) ~= (width:peek() < NARROW)) then
					width:set(w)
				end
			end,
			ui.presence(function(): string
				if detail:get() then
					return "ready"
				end
				return if failed:get() then "failed" else "loading"
			end, function(key: string): Node
				return PAGES[key]()
			end, { w_full = true, h_full = true }),
			MenuAt.Host {},
		}
	end)
end
