--!strict
-- A session's merge request in its panel home's details, under its branch
-- (core's `slot:zeron.panel.details`, which gives `panel_details`: {
-- session, device, cwd, branch }): the panel home's own row, its title,
-- then how its pipeline stands and the merge request's badge. A click opens
-- it in the chat's panel. No merge request: nothing, and no room taken.

local PanelHome = require("@ds/panel_home")
local Badge = require("@ds/badge")
local control = require("@ds/control")

local STATES: { [string]: boolean } = { open = true, merged = true, closed = true, draft = true }
local CHECKS: { [string]: string } = { passed = "passing", failed = "failing", pending = "running" }
local CHECK_ICON: { [string]: string } = { passing = "check-circle", failing = "close-circle", running = "clock-circle" }
local BADGE_H = 20
local NESTED = control.nest(PanelHome.ROW_RADIUS, (PanelHome.ROW_H - BADGE_H) / 2)

return function(zeron: any, watch: any, open_mr: (panel: any, mr: any, session: string) -> ())
	return function(): Node
		local details = zeron.context("panel_details")
		local session = details and details.session
		if type(session) ~= "string" then
			return ui.div {}
		end
		local panel = zeron.context("panel")
		local mr = watch.mr(session)
		local function state(): string
			local now = mr()
			local s = if now then now.state else nil
			return if s and STATES[s] then s else "open"
		end
		return ui.show(function(): boolean
			return mr() ~= nil
		end, ui.column {
			w_full = true,
			pt = "$zeron.list.gap",
			PanelHome.Row {
				id = "gitlab-panel-mr",
				icon = "pull-request",
				label = function(): string
					local now = mr()
					return if now then now.title or "" else ""
				end,
				name = function(): string
					local now = mr()
					return if now then zeron.s("panel_row.label", { number = now.number, title = now.title or "", state = zeron.s(`state.{state()}`) }) else ""
				end,
				on_click = function()
					local now = mr()
					if now and panel then
						open_mr(panel, now, session)
					end
				end,
				trail = ui.row {
					class = "gitlab-panel-mr-badges",
					shrink = 0,
					gap = "$space.1",
					items = "center",
					theme = { radius = { md = NESTED } },
					ui.presence(function(): string
						local now = mr()
						return if now and now.ci and CHECKS[now.ci] then CHECKS[now.ci] else ""
					end, function(ci: string): Node
						if ci == "" then
							return ui.div {}
						end
						return Badge.Badge {
							zeron.t(`panel_row.checks.{ci}`),
							icon = CHECK_ICON[ci] :: any,
							color = `$zeron.checks.{ci}`,
							size = "md",
							label = zeron.t(`panel_row.checks_said.{ci}`),
						}
					end),
					ui.presence(function(): string
						local now = mr()
						return `{state()}:{if now then now.number else ""}`
					end, function(): Node
						local now = mr()
						return Badge.PullRequest { state = state() :: any, number = if now then now.number else nil, size = "md" }
					end),
				},
			},
		})
	end
end
