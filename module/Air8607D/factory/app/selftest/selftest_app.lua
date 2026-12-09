--[[
@module  selftest_app
@summary 本机硬件自检执行器：单任务串行排队跑 selftest_hw 的单项测试
@version 1.0
@date    2026.12.06

为什么要有这一层：uart.setup / fatfs.mount / exaudio.play_start / tp.calibration
都会 yield，界面回调不是协程，直接调用会报 "attempt to yield across C-call boundary"。
所以按钮只入队（submit），真正的硬件操作由本模块的常驻任务执行，
完成后把判定字符串发布回界面。

消息协议:
订阅: AIR8607D_SELFTEST_SUBMIT            → 内部唤醒信号（不要外部发布）
发布: AIR8607D_TEST_RESULT(id, reply)     → 单项结果，reply 形如 "SD=PASS,BYTES=8192"
]]

local hw = require "selftest_hw"
local M = {}
local SUBMIT = "AIR8607D_SELFTEST_SUBMIT"
local RESULT = "AIR8607D_TEST_RESULT"
local job, started

local tests = {
    RS485 = function(data) return hw.serial("RS485", data) end,
    RS232 = function(data) return hw.serial("RS232", data) end,
    ["DI?"] = hw.inputs,
    SERVO = hw.servo,
    BUZZER = hw.buzzer,
    SPEAKER = hw.speaker,
    SD = hw.sd,
    LCD = hw.lcd,
    TP = hw.touch,
    TP_CAL = hw.calibrate_touch,
}

--- 是否有测试正在执行
function M.busy()
    return job ~= nil
end

local function run()
    while true do
        if not job then sys.waitUntil(SUBMIT) end
        if job then
            local selected = job
            local ok, result = pcall(tests[selected.name], selected.arg)
            job = nil
            if not ok then log.error("selftest", selected.name, result) end
            sys.publish(RESULT, selected.name, ok and result or "ERROR,EXCEPTION")
        end
    end
end

--- 提交一项测试，排队执行；忙碌或指令不存在时返回 false
-- @string cmd 测试项 id，见 tests 表
-- @string|nil arg 可选参数（串口发送内容、伺服方向）
-- @return boolean true=已入队
function M.submit(cmd, arg)
    if not tests[cmd] or M.busy() then return false end
    if not started then
        -- sys.taskInit 会立即 resume 一次，run 随即阻塞在 waitUntil，不会提前取走 job
        sys.taskInit(run)
        started = true
    end
    job = {name = cmd, arg = arg or ""}
    sys.publish(SUBMIT)
    return true
end

return M
