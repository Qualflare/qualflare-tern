--!strict
-- User-facing set-up text shared by the panes and the window, so every place
-- names the same coding agents that can run `/qf-init`.

local M = {}

-- The empty state of a pane with no project (it has a project menu above).
M.SET_UP_HINT = "Run /qf-init in your coding agent (Claude Code, Codex, OpenCode or omp), or pick a project above."

-- The toast a palette command raises when the focused pane has no project.
M.SET_UP_TOAST = "Run /qf-init in your coding agent (Claude Code, Codex, OpenCode or omp) to set one up."

return M
