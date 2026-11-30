--!strict
-- A session's merge request as a row of its hover card, under its branch:
-- drawn as the card's own rows are (its words, quiet), then the merge
-- request's badge, the sidebar's.

local Badge = require("@ds/badge")

local STATES: { [string]: boolean } = { open = true, merged = true, closed = true, draft = true }
-- The card's own rows' glyph (ds/session_card).
local GLYPH_SIZE = 12

return function(mr: () -> any): Node
	local function state(): string
		local now = mr()
		local s = if now then now.state else nil
		return if s and STATES[s] then s else "open"
	end
	return ui.row {
		class = "gitlab-mr-card-row",
		w_full = true,
		gap = "$space.2",
		items = "center",
		-- (No glyph: the badge after the title carries it; its slot kept, so
		-- the title stands where the rows' words do.)
		ui.div { w = GLYPH_SIZE, h = GLYPH_SIZE, shrink = 0 },
		ui.text {
			function(): string
				local now = mr()
				return if now then now.title or "" else ""
			end,
			grow = 1,
			min_w = 0,
			truncate = true,
			text_size = "$font.size.xs",
			color = "$text.secondary",
		},
		ui.presence(function(): string
			local now = mr()
			return `{state()}:{if now then now.number else ""}`
		end, function(): Node
			local now = mr()
			return Badge.PullRequest { state = state() :: any, number = if now then now.number else nil, size = "sm" }
		end),
	}
end
