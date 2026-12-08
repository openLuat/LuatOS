-- One local WAV request owns the DAC only while this incoming token is ringing.
-- Poll the request instead of registering a global audio_v2 callback: a late
-- REQUEST_END (or a reused request index) cannot stop a newer call's duplex.
local sys = require("sys")
local M = {}

function M.new(options)
    options = options or {}
    local self = {generation=0}
    local audio = options.audio or audio_v2
    local path = options.path or "/luadb/incoming_ring.wav"
    local notice = options.notify or function() end

    function self:stop(owner)
        while self.owner == owner and self.stopping do sys.wait(20) end
        if self.owner ~= owner then return true end
        self.generation = self.generation + 1
        self.stopping = true
        -- stop() synchronously cancels the audio request. Release the DAC/PA
        -- before av_accept is allowed to start the native duplex driver.
        local ok = pcall(function()
            if options.native_ring then
                if self.driver_owned and options.native_ring(false) ~= 0 then error("ring stop failed") end
                return
            end
            if self.request ~= nil then audio.stop(self.request); self.request = nil end
            if self.driver_owned then audio.shutdown(true, false, true) end
        end)
        self.stopping = false
        if not ok then return false end
        self.owner, self.driver_owned = nil, false
        return true
    end

    function self:start(owner, is_ringing)
        if self.owner == owner then return end
        -- Ownership is released explicitly by the call controller; never stop
        -- another token's request to make room for a late ringing task.
        if self.owner ~= nil then return end
        self.generation = self.generation + 1
        local generation = self.generation
        self.owner = owner
        sys.taskInit(function()
            local function active()
                return self.owner == owner and self.generation == generation and is_ringing()
            end
            if not active() then return end
            local ok = pcall(function()
                if options.native_ring then
                    if options.native_ring(true) ~= 0 then error("ring start failed") end
                    self.driver_owned = true
                    return
                end
                audio.config_pa_power_ctrl(true, 27, 1, 10)
                while active() do
                    self.driver_owned = true
                    local played, index = audio.play(path, true, 1)
                    if not played or type(index) ~= "number" then error("ringtone playback failed") end
                    self.request = index
                    while active() and audio.is_busy(index) do sys.wait(60) end
                    if not active() then return end
                    self.request = nil
                    sys.wait(350)
                end
            end)
            if not ok and self.owner == owner and self.generation == generation then
                self:stop(owner)
                notice("来电铃声不可用，请查看屏幕接听")
            end
        end)
    end
    return self
end

return M
