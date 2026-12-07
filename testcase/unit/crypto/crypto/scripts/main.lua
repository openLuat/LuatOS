PROJECT = "cryptotest"
VERSION = "1.0.0"

-- 修改者的名称, 方便日后维护
AUTHOR = {"xu"}

-- 引入测试套件和测试运行器模块
testrunner = require("testrunner")

-- 载入需要测试的模块
crypto_tests = require("crypto_test")


sys.taskInit(function()
    -- 第一个参数, 是整个测试的名称
    -- 第二个参数, 是一个表数组, 每个表包含 testTable 和 testcase 字段
    --   testTable - 包含测试函数的表, 也就是模块, 其中的所有 test_ 开头的函数都会被执行
    --   testcase - 测试用例的名称, 用于上报
    local suites = {
        {testTable = crypto_tests, testcase = "CRYPTO测试"}
    }
    if crypto.modexp or crypto.pbkdf2_hmac_sha512 then
        local async_suite = require("crypto_async_test")
        if rtos.bsp() ~= "PC" then async_suite.start_watchdog() end
        suites[#suites + 1] = {testTable = async_suite, testcase = "原生异步密码运算"}
    else
        log.info("crypto_async", "当前配置关闭原生异步密码运算，跳过对应测试")
    end
    testrunner.runBatch("crypto_demo", suites)
end)
sys.run()
