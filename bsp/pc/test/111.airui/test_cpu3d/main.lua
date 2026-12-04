PROJECT = "airui_cpu3d_equipment"
VERSION = "1.0.0"

local function show_equipment()
    local width, height = 1024, 600
    local pitch, yaw = -25, 34
    assert(airui.init(width, height, airui.COLOR_FORMAT_RGB565))
    local viewer = assert(airui.container({
        x = 0, y = 0, w = width, h = height,
        color = 0xe8eff6, scrollable = false,
    }))

    airui.label({
        parent = viewer, x = 36, y = 29, w = 400, h = 30,
        text = "Equipment model", color = 0x192739,
    })
    local model = assert(airui.cpu3d({
        parent = viewer,
        x = 136, y = 12, w = 752, h = 576,
        model = require("equipment_mesh"),
        pitch = pitch, yaw = yaw, zoom = 100, draggable = true,
    }))
    airui.label({
        parent = viewer, x = 36, y = 552, w = 380, h = 24,
        text = "Hold the left mouse button and drag to rotate", color = 0x3f5267,
    })
    airui.button({
        parent = viewer, x = 868, y = 540, w = 120, h = 36,
        text = "Reset view",
        on_click = function()
            model:set_rotation(pitch, yaw)
        end,
    })
    log.info("cpu3d", "equipment ready", width, height)
end

sys.taskInit(show_equipment)
sys.run()
