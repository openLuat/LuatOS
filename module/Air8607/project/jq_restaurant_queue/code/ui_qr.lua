--[[
@module  ui_qr
@summary 取号二维码图案生成（纯 airui.shape 图元，不依赖任何图片资源）
@version 1.0.0
@usage
local items, total = QR.build({ n = 21, module = 4 })
airui.shape({ parent = box, x = 16, y = 16, w = total, h = total, items = items })

== 说明 ==
这不是一个能扫出内容的真二维码，而是"看起来是二维码"的图案：
21x21 模块 + 三个 7x7 定位角 + 固定伪随机种子的数据区 + 中心留白叠 logo。
固定种子保证每次开机图案完全一致（便于拍照、复现、对比）。

接真实取号链接时，两种做法：
  1) 把二维码图片放进 /luadb/，改用 airui.image({ src = "/luadb/qrcode.png" })
  2) 在 PC 侧生成 21x21 的 0/1 矩阵，作为参数传给 M.build({ matrix = ... })
]]

local M = {}

local DEFAULT_SEED = 0x2F6B1

--[[生成二维码图元
@param table|nil cfg { n=21, module=4, fg=0x0B1220, bg=0xFFFFFF, seed=.., logo=true }
@return table items 可直接交给 shape:set_items
@return number total 图案边长（像素）
]]
function M.build(cfg)
    cfg = cfg or {}
    local n   = cfg.n or 21
    local m   = cfg.module or 4                 -- 每个模块的像素边长
    local fg  = cfg.fg or 0x0B1220
    local bg  = cfg.bg or 0xFFFFFF
    local seed = cfg.seed or DEFAULT_SEED
    local total = n * m

    -- 白底（二维码必须有不透明白底，否则扫描器识别不出对比度）
    local items = {
        { type = "rect", x = 0, y = 0, w = total, h = total, width = 1,
          color = bg, fill = true, fill_color = bg, fill_opacity = 255 },
    }

    -- 固定种子 LCG：不用 math.random，保证每台机器、每次开机图案一致
    local function bit()
        seed = (seed * 1103515245 + 12345) % 2147483648
        return math.floor(seed / 65536) % 2 == 0
    end

    -- 定位角：7x7 外框 + 3x3 实心块
    local function finder(r, c, r0, c0)
        local rr, cc = r - r0, c - c0
        if rr < 0 or rr > 6 or cc < 0 or cc > 6 then return false end
        if rr == 0 or rr == 6 or cc == 0 or cc == 6 then return true end
        if rr >= 2 and rr <= 4 and cc >= 2 and cc <= 4 then return true end
        return false
    end

    -- 中心 5x5 留白，给 logo 让位
    local lo = math.floor(n / 2) - 2
    local hi = lo + 4

    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local dark
            if r < 7 and c < 7 then
                dark = finder(r, c, 0, 0)
            elseif r < 7 and c >= n - 7 then
                dark = finder(r, c, 0, n - 7)
            elseif r >= n - 7 and c < 7 then
                dark = finder(r, c, n - 7, 0)
            else
                dark = bit()
            end
            if r >= lo and r <= hi and c >= lo and c <= hi then
                dark = false
            end
            if dark then
                items[#items + 1] = {
                    type = "rect", x = c * m, y = r * m, w = m, h = m, width = 1,
                    color = fg, fill = true, fill_color = fg, fill_opacity = 255,
                }
            end
        end
    end

    return items, total
end

return M
