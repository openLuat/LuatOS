-- 通话界面的状态；不发网络请求、不操作音频/摄像头。
local M = {}
local Model = {}
Model.__index = Model

function M.new(options)
    return setmetatable({
        now = assert(options.now), emit = options.emit or function() end,
        screen = "home", phase = "idle", sequence = 0,
        muted = false, speaker_on = true, camera_on = true,
    }, Model)
end

function Model:duration()
    return self.started_at and math.max(0, math.floor((self.now() - self.started_at) / 1000)) or 0
end

function Model:snapshot()
    return {
        screen = self.screen, phase = self.phase, type = self.kind, call_id = self.call_id,
        direction = self.direction, demo_mode = false, target_open_id = self.target_open_id,
        muted = self.muted, speaker_on = self.speaker_on,
        camera_on = self.camera_on, video_unavailable = self.video_unavailable == true,
        native_incoming = self.native_incoming == true,
        ending_stalled = self.ending_stalled == true,
        -- Keep the service event contract; local phone-video preview is removed.
        video_scene = "device_to_phone", receive_video = false,
        duration_seconds = self:duration(),
    }
end

function Model:notify(action, extra)
    local event = self:snapshot()
    event.action = action
    for k, v in pairs(extra or {}) do event[k] = v end
    self.emit(event)
end

function Model:start(kind, call_id, video_scene, target_open_id)
    if kind ~= "audio" and kind ~= "video" then return false, "INVALID_TYPE" end
    if self.phase ~= "idle" then return false, "BUSY" end
    if video_scene ~= nil and video_scene ~= "device_to_phone" then return false, "INVALID_SCENE" end
    self.sequence = self.sequence + 1
    self.kind, self.screen, self.phase = kind, kind, "dialing"
    self.direction = "outgoing"
    self.target_open_id = target_open_id
    self.native_incoming, self.video_unavailable = false, false
    self.ending_stalled = false
    self.call_id = call_id or ("ui-" .. self.sequence)
    self.muted, self.speaker_on, self.camera_on = false, true, kind == "video"
    self.started_at = nil
    self:notify("start_call")
    return true, self.call_id
end

function Model:incoming(kind, call_id, native_incoming)
    if kind ~= "audio" and kind ~= "video" then return false, "INVALID_TYPE" end
    if self.phase ~= "idle" then return false, "BUSY" end
    self.sequence = self.sequence + 1
    self.kind, self.screen, self.phase = kind, kind, "ringing"
    self.direction = "incoming"
    self.target_open_id = nil
    self.native_incoming, self.video_unavailable = native_incoming == true, false
    self.ending_stalled = false
    self.call_id = call_id or ("ui-" .. self.sequence)
    self.muted, self.speaker_on, self.camera_on = false, true, kind == "video"
    self.started_at = nil
    self:notify("incoming_call")
    return true, self.call_id
end

function Model:answer(call_id)
    if call_id ~= self.call_id or self.phase == "idle" then return false, "STALE_CALL" end
    if self.direction ~= "incoming" or self.phase ~= "ringing" then return false, "NOT_RINGING" end
    self.phase = "connecting"
    self:notify("answer_call")
    return true
end

function Model:connected(call_id)
    if call_id ~= self.call_id or self.phase == "idle" then return false, "STALE_CALL" end
    if self.phase == "active" then return true end
    if self.phase ~= "dialing" and self.phase ~= "connecting" then return false, "NOT_ACCEPTED" end
    self.phase, self.started_at = "active", self.now()
    self:notify("call_connected")
    return true
end

function Model:answer_failed(call_id)
    if call_id ~= self.call_id or self.phase ~= "connecting" then return false end
    self.phase = "ringing"
    return true
end

function Model:video_failed(call_id)
    if call_id ~= self.call_id or self.phase == "idle" or self.kind ~= "video" then return false end
    self.video_unavailable, self.camera_on = true, false
    return true
end

function Model:mark_ending(call_id, retry)
    if call_id ~= self.call_id or self.phase == "idle" then return false, "STALE_CALL" end
    self.phase = "ending"
    if retry then self.ending_stalled = false end
    return true
end

function Model:request_end(reason, call_id)
    local ok, err = self:mark_ending(call_id)
    if not ok then return ok, err end
    self:notify("end_call", {reason=reason or "hangup"})
    return true
end

function Model:end_stalled(call_id)
    if call_id ~= self.call_id or self.phase ~= "ending" then return false end
    self.ending_stalled = true
    return true
end

function Model:end_call(reason, call_id)
    if call_id ~= self.call_id or self.phase == "idle" then return false, "STALE_CALL" end
    local last = self:snapshot()
    last.reason = reason or (self.phase == "dialing" and "cancelled" or "hangup")
    last.action = "end_call"
    self.screen, self.phase = "home", "idle"
    self.kind, self.call_id, self.started_at, self.direction = nil, nil, nil, nil
    self.target_open_id = nil
    self.native_incoming, self.video_unavailable = false, false
    self.ending_stalled = false
    self.emit(last)
    return true
end

function Model:toggle(action)
    if self.phase ~= "active" then return false, "NOT_CONNECTED" end
    if action == "mute" then
        self.muted = not self.muted
    elseif action == "speaker" then
        self.speaker_on = not self.speaker_on
    elseif action == "camera" and self.kind == "video" and not self.video_unavailable then
        self.camera_on = not self.camera_on
    else
        return false, "INVALID_ACTION"
    end
    self:notify("toggle_" .. action)
    return true
end

function M.format_duration(seconds)
    seconds = math.max(0, math.floor(seconds))
    return string.format("%02d:%02d", seconds // 60, seconds % 60)
end

return M
