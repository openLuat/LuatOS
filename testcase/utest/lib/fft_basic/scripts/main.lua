PROJECT = "fft_basic"
VERSION = "1.0.0"

local testrunner = require("testrunner")
local fft_test = require("fft_test")

sys.taskInit(function()
    testrunner.runBatch("fft_basic", {
        { testTable = fft_test.fft_suite, testcase = "C层utest-FFT核心回归" },
    })
end)

sys.run()
