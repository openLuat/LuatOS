--[[
@module  exhsp
@summary HSP v1 串口屏屏端协议扩展库
@version 1.0.0
@date    2026.11.27
@author  江访
@usage
通过 exhsp.create 创建屏端实例，每条连接使用自己的实例。
应用负责 UART 收发、发送队列及帧间隔，并用回调接入 AIRUI 或 PLCUI。
支持握手、变量读写、切页、触摸事件和滑块事件，其他命令可由项目注册处理函数。

local exhsp = require("exhsp")
local screen = exhsp.create({
    dictionary = {
        pages = {{index = 1}},
        variables = {{address = 0x0100, type = "I16", initial = 0}},
    },
    send = function(bytes)
        -- 真机接入时将 bytes 交给串口发送队列，保持顺序和至少 10 ms 帧间隔。
        log.info("exhsp", "TX", #bytes)
    end,
})
screen:ready()
-- UART 每次收到的数据传入 screen:feed(bytes)。

一、调用方必须提供的
1、send(bytes)：把一帧字节按顺序发出去，帧间留 10ms 间隔，返回 false 表示发送失败
2、串口收到的字节逐段交给 screen:feed(bytes)，半帧由库自己缓存
3、screen:reset()：链路重连或长时间收不到数据时清掉半帧

二、变量地址分区
1、0x0000~0x000F：系统地址，类型固定，需按固定类型在变量表里声明
2、0x0010~0x00FF：库保留地址（0x0010 型号 / 0x0011 固件版本 / 0x0012 协议版本），库自动登记
3、0x0100~0xFFFF：项目变量，自由声明，也是 screen:set() 唯一能写的范围

本文件的对外接口有 13 个：
1、exhsp.create(options)              ：创建屏实例，返回 screen
2、exhsp.page_frame(index)            ：生成一帧切页命令
3、exhsp.version()                    ：返回本库版本号
4、screen:ready()                     ：UI 首页与串口就绪后发就绪帧，也用于 MCU 握手应答
5、screen:get(address)                ：读变量当前值
6、screen:set(address, value, source) ：写变量，source 传 {source = "user"} 时按用户改动上报
7、screen:touch(control, event, value)：上报一次触摸事件
8、screen:slider(control, value, step)：上报滑杆拖动过程
9、screen:set_page(index)             ：UI 自己切页时同步页号，不发帧
10、screen:remote_read(address)       ：生成单条变量上报帧
11、screen:feed(bytes)                ：喂入串口收到的字节
12、screen:reset()                    ：清空半帧
13、screen:destroy()                  ：关闭实例，之后收发全部失效

协议帧格式、命令字、变量类型、错误码、数量限制见文档库 osapi/ext/exhsp.md
]]

local HSP = {}
local Screen = {}
Screen.__index = Screen

-- 帧头 0xAA 0x55
local HEADER = "\170\85"
-- 单帧载荷上限（字节），不含命令字
local MAX_PAYLOAD = 1024
-- 命令字：0x80~0x8F 由 MCU 发出，0xA0~0xAF 与 0xF0 由屏发出
local COMMAND = {WRITE = 0x80, READ = 0x81, PAGE = 0x82, HANDSHAKE = 0x8F,
    TOUCH = 0xA0, REPORT = 0xA1, READY = 0xA2, SLIDER = 0xA3, ACK = 0xF0}
-- 应答帧错误码，见文档 osapi/ext/exhsp.md「错误码」
local ERR = {CRC = 1, LENGTH = 2, ADDRESS = 3, TYPE = 4, VERSION = 5,
    COMMAND = 6, RANGE = 7, BUSY = 8}
-- 变量类型：{类型ID, string.pack 格式, 固定字节数}，STR 无格式且长度可变
local TYPES = {
    U8 = {1, "I1", 1}, U16 = {2, "I2", 2}, U32 = {3, "I4", 4},
    I8 = {4, "i1", 1}, I16 = {5, "i2", 2}, I32 = {6, "i4", 4},
    F32 = {7, "f", 4}, STR = {16}, ICON = {17, "I2", 2}, COLOR = {18, "I2", 2}
}
-- 触摸事件 1~8 各自的数据格式，"STR" 表示跟随 UTF-8 字符串，"" 表示不带数据
local EVENT_FORMAT = {
    [1] = "", [2] = "", [3] = ">I2", [4] = ">I4", [5] = "STR",
    [6] = ">I2", [7] = ">I4", [8] = ">i4"
}

-- 计算 CRC16（多项式 0xA001，初值 0xFFFF），入参为命令字与载荷拼成的 body
local function crc16(body)
    local crc = 0xFFFF
    for index = 1, #body do
        crc = crc ~ body:byte(index)
        for _ = 1, 8 do
            crc = (crc >> 1) ~ ((crc & 1) ~= 0 and 0xA001 or 0)
        end
    end
    return crc
end

-- 判断是否为有限数，排除 NaN 与正负无穷
local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

-- 判断是否为落在 [minimum, 0xFFFF] 内的整数
local function word(value, minimum)
    return math.type(value) == "integer" and value >= minimum and value <= 0xFFFF
end

-- 校验字符串是否为合法 UTF-8。LuatOS 的部分固件不带标准 utf8 库，这里自实现
local function valid_utf8(value)
    local position = 1
    while position <= #value do
        local lead, next_byte = value:byte(position, position + 1)
        if lead < 0x80 then
            position = position + 1
        else
            local size
            if lead >= 0xC2 and lead <= 0xDF then size = 2
            elseif lead >= 0xE0 and lead <= 0xEF then size = 3
            elseif lead >= 0xF0 and lead <= 0xF4 then size = 4
            else return false end
            if position + size - 1 > #value then return false end
            if (lead == 0xE0 and next_byte < 0xA0) or (lead == 0xED and next_byte >= 0xA0)
                or (lead == 0xF0 and next_byte < 0x90) or (lead == 0xF4 and next_byte >= 0x90) then
                return false
            end
            for index = position + 1, position + size - 1 do
                local byte = value:byte(index)
                if byte < 0x80 or byte > 0xBF then return false end
            end
            position = position + size
        end
    end
    return true
end

-- 把值按类型编码为线上字节串，返回 线上字节、归一化后的值
-- STR 校验长度与 UTF-8；U32 拆成两个 U16 编码以避开浮点精度
local function encode_value(kind, value)
    if kind == TYPES.STR then
        assert(type(value) == "string" and #value <= MAX_PAYLOAD - 5 and valid_utf8(value),
            "invalid UTF-8 string or length")
        return value, value
    end
    assert(finite(value), "invalid numeric value")
    if kind == TYPES.U32 then
        assert(value >= 0 and value <= 4294967295.0 and value % 1 == 0, "U32 exceeds wire range")
        return string.pack(">I2I2", math.floor(value / 65536), value % 65536), value
    end
    local format = ">" .. kind[2]
    local wire = string.pack(format, value)
    local normalized = string.unpack(format, wire)
    assert(finite(normalized), "numeric value exceeds wire range")
    return wire, normalized
end

-- 编码一个变量条目：地址 U16 + 类型 ID U8 + 数据长度 U16 + 数据
local function entry(address, kind, value)
    local wire = encode_value(kind, value)
    return string.pack(">I2BI2", address, kind[1], #wire) .. wire
end

-- 编码完整帧：帧头 + 版本 + body 长度 + 命令字 + 载荷 + CRC16
local function frame(command, payload)
    assert(#payload <= MAX_PAYLOAD, "HSP payload exceeds 1024 bytes")
    local body = string.char(command) .. payload
    return HEADER .. string.pack(">BI2", 1, #body) .. body .. string.pack("<I2", crc16(body))
end

--[[
@api exhsp.page_frame(index)

@summary 生成一帧切页命令

@number
index
目标页号；
取值范围：1到0xFFFF；
必须传入，不允许为空或者nil；

@return string
完整帧字节串，交给send()发出

@usage
-- 生成切到第2页的命令帧，可用作联调输入
local bytes = exhsp.page_frame(2)
]]
function HSP.page_frame(index)
    return frame(COMMAND.PAGE, string.pack(">I2", index))
end

-- 发出一帧，实例已关闭时直接返回 false
function Screen:_emit(command, payload)
    if self.closed then return false end
    return self.send(frame(command, payload)) ~= false
end

--[[
@api screen:remote_read(address)

@summary 生成单条变量的上报帧

@number
address
变量地址；
取值范围：0x0000到0xFFFF；
必须传入，不允许为空或者nil；

@return string
完整帧字节串，交给send()发出；
地址未登记时返回nil；

@usage
-- 把地址0x0100的当前值打成一帧上报
local bytes = screen:remote_read(0x0100)
]]
function Screen:remote_read(address)
    local item = self.variables[address]
    if item then return frame(COMMAND.REPORT, entry(address, item.kind, item.value)) end
end

-- 回一帧应答：结果、原命令字、错误码
function Screen:_ack(command, error_code)
    self:_emit(COMMAND.ACK, string.char(error_code == 0 and 0 or 1, command, error_code))
end

--[[
@api screen:ready()

@summary 发出就绪帧

@return bool
发出成功返回true；
实例已关闭或者发送失败返回false；

@usage
-- 首个UI页面画完、串口初始化好之后调用一次
-- MCU发HANDSHAKE空帧时，库也会自动回这一帧
screen:ready()
]]
function Screen:ready()
    return self:_emit(COMMAND.READY, "\1" .. self.firmware .. "\0\0")
end

--[[
@api screen:get(address)

@summary 读变量当前值

@number
address
变量地址；
取值范围：0x0000到0xFFFF；
必须传入，不允许为空或者nil；

@return 任意类型
变量当前值；
地址未登记时返回nil；

@usage
-- 读地址0x0100的当前值
local value = screen:get(0x0100)
]]
function Screen:get(address)
    local item = self.variables[address]
    return item and item.value
end

-- 按地址列表合并上报，单帧最多 32 条，超出或超过载荷上限就先发一帧
function Screen:_report(addresses)
    local batch, size = {}, 0
    for _, address in ipairs(addresses) do
        local item = self.variables[address]
        local data = entry(address, item.kind, item.value)
        if #batch == 32 or size + #data > MAX_PAYLOAD then
            self:_emit(COMMAND.REPORT, table.concat(batch))
            batch, size = {}, 0
        end
        batch[#batch + 1], size = data, size + #data
    end
    if #batch > 0 then self:_emit(COMMAND.REPORT, table.concat(batch)) end
end

--[[
@api screen:set(address, value, source)

@summary 写变量值

@number
address
变量地址；
取值范围：0x0100到0xFFFF，只接受项目变量，系统地址写入会报错；
必须传入，不允许为空或者nil；

@任意类型
value
新值，按变量声明的类型校验；
必须传入，不允许为空或者nil；

@table or nil
source
值的来源；
屏幕上的用户操作传{source = "user"}，此时若该变量声明了report = true，会在50ms后合并上报；
业务侧改值不传即可，不会上报；
也可以传true，等价于{source = "user"}，留给旧代码用；

@return bool
值写入返回true；
实例已关闭返回false；
新值与原值相同返回false；

@usage
-- 屏幕上用户改的，会合并上报
screen:set(0x0100, 1, {source = "user"})
-- 业务侧改的，不上报
screen:set(0x0100, 1)
-- 切页不要用set，用screen:set_page(index)
]]
function Screen:set(address, value, user_change)
    if self.closed then return false end
    local item = assert(address >= 0x0100 and self.variables[address], "unknown project variable")
    local _, normalized = encode_value(item.kind, value)
    if item.value == normalized then return false end
    item.value = normalized
    local from_user = user_change == true or (type(user_change) == "table" and user_change.source == "user")
    if from_user and item.report then
        self.pending[address] = true
        if not self.report_scheduled then
            self.report_scheduled = true
            self.schedule(50, function()
                if self.closed then return end
                local addresses = {}
                for key in pairs(self.pending) do addresses[#addresses + 1] = key end
                self.pending, self.report_scheduled = {}, false
                table.sort(addresses)
                self:_report(addresses)
            end)
        end
    elseif self.pending[address] then
        self.pending[address] = nil
    end
    return true
end

--[[
@api screen:touch(control, event, value)

@summary 上报一次触摸事件

@number
control
控件ID；
取值范围：0x0000到0xFFFF；
必须传入，不允许为空或者nil；

@number
event
事件号；
取值范围：1到8，各事件带的数据见文档 osapi/ext/exhsp.md「触摸事件」；
必须传入，不允许为空或者nil；

@任意类型 or nil
value
事件数据；
事件1、2不带数据，不传即可；
事件3、6传U16；
事件4、7传U32；
事件5传UTF-8字符串；
事件8传I32；

@return bool
发出成功返回true；
实例已关闭或者发送失败返回false；

@usage
-- 上报一次不带数据的触摸事件
screen:touch(1001, 1)
-- 上报事件8，带最终值30
screen:touch(1001, 8, 30)
]]
function Screen:touch(control, event, value)
    local format = assert(EVENT_FORMAT[event], "unknown touch event")
    local data
    if format == "STR" then
        data = encode_value(TYPES.STR, value)
    else
        if event == 4 or event == 7 then
            data = encode_value(TYPES.U32, value)
        else
            data = format == "" and "" or string.pack(format, value)
        end
    end
    return self:_emit(COMMAND.TOUCH, string.pack(">I2BI2", self.page, event, control) .. data)
end

--[[
@api screen:slider(control, value, step)

@summary 上报滑杆拖动过程

@number
control
控件ID；
取值范围：0x0000到0xFFFF；
必须传入，不允许为空或者nil；

@number
value
滑杆当前值；
取值范围：-2147483648到2147483647；
必须传入，不允许为空或者nil；

@number or nil
step
步进，拖动时每跳一格上报一次；
取值范围：0到255；
不传时默认为5；

@return bool
发出成功返回true；
实例已关闭或者发送失败返回false；

@usage
-- 拖动过程中按步进上报
screen:slider(1001, 30, 5)
-- 松手后的最终值用screen:touch(control, 8, value)上报
screen:touch(1001, 8, 30)
]]
function Screen:slider(control, value, step)
    return self:_emit(COMMAND.SLIDER, string.pack(">I2i4B", control, value, step or 5))
end

-- 执行一次切页，返回协议错误码；on_page 返回 false 时回 ERR.BUSY
function Screen:_switch_page(index)
    if not self.pages[index] then return ERR.RANGE end
    if index == self.page then return 0 end
    if self.on_page and self.on_page(index) == false then return ERR.BUSY end
    self.page = index
    self.variables[0].value = index
    return 0
end

--[[
@api screen:set_page(index)

@summary 同步当前页号

@number
index
目标页号，必须已在页列表里；
取值范围：1到0xFFFF；
必须传入，不允许为空或者nil；

@return 无

@usage
-- UI自己切完页后调用，只改页号不发帧
-- MCU发来的切页由库自动处理，不需要调这个
screen:set_page(3)
]]
function Screen:set_page(index)
    assert(self.pages[index], "unknown page")
    self.page = index
    self.variables[0].value = index
end

-- 处理 WRITE 命令：逐条校验变量条目，全部通过后一次性提交并回调 on_write
-- 单次最多 32 个变量条目；载荷里的地址 0 表示切页请求，页号取该条目的数据
function Screen:_write(payload)
    if #payload == 0 then return ERR.LENGTH end
    local changes, position, page = {}, 1
    while position <= #payload do
        if #changes == 32 then return ERR.RANGE end
        if position + 4 > #payload then return ERR.LENGTH end
        local address, type_id, size, start = string.unpack(">I2BI2", payload, position)
        if start + size - 1 > #payload then return ERR.LENGTH end
        local item = self.variables[address]
        if not item or item.readonly then return ERR.ADDRESS end
        local kind = item.kind
        if kind[1] ~= type_id or (kind[3] and kind[3] ~= size) then return ERR.TYPE end
        local value
        if kind == TYPES.STR then
            value = payload:sub(start, start + size - 1)
            if not valid_utf8(value) then return ERR.TYPE end
        elseif kind == TYPES.U32 then
            local high, low = string.unpack(">I2I2", payload, start)
            value = high * 65536.0 + low
        else
            value = string.unpack(">" .. kind[2], payload, start)
            if not finite(value) then return ERR.RANGE end
        end
        if address == 0 then
            if not self.pages[value] then return ERR.RANGE end
            page = value
        end
        changes[#changes + 1] = {address = address, type = item.type, value = value}
        position = start + size
    end
    if page then
        local error_code = self:_switch_page(page)
        if error_code ~= 0 then return error_code end
    end
    for _, change in ipairs(changes) do
        if change.address ~= 0 then
            self.variables[change.address].value = change.value
            self.pending[change.address] = nil
        end
    end
    if self.on_write then self.on_write(changes) end
    return 0
end

-- 处理 READ 命令：载荷为若干个 U16 地址，最多 16 个，结果用 REPORT 帧回
-- 未登记的地址回一条空条目（类型 U8、长度 0）
function Screen:_read(payload)
    if #payload == 0 or #payload % 2 ~= 0 then return ERR.LENGTH end
    if #payload > 32 then return ERR.RANGE end
    local result, size = {}, 0
    for position = 1, #payload, 2 do
        local address = string.unpack(">I2", payload, position)
        local item = self.variables[address]
        local data = item and entry(address, item.kind, item.value)
            or string.pack(">I2BI2", address, TYPES.U8[1], 0)
        size = size + #data
        if size > MAX_PAYLOAD then return ERR.RANGE end
        result[#result + 1] = data
    end
    self:_emit(COMMAND.REPORT, table.concat(result))
end

-- 分发一帧已校验的命令，version 为帧头里的协议版本，payload 不含命令字
function Screen:_receive(version, command, payload)
    if command >= 0xA0 then return end -- 0xA0 以上是屏发出的命令，屏自己不处理
    local error_code
    if version ~= 1 then
        error_code = ERR.VERSION
    elseif command == COMMAND.HANDSHAKE then
        if #payload == 0 then self:ready(); return end
        error_code = ERR.LENGTH
    elseif command == COMMAND.WRITE then
        error_code = self:_write(payload)
    elseif command == COMMAND.READ then
        error_code = self:_read(payload)
    elseif command == COMMAND.PAGE then
        if #payload ~= 2 and #payload ~= 4 then
            error_code = ERR.LENGTH
        elseif #payload == 4 and payload:byte(3) ~= 0 then
            error_code = ERR.RANGE
        else
            error_code = self:_switch_page(string.unpack(">I2", payload))
        end
    elseif self.handlers[command] then
        local code, value = self.handlers[command](payload)
        assert(word(code, 0) and code <= ERR.BUSY, "HSP handler must return a protocol error code")
        error_code = code
        if value ~= nil then
            assert(error_code == 0 and word(value, 0), "HSP query value must be a U16 on success")
            self:_emit(COMMAND.ACK, string.pack(">BBBI2", error_code == 0 and 0 or 1,
                command, error_code, value))
            return
        end
    else
        error_code = ERR.COMMAND
    end
    if error_code then self:_ack(command, error_code) end
end

-- 从缓冲里连续取出完整帧并分发；半帧留在缓冲里等下一批字节
-- 帧头丢失按字节重同步；长度非法丢 2 字节并回 ERR.LENGTH；CRC 错丢 2 字节，
-- 开了 diagnostic 才回 ERR.CRC
function Screen:_parse()
    while not self.closed do
        local start = self.buffer:find(HEADER, 1, true)
        if not start then
            self.buffer = self.buffer:sub(-1) == HEADER:sub(1, 1) and HEADER:sub(1, 1) or ""
            return
        end
        if start > 1 then self.buffer = self.buffer:sub(start) end
        if #self.buffer < 6 then return end
        local version, length, command = string.unpack(">BI2B", self.buffer, 3)
        if length < 1 or length > MAX_PAYLOAD + 1 then
            self.buffer = self.buffer:sub(2)
            if command < 0xA0 then self:_ack(command, ERR.LENGTH) end
        else
            if #self.buffer < 7 + length then return end
            local body = self.buffer:sub(6, 5 + length)
            local expected = string.unpack("<I2", self.buffer, 6 + length)
            if crc16(body) == expected then
                self.buffer = self.buffer:sub(8 + length)
                self:_receive(version, command, body:sub(2))
            else
                self.buffer = self.buffer:sub(2)
                if self.diagnostic and command < 0xA0 then self:_ack(command, ERR.CRC) end
            end
        end
    end
end

--[[
@api screen:feed(bytes)

@summary 喂入串口收到的字节

@string
bytes
串口收到的字节，任意长度、任意切分都可以；
必须传入，不允许为空或者nil；

@return 无

@usage
-- 串口收数回调里把收到的字节交给库
-- 收到半截帧会留在库里等下一批字节，实例已关闭时直接丢弃
screen:feed(data)
]]
function Screen:feed(bytes)
    if self.closed then return end
    for start = 1, #bytes, 256 do
        if self.closed then return end
        self.buffer = self.buffer .. bytes:sub(start, start + 255)
        self:_parse()
    end
end

--[[
@api screen:reset()

@summary 清空接收缓冲

@return 无

@usage
-- 链路重连、或者收完一帧后长时间没有后续字节时调用，丢掉半截帧
-- 页面与变量值不受影响
screen:reset()
]]
function Screen:reset()
    self.buffer = ""
end

--[[
@api exhsp.create(options)

@summary 创建HSP屏实例，每条串口连接各自建一个

@table
options
创建参数与变量表；
必须传入，不允许为空或者nil；
取值范围：包含以下子参数：
{
send = ,
必选，把一帧字节按顺序发出去，帧间留10ms间隔；
返回false表示发送失败；
数据类型：function；

schedule = ,
延时执行回调，写法为schedule(ms, callback)；
变量表里有report = true的变量时必选；
数据类型：function；

firmware = ,
固件版本，恰好3个可打印ASCII字符，例如"1.2"；
不传时默认"1.0"；
数据类型：string；

model = ,
设备型号字符串，写入系统地址0x0010；
不传时默认"Air8607"；
数据类型：string；

dictionary = ,
变量表与页表，不传时直接取options自身；
数据类型：table；

pages = ,
页列表，每项形如{index = 1}；
页号取值1到0xFFFF且不重复，至少一页；
数据类型：table；

variables = ,
变量列表，每项形如{address, type, initial, readonly, report}；
address为地址，取值0x0000到0xFFFF且不重复；
type为类型，取值"U8"/"U16"/"U32"/"I8"/"I16"/"I32"/"F32"/"STR"/"ICON"/"COLOR"；
initial为初值，不传时STR默认""、其余默认0；
readonly（或者readOnly）为true表示只读，MCU写入会被拒；
report为true表示屏幕上用户改动后要合并上报，此时必须提供schedule；
数据类型：table；

handlers = ,
自定义查询命令表，写法为{[0x83] = 函数, ..., [0x86] = 函数}；
函数入参为载荷，返回协议错误码，成功时可以再多返回一个U16查询值；
载荷由函数自己校验；
数据类型：table；

on_page = ,
MCU要求切页时立即执行；
返回false表示忙，库回错误码8；
数据类型：function；

on_write = ,
整批写入校验通过并提交后刷新界面；
入参changes为{address, type, value}列表，含地址0的切页条目；
数据类型：function；

diagnostic = ,
为true时CRC校验错的帧也回ACK，默认不回；
数据类型：bool；

}

@return table
HSP屏实例；

@usage
local exhsp = require "exhsp"

screen = exhsp.create({
    send = send_frame,
    schedule = schedule_task,
    firmware = "1.2",
    model = "Air8607",
    pages = {{index = 1}, {index = 2}},
    variables = {
        {address = 0x0100, type = "U16", initial = 0, report = true},
        {address = 0x0101, type = "STR", initial = ""},
    },
    on_page = switch_page,
    on_write = refresh_ui,
})
]]
function HSP.create(options)
    assert(type(options.send) == "function", "HSP send callback is required")
    local firmware = options.firmware or "1.0"
    assert(type(firmware) == "string" and #firmware == 3 and not firmware:find("[^ -~]"),
        "firmware must be exactly three printable ASCII characters")
    local dictionary = options.dictionary or options
    local handlers = {}
    for command, handler in pairs(options.handlers or {}) do
        assert(math.type(command) == "integer" and command >= 0x83 and command <= 0x86
            and type(handler) == "function", "invalid optional HSP handler")
        handlers[command] = handler
    end
    local self = setmetatable({
        send = options.send, schedule = options.schedule, firmware = firmware,
        on_page = options.on_page, on_write = options.on_write, diagnostic = options.diagnostic,
        variables = {}, pages = {}, pending = {}, buffer = "", handlers = handlers
    }, Screen)
    for _, page in ipairs(dictionary.pages or {}) do
        assert(word(page.index, 1) and not self.pages[page.index], "invalid or duplicate page ID")
        self.pages[page.index] = true
        self.page = self.page or page.index
    end
    assert(self.page, "at least one page is required")
    -- 登记一个变量：校验类型、按初值归一化后写入变量表
    local function register(address, type_name, initial, readonly, report)
        local kind = assert(TYPES[type_name], "unknown HSP variable type")
        local _, value = encode_value(kind, initial)
        self.variables[address] = {type = type_name, kind = kind, value = value,
            readonly = readonly, report = report}
    end
    -- 系统地址：0x0000 当前页号、0x0010 型号、0x0011 固件版本、0x0012 协议版本
    register(0, "U16", self.page)
    register(0x0010, "STR", options.model or "Air8607", true)
    register(0x0011, "STR", firmware, true)
    register(0x0012, "STR", "1", true)
    -- 系统地址的固定类型表；0x0010~0x00FF 是库保留区，变量表里声明了也不会再登记
    local declared = {}
    local system_types = {[0]="U16", [1]="U8", [2]="U8", [3]="U32",
        [0x10]="STR", [0x11]="STR", [0x12]="STR"}
    for _, item in ipairs(dictionary.variables or {}) do
        assert(word(item.address, 0) and not declared[item.address], "invalid or duplicate HSP address")
        declared[item.address] = true
        assert(item.address >= 0x100 or system_types[item.address] == item.type,
            "invalid HSP system address or type")
        assert(not item.report or type(options.schedule) == "function",
            "HSP report-enabled variables require a schedule callback")
        local initial = item.initial
        if initial == nil then initial = item.type == "STR" and "" or 0 end
        -- 系统地址 0x0002、0x0003 强制只读；0x0010~0x00FF 由库预登记，这里跳过
        if item.address ~= 0 and (item.address < 0x10 or item.address >= 0x100) then
            register(item.address, item.type, initial,
                item.address == 2 or item.address == 3 or item.readonly or item.readOnly, item.report)
        end
    end
    return self
end

--[[
@api screen:destroy()

@summary 关闭实例

@return 无

@usage
-- 关闭后feed/set/touch等收发全部失效，接收缓冲与待上报队列一并清空
-- 应用自己负责解除UART监听
screen:destroy()
]]
function Screen:destroy()
    self.closed = true
    self.buffer, self.pending = "", {}
end

--[[
@api exhsp.version()

@summary 查询本库版本号

@return string
版本号，格式y.y.y；

@usage
-- 取出版本号"1.0.0"
local version = exhsp.version()
]]
function HSP.version()
    return "1.0.0"
end

-- exhsp.new 是 exhsp.create 的别名
HSP.new = HSP.create

return HSP
