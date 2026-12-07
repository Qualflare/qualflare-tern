--!strict
-- Host half: runs in the session daemon. Wires the upload offer, the `qf`
-- lenses and the Qualflare blocks; each lives in lib/.

local upload_offer = require("./lib/upload_offer")
local lenses = require("./lib/lenses")
local launches_block = require("./lib/launches_block")
local dashboard_block = require("./lib/dashboard_block")

upload_offer.install(launches_block.on_upload)
lenses.install()
launches_block.install()
dashboard_block.install()
