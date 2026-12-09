PROJECT = "Air8607D"
VERSION = "001.999.003"

sys = require "sys"
is_pc = rtos.bsp() == "PC"

local config = require "air8607d_config"
_G.project_config = config

sys.taskInit(function()
    require("air8607d_board").init()
    require "user_main"
end)

sys.run()
