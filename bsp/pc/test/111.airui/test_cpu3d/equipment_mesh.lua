local mesh = {vertices = {}, triangles = {}, shadow_y = -109}

local function vertex(x, y, z)
    local points = mesh.vertices
    points[#points + 1] = {math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5)}
    return #points
end

local function triangle(a, b, c, color)
    if a ~= b and b ~= c and c ~= a then
        local faces = mesh.triangles
        if type(color) == "table" then
            faces[#faces + 1] = {a, b, c, color[1], color[2]}
        else
            faces[#faces + 1] = {a, b, c, color, "matte"}
        end
    end
end

local function quad(a, b, c, d, color)
    triangle(a, b, c, color)
    triangle(a, c, d, color)
end

local function box(x1, y1, z1, x2, y2, z2, color, rim)
    local a, b = vertex(x1, y1, z1), vertex(x2, y1, z1)
    local c, d = vertex(x2, y2, z1), vertex(x1, y2, z1)
    local e, f = vertex(x1, y1, z2), vertex(x2, y1, z2)
    local g, h = vertex(x2, y2, z2), vertex(x1, y2, z2)
    quad(a, d, c, b, rim or color)
    quad(e, f, g, h, rim or color)
    quad(a, e, h, d, rim or color)
    quad(b, c, g, f, rim or color)
    quad(a, b, f, e, color)
    quad(d, h, g, c, color)
end

-- Counter-clockwise profile in the XY plane, extruded through Z.
local function housing(profile, z1, z2, panel, edge)
    local near, far = {}, {}
    for i, p in ipairs(profile) do
        near[i] = vertex(p[1], p[2], z1)
        far[i] = vertex(p[1], p[2], z2)
    end
    for i = 2, #profile - 1 do
        triangle(near[1], near[i + 1], near[i], panel)
        triangle(far[1], far[i], far[i + 1], panel)
    end
    for i = 1, #profile do
        local next_i = i % #profile + 1
        quad(near[i], near[next_i], far[next_i], far[i], edge)
    end
end

-- Each profile row is {distance along axis, radius, color of the next band}.
-- Reversing along the axis lets the same profile form an inside wall.
local function lathe(axis, u_center, v_center, sides, profile)
    local previous
    for i, ring in ipairs(profile) do
        local current = {}
        local samples = ring[2] == 0 and 1 or sides
        for j = 1, samples do
            local angle = (j - 1) * 2 * math.pi / sides
            local u = u_center + ring[2] * math.cos(angle)
            local v = v_center + ring[2] * math.sin(angle)
            if axis == "x" then
                current[j] = vertex(ring[1], u, v)
            elseif axis == "y" then
                current[j] = vertex(v, ring[1], u)
            else
                current[j] = vertex(u, v, ring[1])
            end
        end
        if previous then
            for j = 1, sides do
                local next_j = j % sides + 1
                quad(previous[j] or previous[1], previous[next_j] or previous[1],
                     current[next_j] or current[1], current[j] or current[1], profile[i - 1][3])
            end
        end
        previous = current
    end
end

-- A quarter bend in the YZ plane. It joins the vertical riser and feed line.
local function bend(x, y, z, bend_radius, tube_radius, color)
    local previous
    local sides, segments = 8, 4
    for i = 0, segments do
        local theta = (1 - i / segments) * math.pi / 2
        local s, c = math.sin(theta), math.cos(theta)
        local ring = {}
        for j = 1, sides do
            local phi = (j - 1) * 2 * math.pi / sides
            local r = bend_radius + tube_radius * math.sin(phi)
            ring[j] = vertex(x + tube_radius * math.cos(phi), y + r * c, z - r * s)
        end
        if previous then
            for j = 1, sides do
                local next_j = j % sides + 1
                quad(previous[j], previous[next_j], ring[next_j], ring[j], color)
            end
        end
        previous = ring
    end
end

local steel = {0xc4d1e3, "metal"}
local steel_edge = {0x7f95b0, "metal"}
local silver = {0xd6e3f5, "metal"}
local blue_steel = {0x9ab1ce, "metal"}
local charcoal, dark_edge = 0x283645, 0x45566d
local green = {0x29b46c, "plastic"}
local green_dark = {0x18794e, "plastic"}
local green_light = {0x54cf8f, "plastic"}

-- Steel mounting plate with a dark lower lip.
box(-380, -122, -167, 380, -109, 167, steel, steel_edge)
box(-378, -133, -165, 378, -122, 165, 0x41677e, 0x35586e)

-- Rear upright panels, supports and the front formed enclosure.
box(-263, -108, -10, -235, 170, 140, silver, steel_edge)
box(-235, -107, 18, -205, 124, 127, steel, 0xaabed7)
box(194, -108, -4, 270, 98, 139, silver, blue_steel)
box(167, -108, 23, 194, 28, 124, steel, steel_edge)
box(-279, -108, -31, 242, -70, 84, 0x5b728e, charcoal)
housing({
    {-322, -108}, {251, -108}, {251, 25}, {228, 47},
    {-290, 47}, {-311, 30}, {-322, 9},
}, -129, -28, charcoal, dark_edge)
box(-309, -107, -122, -292, -77, -25, 0x60758a, dark_edge)
box(238, -107, -122, 253, -71, -31, 0x60758a, dark_edge)
box(-153, -58, -148, -59, 49, -129, steel, blue_steel)
box(-142, 29, -151, -72, 44, -148, 0xe6effe, 0xc1cfe4)

-- Dark motor with a stepped metal drive coupling.
box(-83, -72, 21, -50, 71, 75, dark_edge, charcoal)
box(49, -72, 21, 73, 71, 75, dark_edge, charcoal)
lathe("x", 107, 48, 12, {
    {-121,0,steel}, {-121,15,blue_steel}, {-82,15,steel},
    {-82,31,0x212a39}, {-76,43,0x344156}, {71,43,0x273345},
    {82,36,0x1a2534}, {82,0},
})

local function pump(x)
    lathe("x", 62, -64, 12, {
        {x,0,green_dark}, {x,22,green_dark}, {x+16,30,green}, {x+43,30,green_dark},
        {x+43,42,green_light}, {x+70,42,green_dark}, {x+70,27,green},
        {x+130,27,green}, {x+143,22,green_light}, {x+143,15,green_dark},
        {x+123,15,0x195237}, {x+123,0},
    })
    local riser = x + 56
    lathe("y", -57, riser, 8, {{67,0,green_dark},{67,12,green_dark},{85,12,green},{98,10,green},{112,10}})
    bend(riser, 112, -34, 23, 10, green)
    lathe("z", riser, 135, 8, {{-34,10,green},{33,10,green_dark},{33,14,green_dark},
                                 {49,14,green},{49,0}})
end
pump(-284)
pump(-22)

-- Right connector face with two levels of bored metal ports.
box(250, -107, -126, 278, 12, 77, blue_steel, charcoal)
box(276, -106, -118, 281, 14, 70, silver, steel_edge)
for _, port in ipairs({{-27,-67}, {-27,13}, {-76,-67}, {-76,13}}) do
    lathe("x", port[1], port[2], 10, {
        {280,0,steel_edge}, {280,22,steel_edge}, {300,22,blue_steel},
        {300,15,silver}, {352,15,silver}, {360,13,steel},
        {360,8,steel_edge}, {344,8,0x566c86}, {344,0},
    })
end

-- Small mounting fasteners and front indicator.
for _, bolt in ipairs({{-340,-113}, {-340,116}, {339,-116}, {339,116}}) do
    lathe("y", bolt[2], bolt[1], 6, {{-109,7,steel_edge},{-103,7,silver},{-103,0}})
end
lathe("z", -139, -39, 8, {{-153,0,0x76d6b6},{-153,4,0x419d83},{-148,4}})

return mesh
