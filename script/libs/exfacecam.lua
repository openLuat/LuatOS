--[[
@module exfacecam
@summary AirCAMERA_1034摄像头人脸识别模组扩展库
@version 1.1
@date    2026.11.19
@author  王城钧
@usage
    exfacecam 扩展库用于 AirCAMERA_1034 摄像头人脸识别模组通信管理，通过 UART 串口（115200/8N1）与模组交互，同时支持 USB 摄像头初始化，实现人脸录入、验证、用户管理等功能。

    注意：exfacecam.lua 适用的产品范围
        Air1601系列、Air1602系列：支持 USB 摄像头 + AirCAMERA_1034 摄像头人脸识别模组

    使用 exfacecam 库的基本流程
    1、初始化：初始化USB摄像头与人脸模组，打开UART并按需初始化摄像头
    2、人脸录入：录入用户人脸（阻塞，需在task中调用）
    3、人脸验证：比对当前人脸与已录入用户（阻塞，需在task中调用）
    4、用户管理：查询/删除/清空已注册用户
    5、关闭：关闭人脸模组UART与摄像头
]]

-- 版本更新说明
-- 202611190001: 修正8N1参数顺序；校验残帧/返回长度；串行指令与取消、迟到回应隔离。
-- 失败除MR_*外可返回字符串：timeout/cancelled/result_pending/invalid_reply等。
-- 版本号：202607301800
-- 1、更新时间：2026-07-30 18:00
-- 2、更新内容
--    初始版本发布，从 excamera 库拆分独立，提供 open/close/register/verify/list/query/delete/clear/status/reset/get_version/version 接口
--    新增：error code 常量导出

local TAG = "exfacecam"

-- 协议常量
local MID_REPLY       = 0x00
local MID_NOTE        = 0x01
local MID_GETSTATUS   = 0x11
local MID_VERIFY      = 0x12
local MID_ENROLL_SINGLE = 0x1D
local MID_DELUSER     = 0x20
local MID_DELALL      = 0x21
local MID_GETUSERINFO = 0x22
local MID_GETALLUSERID = 0x24
local MID_GETVERSION  = 0x30
local MID_RESET       = 0x10

local NID_READY       = 0x00
local NID_FACE_STATE  = 0x01
local NID_OTA_DONE    = 0x03
local FACE_DIR_MIDDLE = 0x01

-- 内部状态 
local uart_id = nil
local rx_buf = ""
local note_cb = nil
local late_cb = nil
local active = nil
local request_seq = 0
local open_seq = 0
-- The wire protocol has no request ID. A timed-out/cancelled command must not
-- be sent again until its late reply or a module READY has been received.
-- Keep these entries across close/open: reopening UART does not reset hardware.
local unresolved = {}
local MAX_PAYLOAD = 1024 -- user list: at most 1 + 255 * 2 bytes, plus reply header

local cam_inited = false
local cam_id = nil
local cam_param_backup = nil

--  内部: 构建协议帧 
local function build_frame(mid, data)
    data = data or ""
    local sz = #data
    local f = string.char(0xEF, 0xAA, mid, sz >> 8, sz & 0xFF) .. data
    local cs = 0
    for i = 3, #f do cs = cs ~ f:byte(i) end
    return f .. string.char(cs)
end

-- 内部: 解析收到的协议帧 
local function parse_frames(s)
    rx_buf = rx_buf .. (s or "")
    while #rx_buf >= 2 do
        local pos = rx_buf:find("\xEF\xAA", 1, true)
        if not pos then
            rx_buf = rx_buf:sub(-1) == "\xEF" and "\xEF" or ""
            return
        end
        if pos > 1 then rx_buf = rx_buf:sub(pos) end
        if #rx_buf < 6 then return end
        local size = (rx_buf:byte(4) << 8) | rx_buf:byte(5)
        if size > MAX_PAYLOAD then
            rx_buf = rx_buf:sub(2)
            goto continue
        end
        local total = 6 + size
        if #rx_buf < total then return end
        local frame = rx_buf:sub(3, total)

        -- XOR 校验
        local cs = 0
        for i = 1, #frame - 1 do cs = cs ~ frame:byte(i) end
        if cs ~= frame:byte(#frame) then
            log.warn(TAG, "cs err")
            rx_buf = rx_buf:sub(2)
        else
            rx_buf = rx_buf:sub(total + 1)
            local mid = frame:byte(1)
            local d = size > 0 and frame:sub(4, 3 + size) or ""
            if mid == MID_REPLY and #d >= 2 then
                local cmd, result, payload = d:byte(1), d:byte(2), d:sub(3)
                local pending = unresolved[uart_id]
                if pending and pending[cmd] then
                    pending[cmd].settled = true
                    pending[cmd] = nil
                    if late_cb then pcall(late_cb, cmd, result, payload) end
                elseif active and active.mid == cmd and not active.error and not active.reply then
                    active.reply = {r = result, d = payload}
                    sys.publish(active.event)
                end
            elseif mid == MID_NOTE and #d >= 1 then
                local nid = d:byte(1)
                if nid == NID_READY then
                    for _, req in pairs(unresolved[uart_id] or {}) do req.settled = true end
                    unresolved[uart_id] = nil
                    if active and not active.reply then
                        active.settled = true
                        active.error = "module_restarted"
                        sys.publish(active.event)
                    end
                    log.info(TAG, "ready")
                elseif nid == NID_FACE_STATE and note_cb and #d >= 17 then
                    -- Data 区 int16_t 为 Little-Endian
                    local function s16(v) return v > 32767 and v - 65536 or v end
                    local function i16(i) return s16(d:byte(i) | (d:byte(i + 1) << 8)) end
                    pcall(note_cb, i16(2), i16(4), i16(6), i16(8), i16(10), i16(12), i16(14), i16(16))
                elseif nid == NID_OTA_DONE then
                    log.info(TAG, "ota done")
                end
            end
        end
        ::continue::
    end
end

-- 内部: 发送指令并等待回复
local function send_cmd(mid, data, timeout, on_state)
    if not uart_id then return false, "not_open" end
    if active then return false, "busy" end
    if unresolved[uart_id] and unresolved[uart_id][mid] then
        return false, "result_pending"
    end
    timeout = timeout or 5000
    request_seq = request_seq + 1
    local req = {mid = mid, port = uart_id, event = "FF_REQUEST_" .. request_seq}
    active, note_cb = req, on_state
    local frame = build_frame(mid, data)
    local wrote, count = pcall(uart.write, uart_id, frame)
    if not wrote or count ~= #frame then
        req.error = "write_failed"
    elseif not req.reply and not req.error then
        sys.waitUntil(req.event, timeout)
    end
    local was_active = active == req
    if was_active then active, note_cb = nil, nil end
    if req.reply then return true, req.reply.r, req.reply.d end
    local reason = req.error or "timeout"
    if was_active then rx_buf = "" end
    if not req.settled and reason ~= "module_restarted" and (not wrote or count ~= 0) then
        unresolved[req.port] = unresolved[req.port] or {}
        unresolved[req.port][mid] = req
    end
    return false, reason
end

-- 错误码常量
local EXFACECAM_VERSION = "202611190001"

local exfacecam = {}

exfacecam.MR_SUCCESS            = 0
exfacecam.MR_REJECTED           = 1
exfacecam.MR_ABORTED            = 2
exfacecam.MR_FAILED4_CAMERA     = 4
exfacecam.MR_FAILED4_UNKNOWNREASON = 5
exfacecam.MR_FAILED4_INVALIDPARAM   = 6
exfacecam.MR_FAILED4_NOMEMORY       = 7
exfacecam.MR_FAILED4_UNKNOWNUSER    = 8
exfacecam.MR_FAILED4_MAXUSER        = 9
exfacecam.MR_FAILED4_FACEENROLLED   = 10
exfacecam.MR_FAILED4_LIVENESSCHECK  = 12
exfacecam.MR_FAILED4_TIMEOUT        = 13
exfacecam.MR_FAILED4_AUTHORIZATION  = 14

-- Cancel only the local wait; no reset/delete command is sent to the module.
-- A command already sent may still finish, and is quarantined until its reply.
function exfacecam.cancel()
    if not active or active.reply or active.error then return false end
    active.error = "cancelled"
    unresolved[active.port] = unresolved[active.port] or {}
    unresolved[active.port][active.mid] = active
    note_cb = nil
    sys.publish(active.event)
    return true
end

-- Returns the UART ID, or nil. Opening an already owned UART is rejected.
function exfacecam.is_open()
    return uart_id
end

--[[
打开人脸模组和摄像头
@param param table 配置表
  face_uart (number, 必选) 人脸模组 UART 编号
  face_rst  (number, 可选) 人脸模组复位 GPIO
  id        (number, 可选) camera.USB / camera.DVP
  sensor_width  (number) 摄像头像素宽度
  sensor_height (number) 摄像头像素高度
  usb_port  (number) USB 端口号
@return boolean 初始化结果
]]
function exfacecam.open(param)
    if type(param) ~= "table" or type(param.face_uart) ~= "number" then
        log.error(TAG, "face_uart required")
        return false, "invalid_parameter"
    end
    if uart_id then return false, "already_open" end
    open_seq = open_seq + 1
    local generation, port = open_seq, param.face_uart
    uart_id, rx_buf = port, ""
    late_cb = type(param.on_late) == "function" and param.on_late or nil

    -- 复位人脸模组
    if param.face_rst then
        gpio.setup(param.face_rst, 0)
        sys.wait(100)
        if generation ~= open_seq then return false, "cancelled" end
        gpio.setup(param.face_rst, 1)
        sys.wait(500)
        if generation ~= open_seq then return false, "cancelled" end
    end

    -- 打开 UART
    -- uart.setup(id, baud, data_bits, stop_bits, parity)
    if uart.setup(uart_id, 115200, 8, uart.STOP_1, uart.PAR_NONE) ~= 0 then
        uart_id, late_cb = nil, nil
        return false, "uart_setup_failed"
    end
    log.info(TAG, "uart" .. uart_id .. " @115200 8N1")

    -- 事件驱动接收
    local function uart_recv_cb(_, len)
        if generation ~= open_seq or uart_id ~= port then return end
        local data = nil
        if type(len) == "number" and len > 0 then
            data = uart.read(port, len)
        elseif type(len) == "string" then
            data = len
        end
        if data and #data > 0 then
            parse_frames(data)
        end
    end
    uart.on(uart_id, "recv", uart_recv_cb)
    sys.wait(300)
    if generation ~= open_seq then return false, "cancelled" end

    -- 探测模组
    log.info(TAG, "probing...")
    local ok, result = send_cmd(MID_GETSTATUS, nil, 9000)
    if generation ~= open_seq then return false, "cancelled" end
    if not (ok and result == exfacecam.MR_SUCCESS) and result ~= "module_restarted" then
        exfacecam.close()
        return false, result
    end
    log.info(TAG, "face module online")

    -- 初始化 USB 摄像头（可选）
    if camera and param.id == camera.USB then
        if camera.init(param) then
            cam_inited = true
            cam_id = param.id
            cam_param_backup = param
            log.info(TAG, "camera init ok")
        else
            log.warn(TAG, "camera init fail, face only")
        end
    end

    return true
end

--[[
关闭人脸模组和摄像头
]]
function exfacecam.close()
    exfacecam.cancel()
    open_seq = open_seq + 1
    active, note_cb, late_cb = nil, nil, nil
    if uart_id then
        uart.on(uart_id, "recv", nil)
        uart.close(uart_id)
        uart_id = nil
        rx_buf = ""
    end
    if cam_inited and cam_id then
        pcall(camera.close, cam_id)
        cam_inited = false
        cam_id = nil
        cam_param_backup = nil
    end
    log.info(TAG, "closed")
end

--[[
录入人脸（单帧）
@param opt table {name, admin, timeout, on_state}
  name    (string, 必选) 用户姓名，最长 32 字节
  admin   (boolean/number, 可选) true/1=管理员，false/0=普通用户，默认普通用户
  timeout (number, 可选) 录入超时(秒)，默认 15
  on_state (function, 可选) 回调 function(state, left, top, right, bottom, yaw, pitch, roll)
           state: 0=正常, 1=无人脸, 2=偏上, 3=偏下, 4=偏左, 5=偏右, 6=太远, 7=太近,
                  8=眉毛遮挡, 9=眼睛遮挡, 10=面部遮挡, 11=角度异常
@return boolean 录入结果
@return number 成功返回 user_id，失败返回错误码(exfacecam.MR_*)
]]
function exfacecam.register(opt)
    opt = opt or {}
    if type(opt) ~= "table" then return false, "invalid_parameter" end
    local nm = opt.name or ""
    local seconds = opt.timeout or 15
    if type(nm) ~= "string" or #nm > 32 or nm:find("\0", 1, true) then return false, "invalid_name" end
    if type(seconds) ~= "number" or seconds % 1 ~= 0 or seconds < 1 or seconds > 255 then
        return false, "invalid_timeout"
    end
    local d = string.char((opt.admin == true or opt.admin == 1) and 1 or 0) ..
        nm .. string.rep('\x00', 32 - #nm) ..
        string.char(FACE_DIR_MIDDLE, seconds)
    local ok, r, payload = send_cmd(MID_ENROLL_SINGLE, d, seconds * 1000 + 8000, opt.on_state)
    if ok and r == exfacecam.MR_SUCCESS then
        if #payload >= 2 then return true, (payload:byte(1) << 8) | payload:byte(2) end
        return false, "invalid_reply"
    end
    return false, r
end

--[[
人脸验证
@param opt table {timeout, on_state}
  timeout (number, 可选) 验证超时(秒)，默认 30
  on_state (function, 可选) 回调，同 register
@return boolean 验证结果
@return table/number 成功返回 {user_id, name, admin, unlock_status}，失败返回 error_code
]]
function exfacecam.verify(opt)
    opt = opt or {}
    if type(opt) ~= "table" then return false, "invalid_parameter" end
    local seconds = opt.timeout or 30
    if type(seconds) ~= "number" or seconds % 1 ~= 0 or seconds < 1 or seconds > 255 then
        return false, "invalid_timeout"
    end
    local d = string.char(0, seconds, 0)
    local ok, r, payload = send_cmd(MID_VERIFY, d, seconds * 1000 + 8000, opt.on_state)
    if ok and r == exfacecam.MR_SUCCESS then
        if #payload >= 36 then
            return true, {
                user_id = (payload:byte(1) << 8) | payload:byte(2),
                name = payload:sub(3, 34):match("^[^\0]*") or "",
                admin = payload:byte(35),
                unlock_status = payload:byte(36),
            }
        end
        return false, "invalid_reply"
    end
    return false, r
end

--[[
查询所有已注册用户
@return boolean 查询结果
@return number 用户数量
@return table 用户 ID 数组
]]
function exfacecam.list()
    local ok, r, payload = send_cmd(MID_GETALLUSERID, "\x00", 2000)
    if ok and r == exfacecam.MR_SUCCESS then
        if #payload >= 1 then
            local c = payload:byte(1)
            if #payload < 1 + c * 2 then return false, "invalid_reply" end
            local ids, seen = {}, {}
            for i = 1, c do
                ids[i] = (payload:byte(2 + (i - 1) * 2) << 8) | payload:byte(3 + (i - 1) * 2)
                if seen[ids[i]] then return false, "invalid_reply" end
                seen[ids[i]] = true
            end
            return true, c, ids
        end
        return false, "invalid_reply"
    end
    return false, r
end

--[[
查询指定用户信息
@param uid number 用户 ID
@return boolean 查询结果
@return table {name, admin}
]]
function exfacecam.query(uid)
    if type(uid) ~= "number" or uid % 1 ~= 0 or uid < 0 or uid > 65535 then return false, "invalid_id" end
    local ok, r, payload = send_cmd(MID_GETUSERINFO, string.char((uid >> 8) & 0xFF, uid & 0xFF), 2000)
    if ok and r == exfacecam.MR_SUCCESS then
        if #payload >= 35 and ((payload:byte(1) << 8) | payload:byte(2)) == uid then
            return true, {
                name = payload:sub(3, 34):match("^[^\0]*") or "",
                admin = payload:byte(35),
            }
        end
        return false, "invalid_reply"
    end
    return false, r
end

--[[
删除指定用户
@param uid number 用户 ID
@return boolean 删除结果
]]
function exfacecam.delete(uid)
    if type(uid) ~= "number" or uid % 1 ~= 0 or uid < 0 or uid > 65535 then return false, "invalid_id" end
    local ok, r = send_cmd(MID_DELUSER, string.char((uid >> 8) & 0xFF, uid & 0xFF, 0), 3000)
    return ok and r == exfacecam.MR_SUCCESS, r
end

--[[
删除所有已注册用户
@return boolean 删除结果
]]
function exfacecam.clear()
    local ok, r = send_cmd(MID_DELALL, "\x00", 5000)
    return ok and r == exfacecam.MR_SUCCESS, r
end

--[[
复位人脸模组
@return boolean 复位结果
]]
function exfacecam.reset()
    local ok, r = send_cmd(MID_RESET, nil, 1000)
    return ok and r == exfacecam.MR_SUCCESS, r
end

--[[
获取模组固件版本
@return boolean 查询结果
@return string 固件版本
]]
function exfacecam.get_version()
    local ok, r, payload = send_cmd(MID_GETVERSION, nil, 2000)
    if ok and r == exfacecam.MR_SUCCESS then
        if #payload > 0 then return true, payload end
        return false, "invalid_reply"
    end
    return false, r
end

--[[
获取库版本号
@return string 年月日时分，例如： "202606300102"
]]
function exfacecam.version()
    return EXFACECAM_VERSION
end

return exfacecam
