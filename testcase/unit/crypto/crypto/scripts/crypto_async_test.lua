-- Public fixtures generated with Python pow(base, exponent, modulus) and
-- hashlib.pbkdf2_hmac("sha512", password, salt, iterations, dklen).
local suite = {}
-- EC7xx luat_wdt_init accepts 20 to 60 seconds.
local watchdog_ms, feed_ms = 20000, 1000
local feed_timer
function suite.start_watchdog()
    if wdt and wdt.init and wdt.init(watchdog_ms) then
        feed_timer = sys.timerLoopStart(wdt.feed, feed_ms)
    end
    log.info("crypto_async", "board", rtos.bsp(), "MHz", mcu.getClk(),
        "WDT active", feed_timer ~= nil, "WDT ms", watchdog_ms, "feed ms", feed_ms)
    if pm and pm.lastReson then log.info("crypto_async", "boot reason", pm.lastReson()) end
end

local modulus = string.rep("\xff", 255) .. "\x61" -- 2^2048 - 159
local bases = {string.rep("\xff", 255) .. "\x5f", string.rep("\xff", 255) .. "\x5d"}
local low = string.rep("\x5a", 256)
local exponent = "\x01" .. low
local mod_results = {
    string.fromHex(
    "832abf26f65e4e35f56f17c366e29d0c0a71a5096f8dd102d60aba59521a4abd" ..
    "6205648a3fe38e1b8dc8521b6922d2c89753891b1d1be82465e08fe91663150c" ..
    "512cce275f652b9d1d9efb8b37d4b829b60ada60e0d88f07f8d5d2a6686d720d" ..
    "44357a4ad478796beea72aaa5218ef0a1e58fb5f21b059a905162a4ea9b2bb20" ..
    "8c59d543ce9d2ab77ed69ed765c8849a961e87080d3e85eb37589f0d488b7dfc" ..
    "f39e171454dbfd90ef949e4239d9670758c297ec536439878834db33ab7d084b" ..
    "7cff7aafa14c536a3b66564b0cb74af8bca745b20b4d7183037db5a34ff51923" ..
    "cef86e73934fded49e6c492cc13903f04390c6f78f05ccbc873362b1657f2e65"),
    string.fromHex(
    "548f0278c82a23cc6da00532ca3b95195351aad316c176920067f386a7c15a29" ..
    "3afca23f0b5554c3601393675e72f44efdb27723e5edf06c371e6150c605964e" ..
    "e4a655a82b1992c9c2f8b1e5122992f3fe02ae7e1b04294a0a82f6a86133bd87" ..
    "9d12acf6c6f6d19466560f3bbd066ddc2d7fc98b29ca5797a66d7a5a222d9632" ..
    "84fa6f3d09c23de2549aa713ec045fad381f50bb2e03d19fa2887f0642078d42" ..
    "4e38ffae962e0561a49698988d56f847a8c0822e075253c54ed217dff18cb158" ..
    "599cfd975284045cae2d2fbc0cb32a6295d52c0daf26c627dbb7eb2bd173ddfe" ..
    "b06265aea02c9617ede492cedd97a84e2df1b430f83bd10bc7489492e21d9218")
}
local low_result = string.fromHex(
    "b1e25873869c968b8525a6e1f7fc0035b649ec1282071d10109d44b936806318" ..
    "5fcdd162cffa5e8f19702837ebfb8257ef4a1030c9edaf800654c2d50b770de0" ..
    "8acea5c95e42814a6f9fdea86bcaf506d191a0470110ebfe745d8fc9bba9ebf2" ..
    "c8b29186462351b47fcf4eb9fc6123870a7d7909f359d1cbe6334248f3e507b6" ..
    "0ef840427d082a4388ee6580df01768341e16ca54719b034e4362b1dbd3584d7" ..
    "47f3fa5f4cc4a69dd01d3d518b2123f67b342927cc3647eb84b2176e9c63bc0d" ..
    "7c48d321818921dc3e1ca583bea78ecf816c5f5660430be0c903f34dc59fdfed" ..
    "a8c04f5a9b9c971059c2704007f9eb90bac0928610db2818974e039143df78bd")
local kdf_result = string.fromHex(
    "4098172d716937d2f856089e3af9728b8ce0f8892c0711dcf507088d2e1d9b5e" ..
    "47981740ff9ff89fa295f2d665e6ba1484404b6f7cb8e2bbd72aa7c3c44b5cf2")
local two_blocks = string.fromHex(
    "2b438481e00081b50f4fee4c3f6a09c44a339e02554c509d5e721b4017d8f85c" ..
    "1973ae4ac1d1ac592de3656902c9a96b18ace287e9b86bf6ad224ea872b6a1ae" ..
    "ed")

local function millis()
    local high, low_ms = mcu.ticks2(1)
    return high * 1000000.0 + low_ms
end

-- The runner must still report a failure if the native completion is lost.
local sequence = 0
local function bounded(fn, timeout)
    sequence = sequence + 1
    local topic = "CRYPTO_ASYNC_TEST_" .. sequence
    local result
    sys.taskInit(function()
        result = table.pack(pcall(fn))
        sys.publish(topic)
    end)
    if not result then sys.waitUntil(topic, timeout or 300000) end
    assert(result, "timeout waiting for " .. topic)
    assert(result[1], tostring(result[2]))
    return table.unpack(result, 2, result.n)
end

local function expect_error(values, reason)
    assert(values.n == 2 and values[1] == false and type(values[2]) == "string",
        "expected false and error reason")
    if reason then assert(values[2] == reason, tostring(values[2])) end
end

function suite.test_async_vectors()
    bounded(function()
        assert(type(crypto.modexp) == "function" and type(crypto.pbkdf2_hmac_sha512) == "function")
        local result = table.pack(crypto.modexp("\x05", "\x03", "\x00\x0f").wait())
        assert(result.n == 1 and result[1] == "\x00\x05", "padded odd composite")
        assert(crypto.modexp("\x20", "\x00", "\x01").wait() == "\x00", "modulus one")
        assert(crypto.modexp("\x20", "\x00", "\x03").wait() == "\x01", "zero exponent")
        assert(crypto.modexp("\x20", "\x02", "\x03").wait() == "\x01", "base reduction")
        -- Exercise high and low limbs on both sides of the folding cutoff.
        local packed_base = string.fromHex("ffff7fff00017ffffffe80008001")
        for _, vector in ipairs({
            {"7fffffffffffffffffffffffffff8001", "7dda8377df64f03fbf1183d4b820c650"},
            {"7ffffffffffffffffffffffffffeffff", "0ec0edb8959350ada33d10f26cac7447"},
        }) do
            assert(crypto.modexp(packed_base, "\xff\x01\x5a", string.fromHex(vector[1])).wait()
                == string.fromHex(vector[2]), "multi-limb modexp " .. vector[1])
        end
        assert(crypto.modexp(bases[1], "\x00" .. low, modulus).wait() == low_result, "leading zero exponent")
        expect_error(table.pack(crypto.modexp("b", "e", "\x00").wait()))
        expect_error(table.pack(crypto.modexp("b", "e", "\x0e").wait()))
        for _, len in ipairs({63, 64, 65}) do
            assert(crypto.pbkdf2_hmac_sha512(string.rep("p",129), "\x00s", 2, len).wait()
                == two_blocks:sub(1,len), "derived length " .. len)
        end
        assert(crypto.pbkdf2_hmac_sha512("", "", 1, 1).wait() == "\x6d", "empty password and salt")
        expect_error(table.pack(crypto.pbkdf2_hmac_sha512("p", "s", 0, 1).wait()))
        expect_error(table.pack(crypto.pbkdf2_hmac_sha512("p", "s", 1, 0).wait()))
        expect_error(table.pack(crypto.modexp(string.rep("b", 1025), "e", "\x03").wait()))
        expect_error(table.pack(crypto.modexp("b", string.rep("e", 513), "\x03").wait()))
        expect_error(table.pack(crypto.modexp("b", "e", string.rep("\x03", 513)).wait()))
        expect_error(table.pack(crypto.pbkdf2_hmac_sha512(string.rep("p", 4097), "s", 1, 1).wait()))
        expect_error(table.pack(crypto.pbkdf2_hmac_sha512("p", string.rep("s", 4097), 1, 1).wait()))
        local invalid
        crypto.pbkdf2_hmac_sha512("p", "s", 1, 4097).cb(function(...) invalid = table.pack(...) end)
        assert(invalid, "validation error not available immediately")
        expect_error(invalid)
    end)
end

local function derive()
    return crypto.pbkdf2_hmac_sha512(string.rep("P\x00",16), string.rep("\x00S",16), 100000, 64)
end

local function power(i)
    return crypto.modexp(bases[i], exponent, modulus)
end

local function measure(label, submit, expected, target_ms)
    if rtos.bsp() ~= "PC" then assert(feed_timer, "hardware watchdog setup failed") end
    local samples = {}
    local count = rtos.bsp() == "PC" and 1 or 6
    for run = 1, count do
        local _, heap_before = rtos.meminfo("sys")
        local ticks, max_gap = 0, 0
        local start = millis()
        local last = start
        local timer = sys.timerLoopStart(function()
            local now = millis()
            max_gap = math.max(max_gap, now - last)
            last = now
            ticks = ticks + 1
        end, 25)
        local ok, value, elapsed = pcall(bounded, function()
            start = millis()
            last = start
            local data = submit(run).wait()
            return data, millis() - start
        end)
        sys.timerStop(timer)
        assert(ok, tostring(value))
        max_gap = math.max(max_gap, start + elapsed - last)
        assert(value == expected(run), label .. " incorrect result")
        if elapsed >= 100 then assert(ticks > 0, label .. " starved Lua heartbeat") end
        if rtos.bsp() ~= "PC" then
            assert(max_gap < watchdog_ms - feed_ms, "heartbeat exhausted watchdog feeding margin")
        end
        log.info("crypto_async", label, "run", run, "ms", elapsed, "delta_ms", elapsed - target_ms,
            "heartbeat_count", ticks, "max_gap_ms", max_gap)
        local _, heap_after, heap_high_water = rtos.meminfo("sys")
        log.info("crypto_async", "sys_heap_before", heap_before, "sys_heap_after", heap_after,
            "sys_heap_lifetime_high_water", heap_high_water)
        if run > 1 then samples[#samples + 1] = elapsed end
    end
    if #samples > 0 then
        table.sort(samples)
        log.info("crypto_async", label, "median_ms", samples[3], "max_ms", samples[#samples])
    end
end

function suite.test_async_timing()
    local last, idle_max = millis(), 0
    for _ = 1, 5 do
        sys.wait(25)
        local now = millis()
        idle_max = math.max(idle_max, now - last)
        last = now
    end
    log.info("crypto_async", "heartbeat_period_ms", 25, "idle_max_gap_ms", idle_max)
    measure("modexp", function(i) return power(1 + (i-1)%2) end,
        function(i) return mod_results[1 + (i-1)%2] end, 1200)
    measure("pbkdf2", derive, function() return kdf_result end, 10000)
end

function suite.test_async_busy_and_recovery()
    for _, mod_first in ipairs({true,false}) do
        bounded(function()
            local calls, first, next_value = 0, nil, nil
            local job = mod_first and power(1) or derive()
            job.cb(function(...)
                calls = calls + 1
                first = table.pack(...)
                next_value = crypto.modexp("\x02", "\x03", "\x05").wait()
            end)
            local busy_wait = power(1)
            expect_error(table.pack(busy_wait.wait()), "busy")
            local busy_cb
            derive().cb(function(...) busy_cb = table.pack(...) end)
            collectgarbage("collect")
            local deadline = millis() + 295000
            while not busy_cb or next_value == nil do
                assert(millis() < deadline, "timeout waiting for callback resubmission")
                sys.wait(10)
            end
            expect_error(busy_cb, "busy")
            assert(first.n == 1 and first[1] == (mod_first and mod_results[1] or kdf_result))
            assert(calls == 1 and next_value == "\x03", "completion callback resubmission")
        end)
    end
end

return suite
