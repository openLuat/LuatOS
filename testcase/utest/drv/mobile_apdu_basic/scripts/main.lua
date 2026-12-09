PROJECT = "mobile_apdu_basic"
VERSION = "1.0.0"

local testrunner = require("testrunner")
local tests = require("mobile_apdu_test")

sys.taskInit(function()
    testrunner.runBatch(PROJECT, {
        {testTable = tests, testcase = "mobile APDU"},
    })
end)

sys.run()
