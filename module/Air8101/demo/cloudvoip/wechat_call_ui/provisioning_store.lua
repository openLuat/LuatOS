-- Each FSKV record is one versioned JSON value. Read-back must match before
-- exposing a QR code or acknowledging credential delivery to the server.
local M = {}
local keys = {wifi="a8608_wifi", session="a8608_session", config="a8608_config"}

function M.init()
    if not fskv then return false end
    local ok, result = pcall(fskv.init)
    return ok and result ~= false
end

function M.read(kind)
    local ok, raw = pcall(fskv.get, keys[kind])
    if not ok or type(raw) ~= "string" then return nil end
    local decoded, value = pcall(json.decode, raw)
    if not decoded or type(value) ~= "table" or value.version ~= 1 then return nil end
    return value
end

function M.write(kind, value)
    if not keys[kind] or type(value) ~= "table" or value.version ~= 1 then return false end
    local ok, encoded = pcall(json.encode, value)
    if not ok or type(encoded) ~= "string" then return false end
    local saved, result = pcall(fskv.set, keys[kind], encoded)
    if not saved or result == false then return false end
    local read, actual = pcall(fskv.get, keys[kind])
    return read and actual == encoded
end

function M.valid_config(value)
    if type(value) ~= "table" or value.version ~= 1 then return false end
    for _, key in ipairs({"product_id", "device_name", "device_secret", "model_id", "wxa_appid", "backend_base_url"}) do
        if type(value[key]) ~= "string" or value[key] == "" then return false end
    end
    if not require("https_json").valid_url(value.backend_base_url) then return false end
    return value.voip_type == 0 or value.voip_type == 1 or value.voip_type == 2
end

function M.valid_session(value)
    if type(value) ~= "table" or value.version ~= 1 then return false end
    for _, key in ipairs({"session_id", "scan_token", "device_token"}) do
        if type(value[key]) ~= "string" or value[key] == "" then return false end
    end
    return type(value.scan_expires_at) == "number" and type(value.device_expires_at) == "number"
end

return M
