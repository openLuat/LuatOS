local t = {}

local SELECT_MF = "00A4000C023F00"
local DELAYED_APDU = "F0000000"
local AID = "A0000005591010FFFFFFFF8900000100"
local call_from_main = table.pack(pcall(function()
    return mobile.csim(0, SELECT_MF)
end))

local function assert_invalid(fn, ...)
    local value, err = fn(...)
    assert(value == nil and err == mobile.APDU_ERR_INVALID)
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
    assert(mobile.APDU_ERR_INVALID == -2)
    assert(mobile.APDU_ERR_BUSY == -3)
    assert(mobile.APDU_ERR_LUA_STATE == -1000)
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
    assert(call_from_main.n == 3 and call_from_main[1], "main-thread call raised a Lua error")
    assert(call_from_main[2] == nil and call_from_main[3] == mobile.APDU_ERR_LUA_STATE)
end

function t.test_csim_success_and_status()
    local response, err = mobile.csim(0, SELECT_MF:lower())
    assert(response == "019000" and err == nil)
    local max_apdu = "00DA0000FF" .. string.rep("aB", 255)
    response, err = mobile.csim(0, max_apdu)
    assert(response == "019000" and err == nil)
    response, err = mobile.csim(0, "F0010000")
    assert(response == "6C7F" and err == nil)
    response, err = mobile.csim(0, "F0020000")
    assert(response == nil and err == mobile.APDU_ERR_RESPONSE)
end

function t.test_logical_channel()
    local channel, open_err = mobile.ccho(0, AID)
    assert(channel == 1 and open_err == nil)
    local old_close, old_err = mobile.cchc(channel)
    local response, read_err = mobile.cgla(0, channel, SELECT_MF)
    local closed, close_err = mobile.cchc(0, channel)
    assert(old_close == nil and old_err == mobile.APDU_ERR_INVALID)
    assert(response == "617D" and read_err == nil, "invalid CCHC must leave the channel open")
    assert(closed == true and close_err == nil)
    local missing_response, missing_err = mobile.cgla(0, channel, SELECT_MF)
    assert(missing_response == nil and missing_err == -5)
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
    local response, err, ticks_at_completion
    local co = sys.taskInit(function()
        response, err = mobile.csim(0, DELAYED_APDU)
        ticks_at_completion = ticks
    end)

    local second, second_err = mobile.csim(0, SELECT_MF)
    local channel, open_err = mobile.ccho(0, AID)
    local completed = wait_for(function()
        return coroutine.status(co) == "dead"
    end)
    sys.timerStop(timer)

    assert(second == nil and second_err == mobile.APDU_ERR_BUSY)
    assert(channel == nil and open_err == mobile.APDU_ERR_BUSY)
    assert(completed and response == "9000" and err == nil)
    assert(ticks_at_completion >= 2, "Lua timers did not run while the APDU request was pending")
    assert(mobile.csim(0, SELECT_MF) == "019000")
end

function t.test_early_resume_leaves_later_wait_alone()
    local topic = "mobile_apdu_test_resume"
    local first, first_err, received, payload
    local co = sys.taskInit(function()
        first, first_err = mobile.csim(0, DELAYED_APDU)
        received, payload = sys.waitUntil(topic, 4000)
    end)
    assert(coroutine.resume(co))

    local second, second_err
    local completed = wait_for(function()
        second, second_err = mobile.csim(0, SELECT_MF)
        return second_err ~= mobile.APDU_ERR_BUSY
    end)
    local woke_before_publish = received ~= nil
    sys.publish(topic, "expected")
    local finished = wait_for(function()
        return coroutine.status(co) == "dead"
    end)

    assert(first == nil and first_err == mobile.APDU_ERR_LUA_STATE)
    assert(completed and second == "019000" and second_err == nil)
    assert(not woke_before_publish and finished and received and payload == "expected")
end

return t
