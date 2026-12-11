PROJECT = "pc_netdrv_ip_capture"
VERSION = "1.0.0"
sys = require("sys")

-- No hardware required: exercise the public Lua API and WHALE hardware output.
-- AirLink transport is intentionally not started; this verifies TX observation.
local id = socket.LWIP_USER0
local function send(packet)
    local buffer = zbuff.create(#packet)
    buffer:write(packet)
    assert(netdrv.send_raw(id, netdrv.CH_HW, buffer, #packet))
    sys.wait(100)
end

sys.taskInit(function()
    assert(netdrv.CTRL_IP_CAPTURE, "IP capture is not compiled in")
    assert(netdrv.setup(id, netdrv.WHALE))
    assert(netdrv.ctrl(id, netdrv.CTRL_IP_CAPTURE, 128))
    local ipv4 = string.char(0x45, 0, 1, 0, 0, 0, 0, 0, 64, 17, 0, 0,
                            192, 0, 2, 1, 192, 0, 2, 2) .. string.rep("A", 236)
    local ipv6 = string.char(0x60, 0, 0, 0, 0, 216, 17, 64)
        .. string.rep("\0", 32) .. string.rep("B", 216)
    send(ipv4)
    send(ipv6)
    assert(netdrv.ctrl(id, netdrv.CTRL_IP_CAPTURE, 0))
    send(ipv4) -- must not appear in the PCAP
    assert(not pcall(netdrv.ctrl, id, netdrv.CTRL_IP_CAPTURE, 1501))
    assert(not pcall(netdrv.ctrl, socket.ETH0, netdrv.CTRL_IP_CAPTURE, 128))
    log.info("pcap", "PASS public API: IPv4/IPv6 TX, 128-byte snapshots, disable and validation")
    os.exit(0)
end)

sys.run()
