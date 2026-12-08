--!strict
-- User-facing set-up text shared by the panes and the window, so every place
-- names the same coding agents that can run `/qf-init`.

local M = {}

-- The empty state of a pane with no project (it has a project menu above).
M.SET_UP_HINT = "Run /qf-init in your coding agent (Claude Code, Codex, OpenCode or omp), or pick a project above."

-- The pane's empty-state line when `qf projects` answered with no project
-- and printed no line of its own that says so (likely signed out).
M.SIGNED_OUT = "No projects found. Run qf login <identifier> in a terminal, then press r to refresh."

-- The empty state's text: why the list is empty (`signed_out`, set by the
-- picker), if known, then the set-up hint.
function M.set_up_text(signed_out: string?): string
	return if signed_out then `{signed_out} {M.SET_UP_HINT}` else M.SET_UP_HINT
end

-- The toast a palette command raises when the focused pane has no project.
M.SET_UP_TOAST = "Run /qf-init in your coding agent (Claude Code, Codex, OpenCode or omp) to set one up."

return M
