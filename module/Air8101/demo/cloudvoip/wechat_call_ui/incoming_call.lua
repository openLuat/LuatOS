-- SDK 2.8 incoming IDs are local tokens, not WeChat room IDs. This controller
-- never submits them to the legacy business device-status endpoint.
local sys = require("sys")
local M = {}
-- tc_iot_media_content_e from device SDK 2.8.221 tc_iot_def.h.
-- TC_IOT_INCOMING_V2 passes it through unchanged; do not use phone-side 0/1.
local MEDIA_AUDIO, MEDIA_AUDIO_VIDEO = 1, 3

function M.new(deps)
    local ui = deps.ui
    local ring = require("ringtone").new({path=(deps.options.asset_path or "/luadb/") .. "incoming_ring.wav",
        native_ring=deps.options.audio and deps.options.audio.source == "air1103" and
            function(enabled) return deps.tc().audio_ring(enabled) end or nil,
        notify=deps.notify})
    local self = {}
    local function owned(call) return deps.current() == call end
    local function live(call) return owned(call) and not call.ending and not call.terminal end
    local function run(fn, on_error)
        sys.taskInit(function()
            local ok = pcall(fn)
            if not ok then
                if on_error then on_error() end
                deps.notify("来电操作失败，请重试或挂断")
            end
        end)
    end
    local function now_ms()
        local high, low = mcu.ticks2(1)
        return high * 1000000.0 + low
    end
    local function watch_ending(call)
        if call.end_deadline then return end
        call.end_deadline = now_ms() + 10000
        run(function()
            while owned(call) and now_ms() < call.end_deadline do sys.wait(100) end
            if not owned(call) then return end
            -- An unconfirmed end must keep its owner and UI. Allow another
            -- hangup request, but never turn a timeout into a fake terminal.
            call.end_pending = false
            ui.end_stalled(call.id)
            deps.notify("结束通话超时，请再次挂断或重启设备")
        end)
    end
    local function reject_unadopted(id)
        run(function()
            -- The native SDK may have accepted a newer token while the old
            -- Lua owner waits for cleanup, or while an outgoing HTTP is pending.
            -- Token validation in av_reject prevents ending the existing call.
            local ret = deps.tc().av_reject(id)
            if ret ~= 0 then deps.notify("新来电拒接失败，请检查通话状态", ret) end
        end)
    end
    local function start_ring(call)
        if not live(call) then return end
        ring:start(call.id, function()
            return live(call) and ui.get_state().phase == "ringing"
        end)
    end
    local function answer_failed(call, code)
        if not live(call) or call.accepted then return end
        call.answer_requested, call.native_started, call.local_media_ready = false, false, false
        ui.answer_failed(call.id)
        deps.notify("接听失败，请重试或拒接", code)
        start_ring(call)
    end
    local function video_unavailable(call, reason)
        if not live(call) or call.kind ~= "video" or call.video_unavailable then return end
        call.video_unavailable = true
        ui.video_unavailable(call.id)
        log.info("wechat.service", "incoming video unavailable", call.id, reason or 0)
    end
    local function connect_if_ready(call)
        if not live(call) or not call.accepted or not call.local_media_ready or call.talking then return end
        local tc = deps.tc()
        if type(tc.voip_state) == "function" then
            local state = tc.voip_state()
            if state and state.video_unavailable then video_unavailable(call, 0) end
        end
        if ui.connected(call.id) then
            call.talking = true
            deps.controls(call)
            log.info("wechat.service", "incoming media confirmed", call.id)
        end
    end

    function self:terminal(call, reason)
        if not owned(call) or call.terminal then return end
        call.terminal, call.ending = true, true
        ui.wait_end(call.id)
        watch_ending(call)
        run(function()
            if not ring:stop(call.id) then
                deps.notify("铃声停止失败，请重启设备")
                return
            end
            -- SDK completion can precede native media cleanup. Keep ownership
            -- until idle so the next ring cannot interfere with the old DAC.
            while owned(call) and deps.tc().voip_is_busy() do sys.wait(100) end
            if not owned(call) then return end
            deps.set_current(nil)
            ui.finish_call(reason, call.id)
        end)
    end

    function self:action(event)
        local call = deps.current()
        if not call or not call.native_incoming or call.id ~= event.call_id then return false end
        if event.action == "answer_call" then
            if not live(call) or call.answer_requested then return true end
            call.answer_requested = true
            run(function()
                if not live(call) then return end
                if not ring:stop(call.id) then answer_failed(call); return end
                if not live(call) or ui.get_state().phase ~= "connecting" then return end
                local tc = deps.tc()
                if not deps.ready() then answer_failed(call); return end
                -- A failed camera must not reject an audio-capable call. Native
                -- media startup reports a per-call video failure if necessary.
                local ret = tc.media_controls(false, true, call.kind == "video" and not call.video_unavailable)
                if not live(call) then return end
                if ret ~= 0 then answer_failed(call, ret); return end
                call.native_started = true
                ret = tc.av_accept(call.id)
                if ret ~= 0 then answer_failed(call, ret) end
            end, function() answer_failed(call) end)
            return true
        elseif event.action == "end_call" then
            if call.terminal or call.end_pending then return true end
            call.ending, call.end_pending = true, true
            watch_ending(call)
            run(function()
                if not owned(call) or call.terminal then return end
                if not ring:stop(call.id) then
                    call.end_pending = false
                    deps.notify("铃声停止失败，请再次挂断")
                    return
                end
                if not owned(call) or call.terminal then return end
                local tc = deps.tc()
                local ret = call.native_started and tc.voip_hangup() or tc.av_reject(call.id)
                if not owned(call) or call.terminal then return end
                if ret ~= 0 then
                    call.end_pending = false
                    deps.notify("结束通话失败，请再次挂断", ret)
                end
                -- A zero return only submits the request; wait for CALL_ENDED
                -- or CALL_FAILED, including cancellation during accept.
            end, function() call.end_pending = false end)
            return true
        end
        return false
    end

    sys.subscribe("TC_IOT_INCOMING_V2", function(id, media)
        if type(id) ~= "string" or id == "" then return end
        if deps.accept_incoming and not deps.accept_incoming(id) then return end
        local previous = deps.current()
        if previous then
            if previous.id ~= id then reject_unadopted(id) end
            return
        end
        local kind = media == MEDIA_AUDIO and "audio" or media == MEDIA_AUDIO_VIDEO and "video" or nil
        if not kind then
            -- Unknown/video-only media is outside this bidirectional-audio demo.
            -- Explicitly reject it so it cannot silently leave the SDK ringing.
            log.info("wechat.service", "incoming unsupported media", id, media)
            reject_unadopted(id)
            return
        end
        local call = {id=id, direction="incoming", kind=kind, native_incoming=true}
        local ok = ui.incoming(call.kind, id, true)
        if not ok then
            -- The UI may already have an outgoing action queued. Reject only
            -- this token; av_reject validates it against the native generation.
            reject_unadopted(id)
            return
        end
        deps.set_current(call)
        log.info("wechat.service", "incoming", id, call.kind, "sdk_media", media)
        start_ring(call)
        local deadline = now_ms() + 45000
        run(function()
            while live(call) and not call.accepted do
                -- Only unanswered ringing is rejected locally. An answer in
                -- progress owns its SDK accept/cancel result; if it fails and
                -- returns to ringing after the deadline, reject at that point.
                if now_ms() >= deadline and ui.get_state().phase == "ringing" then
                    ui.end_call("unanswered", call.id)
                    deps.notify("来电等待超时，正在拒接")
                    return
                end
                sys.wait(100)
            end
        end)
    end)
    sys.subscribe("TC_IOT_ACCEPTED", function(id)
        local call = deps.current()
        if not call or not call.native_incoming or call.id ~= id or not live(call) or not call.native_started then return end
        call.accepted = true
        connect_if_ready(call)
    end)
    sys.subscribe("TC_IOT_ACCEPT_ERROR", function(id, code)
        local call = deps.current()
        if call and call.native_incoming and call.id == id then answer_failed(call, code) end
    end)
    sys.subscribe("TC_IOT_HANGUP_ERROR", function(id, code)
        local call = deps.current()
        if not call or not call.native_incoming or call.id ~= id or call.terminal then return end
        call.end_pending = false
        deps.notify("结束通话失败，请再次挂断", code)
    end)
    sys.subscribe("TC_IOT_VIDEO_UNAVAILABLE", function(id, reason)
        local call = deps.current()
        if call and call.native_incoming and call.id == id then video_unavailable(call, reason) end
    end)
    function self:media_started(call)
        if not live(call) or not call.native_started then return end
        call.local_media_ready = true
        connect_if_ready(call)
    end
    return self
end

return M
