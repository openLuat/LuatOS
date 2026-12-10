local network = {}
local page, flight
local active_requests = 0
local online_pages = { catalog = true, fonts = true, upload = true }

local function apply()
    local next_flight = active_requests == 0 and not online_pages[page]
    if flight == next_flight then return end
    mobile.flymode(0, next_flight)
    flight = next_flight
    log.info("reader.network", "flight requested", flight)
end

function network.set_page(view)
    page = view
    apply()
end

function network.busy()
    return active_requests > 0
end

function network.request(run, ...)
    active_requests = active_requests + 1
    apply()
    local result = table.pack(pcall(run, ...))
    active_requests = active_requests - 1
    apply()
    if not result[1] then error(result[2], 0) end
    return table.unpack(result, 2, result.n)
end

function network.wait_online(adapter)
    local started = mcu.ticks()
    while not socket.adapter(adapter or socket.dft()) do
        local elapsed = ((mcu.ticks() - started) & 0xFFFFFFFF) * 1000 // mcu.hz()
        local remaining = 30000 - elapsed
        if remaining <= 0 then return false end
        sys.waitUntil("IP_READY", remaining)
    end
    return true
end

return network
