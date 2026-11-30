--!strict
-- GitLab: your merge requests in Zeron, built only from what any plugin can
-- use. GitLab is asked through its CLI as you're signed in to it on this
-- Mac (`zeron.run`, "commands": ["glab"]), what it says kept in the
-- plugin's own database (`zeron.db`). Everything it draws is Zeron's design
-- system, lent to plugins (`@ds`), so it follows the template in use.
--
--   - each session's merge request beside its title in the sidebar
--     (badge.luau), in its hover card (card_row.luau) and in its panel
--     home's details (panel_row.luau); a click opens it in the chat's panel;
--   - the merge request itself in a chat's panel (`gitlab-mr` tabs,
--     viewer.luau): Summary, Changes, Activity;
--   - a board of a project's open merge requests, a page of its own
--     (board.luau).

local zeron = require("./zeron")("gitlab")
local Badge = require("./badge")
local CardRow = require("./card_row")
local mrs = require("./mrs")(zeron)
local watch = require("./watch")(zeron, mrs)

-- A merge request opened in `panel` as a tab (one already open comes
-- forward).
local function open_mr(panel: any, mr: any, session: string?)
	panel.open_tab {
		kind = "gitlab-mr",
		title = if mr.title and mr.title ~= "" then mr.title else `!{mr.number}`,
		icon = "pull-request",
		data = { url = mr.url, number = mr.number, session = session },
	}
end

zeron.place {
	at = ".session-title",
	after = function(): Node
		local id = zeron.need("session").id
		local mr = watch.mr(id)
		local panel = zeron.context("panel")
		return ui.show(function(): boolean
			return mr() ~= nil
		end, Badge {
			words = zeron,
			mr = mr,
			on_open = function()
				local now = mr()
				if now and panel then
					zeron.open({ session = id })
					open_mr(panel, now, id)
				end
			end,
		})
	end,
}

zeron.place {
	at = ".session-card-end",
	after = function(): Node
		local mr = watch.mr(zeron.need("session").id)
		return ui.show(function(): boolean
			return mr() ~= nil
		end, CardRow(mr))
	end,
}

zeron.place {
	at = "slot:zeron.panel.details",
	after = require("./panel_row")(zeron, watch, open_mr),
}

-- The merge request itself, in a chat's panel (or the board's).
local Viewer = require("./viewer")(zeron, mrs, watch)
zeron.tab("gitlab-mr", function(tab: any): Node
	return Viewer { tab = tab }
end)

-- A project's open merge requests, a page of its own in the sidebar.
local Board = require("./board")(zeron, mrs)
zeron.page {
	id = "mrs",
	title = zeron.t("page.mrs"),
	icon = "pull-request",
	build = function(page: any): Node
		return Board { page = page, panel = zeron.context("panel") }
	end,
}
