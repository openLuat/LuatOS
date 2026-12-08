-- Local display names only; cloud identities and call authorization stay unchanged.
local M = {max_length=16}

function M.normalize(value)
    if type(value) ~= "string" then return nil end
    local ok, valid = pcall(function()
        for _, cp in utf8.codes(value) do
            if cp < 32 or (cp >= 127 and cp <= 159) or cp == 0x2028 or cp == 0x2029 then return false end
        end
        return true
    end)
    if not ok or not valid then return nil end
    value = value:gsub("^ +", ""):gsub(" +$", "")
    if utf8.len(value) > M.max_length then return nil end
    return value
end

function M.new(identity)
    if type(identity) ~= "table" then return nil end
    local scope = {}
    for _, field in ipairs({"product_id", "device_name", "wxa_appid"}) do
        local value = identity[field]
        if type(value) ~= "string" or value == "" or value:find("%z") then return nil end
        scope[field] = value
    end
    local prefix = scope.product_id .. "\0" .. scope.device_name .. "\0" .. scope.wxa_appid .. "\0"
    local cache, store = {}, {}
    local initialized = false
    local function ready()
        if initialized then return true end
        if not fskv or type(fskv.init) ~= "function" then return false end
        local ok, result = pcall(fskv.init)
        initialized = ok and result ~= false
        return initialized
    end
    local function key(open_id)
        if type(open_id) ~= "string" or open_id == "" or open_id:find("%z") then return nil end
        -- FSKV keys are limited to 63 bytes. Retain the full identity in the record.
        local ok, digest = pcall(function() return crypto.sha256(prefix .. open_id) end)
        if not ok or type(digest) ~= "string" or #digest ~= 64 then return nil end
        return "wc_note_" .. digest:sub(1, 48)
    end
    function store:get(open_id)
        if cache[open_id] ~= nil then return cache[open_id] ~= false and cache[open_id] or nil end
        local record_key = key(open_id)
        if not record_key or not ready() then return nil end
        local ok, encoded = pcall(fskv.get, record_key)
        if not ok then return nil end
        local decoded, record = pcall(json.decode, encoded)
        if decoded and type(record) == "table" and record.version == 1
            and record.product_id == scope.product_id and record.device_name == scope.device_name
            and record.wxa_appid == scope.wxa_appid and record.open_id == open_id then
            local name = M.normalize(record.remark)
            cache[open_id] = name and name ~= "" and name or false
        else
            cache[open_id] = false
        end
        return cache[open_id] ~= false and cache[open_id] or nil
    end
    function store:save(open_id, value)
        local name, record_key = M.normalize(value), key(open_id)
        if not name or not record_key or not ready() then return false end
        local record = {version=1, product_id=scope.product_id, device_name=scope.device_name,
            wxa_appid=scope.wxa_appid, open_id=open_id, remark=name}
        local ok, encoded = pcall(json.encode, record)
        if not ok or type(encoded) ~= "string" or #encoded > 4095 then return false end
        -- Empty names explicitly restore the cloud/default label. Cache changes
        -- only after durable storage has been read back successfully.
        local written, result = pcall(fskv.set, record_key, encoded)
        if not written or result == false then return false end
        local read, saved = pcall(fskv.get, record_key)
        if not read or saved ~= encoded then return false end
        cache[open_id] = name ~= "" and name or false
        return true
    end
    return store
end

return M
