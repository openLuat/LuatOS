local t = {}

local SELECT_MF = "00A4000C023F00"
local DELAYED_APDU = "F0000000"
local AID = "A0000005591010FFFFFFFF8900000100"
local call_from_main = table.pack(pcall(function()
    return mobile.csim(0, SELECT_MF)
end))

local function assert_success(result, payload)
    assert(result.n == 2 and result[1] == true and result[2] == payload)
end

local function assert_failure(result)
    assert(result.n == 1 and result[1] == false)
end

local function assert_invalid(fn, ...)
    assert_failure(table.pack(fn(...)))
end

local function wait_for(predicate)
    for _ = 1, 200 do
        if predicate() then
            return true
        end
        sys.wait(10)
    end
    return false
end

function t.test_bindings()
    for _, name in ipairs({"csim", "ccho", "cgla", "cchc"}) do
        assert(type(mobile[name]) == "function", name)
    end
    for _, name in ipairs({
        "FAILED", "INVALID", "BUSY", "SIM_NOT_READY",
        "LUA_STATE", "WORKER", "RESPONSE", "NO_MEM", "SIM_CONFIG",
    }) do
        assert(mobile["APDU_ERR_" .. name] == nil, name)
    end
end

function t.test_invalid_arguments()
    for _, apdu in ipairs({"", "00", "00A", "00GG000C", "00\0A0000", string.rep("00", 261), 12345678, {}}) do
        assert_invalid(mobile.csim, 0, apdu)
        assert_invalid(mobile.cgla, 0, 1, apdu)
    end
    for _, aid in ipairs({"", "A", "ZZ", "\0A", string.rep("00", 17), 12, {}}) do
        assert_invalid(mobile.ccho, 0, aid)
    end
    for _, channel in ipairs({0, -1, 20, 1.5, "1", true}) do
        assert_invalid(mobile.cgla, 0, channel, SELECT_MF)
        assert_invalid(mobile.cchc, 0, channel)
    end
end

function t.test_requires_yieldable_context()
    assert(call_from_main[1], "main-thread call raised a Lua error")
    assert(call_from_main.n == 2 and call_from_main[2] == false)
end

function t.test_csim_success_and_status()
    assert_success(table.pack(mobile.csim(0, SELECT_MF:lower())), "019000")
    local max_apdu = "00DA0000FF" .. string.rep("aB", 255)
    assert_success(table.pack(mobile.csim(0, max_apdu)), "019000")
    assert_success(table.pack(mobile.csim(0, "F0010000")), "6C7F")
    assert_failure(table.pack(mobile.csim(0, "F0020000")))
    assert_failure(table.pack(mobile.csim(0, "F0030000")))
end

function t.test_logical_channel()
    local opened = table.pack(mobile.ccho(0, AID))
    local channel = opened[2]
    assert(channel == 1)
    local old_close = table.pack(mobile.cchc(channel))
    local response = table.pack(mobile.cgla(0, channel, SELECT_MF))
    local closed = table.pack(mobile.cchc(0, channel))

    assert_success(opened, 1)
    assert_failure(old_close)
    assert_success(response, "617D")
    assert(closed.n == 1 and closed[1] == true)
    assert_failure(table.pack(mobile.cchc(0, channel)))
    assert_failure(table.pack(mobile.cgla(0, channel, SELECT_MF)))
end

function t.test_requires_explicit_index()
    assert_invalid(mobile.csim)
    assert_invalid(mobile.ccho)
    assert_invalid(mobile.cgla)
    assert_invalid(mobile.cchc)

    assert_invalid(mobile.csim, SELECT_MF)
    assert_invalid(mobile.csim, SELECT_MF, #SELECT_MF)
    assert_invalid(mobile.ccho, AID)
    assert_invalid(mobile.ccho, AID, nil)
    assert_invalid(mobile.cgla, 1, SELECT_MF)
    assert_invalid(mobile.cgla, 1, SELECT_MF, nil)
    assert_invalid(mobile.cgla, 0, SELECT_MF)
    assert_invalid(mobile.cchc, 1)
    assert_invalid(mobile.cchc, 0)
end

function t.test_invalid_sim_index()
    for _, index in ipairs({-1, 1, 2, 1.5, 0.0, "0", true, {}}) do
        assert_invalid(mobile.csim, index, SELECT_MF)
        assert_invalid(mobile.ccho, index, AID)
        assert_invalid(mobile.cgla, index, 1, SELECT_MF)
        assert_invalid(mobile.cchc, index, 1)
    end

    assert_invalid(mobile.csim, nil, SELECT_MF)
    assert_invalid(mobile.ccho, nil, AID)
    assert_invalid(mobile.cgla, nil, 1, SELECT_MF)
    assert_invalid(mobile.cchc, nil, 1)
end

function t.test_async_and_busy()
    local ticks = 0
    local timer = sys.timerLoopStart(function()
        ticks = ticks + 1
    end, 10)
    local response, ticks_at_completion
    local co = sys.taskInit(function()
        response = table.pack(mobile.csim(0, DELAYED_APDU))
        ticks_at_completion = ticks
    end)

    local second = table.pack(mobile.csim(0, SELECT_MF))
    local opened = table.pack(mobile.ccho(0, AID))
    local completed = wait_for(function()
        return coroutine.status(co) == "dead"
    end)
    sys.timerStop(timer)

    assert_failure(second)
    assert_failure(opened)
    assert(completed)
    assert_success(response, "9000")
    assert(ticks_at_completion >= 2, "Lua timers did not run while the APDU request was pending")
    assert_success(table.pack(mobile.csim(0, SELECT_MF)), "019000")
end

function t.test_early_resume_leaves_later_wait_alone()
    local topic = "mobile_apdu_test_resume"
    local first, received, payload
    local co = sys.taskInit(function()
        first = table.pack(mobile.csim(0, DELAYED_APDU))
        received, payload = sys.waitUntil(topic, 4000)
    end)
    assert(coroutine.resume(co))

    local second
    local completed = wait_for(function()
        second = table.pack(mobile.csim(0, SELECT_MF))
        return second[1] ~= false
    end)
    local woke_before_publish = received ~= nil
    sys.publish(topic, "expected")
    local finished = wait_for(function()
        return coroutine.status(co) == "dead"
    end)

    assert_failure(first)
    assert(completed)
    assert_success(second, "019000")
    assert(not woke_before_publish and finished and received and payload == "expected")
end

return t
