--!strict
-- A session's merge request beside its title in the sidebar: the design
-- system's change badge (ds/badge `PullRequest`: its state's glyph and its
-- number in its state's colour), lit under the pointer. A click opens its
-- session and the merge request in that chat's panel.
--
-- No tooltip, on purpose: the session's hover card says its state and title
-- (card_row.luau).

local Badge = require("@ds/badge")

local STATES: { [string]: boolean } = { open = true, merged = true, closed = true, draft = true }

return ui.component(function(props: { mr: () -> any, on_open: () -> (), words: any }): Node
	local hovered = ui.use_state(false)
	local function state(): string
		local now = props.mr()
		return if now and STATES[now.state or ""] then now.state :: string else "open"
	end
	return ui.row {
		class = "gitlab-mr-badge",
		shrink = 0,
		cursor = "pointer",
		role = "link",
		label = function(): string
			local now = props.mr()
			return if now then props.words.s("badge.open", { number = now.number, title = now.title or "" }) else props.words.s("badge.plain")
		end,
		on_hover = function(inside: boolean)
			hovered:set(inside)
		end,
		on_click = props.on_open,
		ui.presence(function(): string
			local now = props.mr()
			return `{state()}:{if now then now.number else ""}`
		end, function(): Node
			local now = props.mr()
			return Badge.PullRequest {
				state = state() :: any,
				number = if now then now.number else nil,
				size = "sm",
				lit = function(): boolean
					return hovered:get()
				end,
			}
		end),
	}
end)
