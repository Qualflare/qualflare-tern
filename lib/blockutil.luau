--!strict
-- Helpers the Qualflare blocks and the upload offer share: the refresh
-- period, whether a pane is still there, and where its shell is.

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

-- The pane's working directory as the host last heard it; nil when unknown
-- or when the pane is gone.
function M.cwd(pane: number): string?
	for _, p in tern.pane.list() do
		if p.pane == pane then
			return if p.cwd ~= nil and p.cwd ~= "" then p.cwd else nil
		end
	end
	return nil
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
