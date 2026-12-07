--!strict
-- Helpers the Qualflare blocks and the upload offer share: the refresh
-- period and whether a pane is still there.

local M = {}

M.REFRESH_MS = 60000

-- Whether the pane still exists (blocks have no close handler).
function M.alive(pane: number): boolean
	for _, p in tern.pane.list() do
		if p.pane == pane then
			return true
		end
	end
	return false
end

-- Whether the pane is running a command; a pane that's gone counts as busy.
function M.busy(pane: number): boolean
	for _, p in tern.pane.list() do
		if p.pane == pane then
			return p.busy == true
		end
	end
	return true -- gone
end

return M
