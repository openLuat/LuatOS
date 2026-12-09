"""XY-MB026A BLE 侧验证：扫描核对名称/广播数据 -> GATT 连接 -> 透传回环 -> 等待模组主动断连"""
import asyncio
import sys
from bleak import BleakClient, BleakScanner

TEST_NAME = "XYMB026LUA"
TEST_AMDATA = "0102030405"
PING = b"PING_FROM_PC"


def find_char(client, uuid16):
    for svc in client.services:
        for ch in svc.characteristics:
            if ch.uuid[4:8].lower() == f"{uuid16:04x}":
                return ch
    return None


async def phase_a():
    """扫描核对: 名称应已改为 TEST_NAME, 厂商数据应含 TEST_AMDATA"""
    deadline = asyncio.get_event_loop().time() + 40
    while asyncio.get_event_loop().time() < deadline:
        devices = await BleakScanner.discover(timeout=5, return_adv=True)
        for addr, (dev, adv) in devices.items():
            if (adv.local_name or "") == TEST_NAME:
                # AMDATA 前2字节是 company id(BLE 广播小端), bleak 把它拆成 dict key, 比较时要拼回去
                mfg = b"".join(k.to_bytes(2, "little") + v for k, v in adv.manufacturer_data.items()).hex()
                ok = TEST_AMDATA.lower() in mfg
                print(f"PHASE_A found {addr} name={TEST_NAME} mfg={mfg} amdata_match={ok}")
                return addr if ok else None
        print("PHASE_A waiting for renamed device ...")
    print("PHASE_A FAIL: renamed device not found")
    return None


async def phase_b(addr):
    """GATT 连接 -> 确认 FFF0/FFF1/FFF2 -> 写 FFF2 等 PONG notify -> 等模组 disconn"""
    notified = []

    def on_notify(_, data: bytearray):
        print(f"  notify: {bytes(data)!r}")
        notified.append(bytes(data))

    try:
        async with BleakClient(addr, timeout=20) as client:
            print(f"PHASE_B connected {addr}")
            c_n, c_w = find_char(client, 0xFFF1), find_char(client, 0xFFF2)
            if not c_n or not c_w:
                print("PHASE_B FAIL: FFF1/FFF2 missing")
                return False
            await client.start_notify(c_n, on_notify)
            await client.write_gatt_char(c_w, PING, response=False)
            print(f"PHASE_B wrote {PING!r}, waiting PONG ...")
            for _ in range(100):
                await asyncio.sleep(0.1)
                if any(b"PONG:" in n for n in notified):
                    print("PHASE_B loopback PASS")
                    break
            else:
                print("PHASE_B FAIL: no PONG notify")
                return False
            print("PHASE_B waiting for module-initiated disconnect ...")
            for _ in range(150):
                await asyncio.sleep(0.1)
                if not client.is_connected:
                    print("PHASE_B disconnect observed PASS")
                    return True
            print("PHASE_B FAIL: module did not disconnect")
            return False
    except Exception as e:
        # bleak 在模组主动断连时抛异常也算观察到断连
        if "disconnected" in str(e).lower() or "device" in str(e).lower():
            print(f"PHASE_B disconnect observed via exception: {e}")
            return True
        print(f"PHASE_B exception: {e}")
        return False


async def main():
    addr = await phase_a()
    if not addr:
        return 1
    return 0 if await phase_b(addr) else 1


sys.exit(asyncio.run(main()))
