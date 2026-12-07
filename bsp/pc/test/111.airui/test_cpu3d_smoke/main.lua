PROJECT = "airui_cpu3d_smoke"
VERSION = "1.0.0"

local function test_cpu3d()
    assert(type(airui.cpu3d) == "function")
    assert(airui.pseudo3d == nil, "obsolete Lua name must be absent")
    assert(not pcall(airui.cpu3d, {}), "requires initialized AirUI")
    assert(airui.init(320, 240, airui.COLOR_FORMAT_RGB565))
    assert(not pcall(airui.cpu3d, {model = "unknown"}))
    assert(not pcall(airui.cpu3d, {zoom = 24}))
    assert(not pcall(airui.cpu3d, {w = 0}))

    local parent = assert(airui.container({x = 12, y = 10, w = 290, h = 220, scrollable = false}))
    local cube = assert(airui.cpu3d({parent = parent, x = 4, y = 10, w = 130, h = 180}))
    local pyramid = assert(airui.cpu3d({
        parent = parent, model = "pyramid", wireframe = true, x = 145, y = 30, w = 130, h = 150,
    }))
    cube:set_zoom(200)
    assert(cube:get_zoom() == 200)
    assert(not pcall(cube.set_zoom, cube, 201))
    assert(not pcall(cube.set_rotation, cube, 20.5, 0))
    local mesh = {
        vertices = {{-220,-175,0}, {220,-175,0}, {0,180,-40}},
        triangles = {{1,3,2,0xe18f55}},
    }
    assert(not pcall(airui.cpu3d, {
        model = {vertices = mesh.vertices, triangles = {{1,3,4}}},
    }), "invalid triangle index")
    assert(not pcall(airui.cpu3d, {
        model = {vertices = {{-220,0,0}, {0,0,0}, {445,1,0}}, triangles = {{1,2,3}}},
    }), "outside model radius")
    assert(not pcall(airui.cpu3d, {
        model = {vertices = mesh.vertices, triangles = {{1,3,2,0xffffff,"invalid"}}},
    }), "invalid face material")
    assert(not pcall(airui.cpu3d, {
        model = {vertices = mesh.vertices, triangles = mesh.triangles, shadow_y = 0},
    }), "missing shadow receiver")
    local custom = assert(airui.cpu3d({parent = parent, x = 6, y = 130, model = mesh, draggable = true}))
    custom:set_rotation(-20, 45)
    cube:set_zoom(100)
    pyramid:set_zoom(25)
    sys.wait(80)
    for angle = 0, 360, 15 do
        cube:set_rotation(30, angle)
        pyramid:set_rotation(15, -angle)
        if angle == 180 then
            cube:set_wireframe(true)
            pyramid:set_wireframe(false)
            pyramid:set_zoom(100)
        end
        sys.wait(40)
    end
    cube:set_hidden(true)
    sys.wait(60)
    cube:set_hidden(false)
    sys.wait(60)
    cube:destroy()
    assert(cube:is_destroyed())
    assert(not pcall(cube.set_rotation, cube, 0, 0))
    assert(not pyramid:is_destroyed())
    parent:destroy()
    assert(pyramid:is_destroyed() and custom:is_destroyed())
    airui.deinit()
end

sys.taskInit(function()
    local ok, err = pcall(test_cpu3d)
    if not ok then
        log.error("cpu3d", err)
        os.exit(1)
    end
    log.info("cpu3d", "smoke PASS")
    os.exit(0)
end)

sys.run()
