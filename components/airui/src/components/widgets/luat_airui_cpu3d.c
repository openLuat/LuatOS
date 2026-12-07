/**
 * @file luat_airui_cpu3d.c
 * @summary 以 LVGL 二维图元绘制透视低多边形
 */

#include "luat_conf_bsp.h"

#if defined(LUAT_USE_AIRUI_CPU3D) && LUAT_USE_AIRUI_CPU3D

#include "luat_airui_component.h"
#include "lauxlib.h"
#include "luat_malloc.h"
#include "lvgl9/src/draw/lv_draw_buf.h"
#include "lvgl9/src/draw/lv_draw_image.h"
#include "lvgl9/src/draw/lv_draw_line.h"
#include "lvgl9/src/draw/lv_draw_triangle.h"
#include "lvgl9/src/misc/cache/instance/lv_image_cache.h"
#include "lvgl9/src/misc/lv_math.h"
#include <math.h>
#include <string.h>

#define CPU3D_MAX_VERTICES 8
#define CPU3D_MIN_ZOOM 25
#define CPU3D_MAX_ZOOM 200
#define CPU3D_PINCH_MIN_DISTANCE 8
#define CPU3D_MAX_SPAN 4096

#define CPU3D_CAMERA_Z 1024
#define CPU3D_MESH_MAX_SPAN 768

typedef struct {
    int16_t x, y, z;
} cpu3d_vec_t;

typedef struct {
    int32_t sx, cx, sy, cy;
} cpu3d_rotation_t;

typedef struct cpu3d_custom_mesh cpu3d_custom_mesh_t;

typedef struct {
    uint8_t count;
    uint8_t v[4];
    cpu3d_vec_t normal; /* Outward unit normal, scaled by 256. */
} cpu3d_face_t;

typedef struct {
    const cpu3d_vec_t *vertices;
    const cpu3d_face_t *faces;
    uint8_t vertex_count, face_count;
} cpu3d_mesh_t;

typedef struct {
    const cpu3d_mesh_t *mesh;
    cpu3d_custom_mesh_t *custom_mesh;
    lv_color_t color;
    lv_point_t drag_start;
    lv_point_t point[2];
    lv_indev_t *pointer[2];
    int16_t drag_pitch, drag_yaw;
    uint32_t pinch_distance;
    uint8_t pinch_start_zoom;
    bool draggable;
    bool pinch_zoom;
    uint16_t pitch, yaw;
    uint8_t zoom;
    bool wireframe;
} cpu3d_data_t;

#define MESH_MAX_VERTICES 1024
#define MESH_MAX_TRIANGLES 2048
#define MESH_MAX_PARTS 16
#define MESH_TEXTURE_MAX_SPAN 256
#define MESH_RADIUS 445
#define MESH_STRIP_ROWS 16
#define MESH_DEPTH_SCALE (1 << 24)
#define MESH_DEPTH_FRAC 64
#define MESH_SHADOW_WIDTH 128
#define MESH_SHADOW_HEIGHT 64
#define MESH_SHADOW_SUBPIXELS 4

/* Model-space key light, also used to project occluders onto the base. */
static const cpu3d_vec_t mesh_key_light = {-86, 223, -91};

typedef enum {
    MESH_MATERIAL_LEGACY,
    MESH_MATERIAL_MATTE,
    MESH_MATERIAL_PLASTIC,
    MESH_MATERIAL_METAL,
} mesh_material_t;

typedef struct {
    int16_t y, x_min, x_max, z_min, z_max;
} mesh_shadow_plane_t;

typedef struct {
    int64_t a, dx, dy;
} mesh_varying_t;

typedef struct {
    uint16_t index[3];
    cpu3d_vec_t normal;
    lv_color_t color;
    uint8_t material;
    bool receives_shadow;
    bool textured;
    uint8_t part;
} mesh_face_t;

typedef struct {
    int16_t x, y;
    uint16_t depth;
} mesh_point_t;

typedef struct {
    int16_t x_min, x_max, y_min, y_max;
    int32_t depth_dx, depth_dy;
    uint16_t color;
} mesh_raster_face_t;

typedef struct {
    uint16_t u, v;
} mesh_uv_t;

typedef struct {
    uint16_t first, last;
    cpu3d_vec_t offset;
    bool hidden;
} mesh_part_t;

struct cpu3d_custom_mesh {
    lv_draw_buf_t *image;
    cpu3d_vec_t *vertices;
    mesh_face_t *faces;
    mesh_point_t *projected;
    mesh_raster_face_t *raster_faces;
    uint16_t *depth;
    uint8_t *shadow_mask;
    uint8_t *texture;
    mesh_uv_t *uv;
    uint16_t tex_width, tex_height;
    uint8_t render_divisor;
    mesh_shadow_plane_t shadow_plane;
    mesh_part_t *parts;
    uint16_t vertex_count, face_count;
    uint8_t part_count;
    uint16_t width, height; /* Logical raster dimensions, before trimming. */
    lv_area_t render_area;
    bool tight_bounds;
    bool has_render_area;
    bool dirty;
};

/* Built-in convex models. */
static const cpu3d_vec_t cube_vertices[] = {
    {-256, -256, -256}, {256, -256, -256}, {256, 256, -256}, {-256, 256, -256},
    {-256, -256, 256},  {256, -256, 256},  {256, 256, 256},  {-256, 256, 256},
};
static const cpu3d_face_t cube_faces[] = {
    {4, {0, 3, 2, 1}, {0, 0, -256}}, {4, {4, 5, 6, 7}, {0, 0, 256}},
    {4, {0, 4, 7, 3}, {-256, 0, 0}}, {4, {1, 2, 6, 5}, {256, 0, 0}},
    {4, {0, 1, 5, 4}, {0, -256, 0}}, {4, {3, 7, 6, 2}, {0, 256, 0}},
};
static const cpu3d_vec_t pyramid_vertices[] = {
    {-256, -176, -256}, {256, -176, -256}, {256, -176, 256}, {-256, -176, 256},
    {0, 320, 0},
};
static const cpu3d_face_t pyramid_faces[] = {
    {4, {0, 1, 2, 3}, {0, -256, 0}},
    {3, {0, 4, 1}, {0, 117, -227}}, {3, {1, 4, 2}, {227, 117, 0}},
    {3, {2, 4, 3}, {0, 117, 227}},  {3, {3, 4, 0}, {-227, 117, 0}},
};
static const cpu3d_mesh_t cube = {
    cube_vertices, cube_faces, sizeof(cube_vertices) / sizeof(cube_vertices[0]),
    sizeof(cube_faces) / sizeof(cube_faces[0]),
};
static const cpu3d_mesh_t pyramid = {
    pyramid_vertices, pyramid_faces, sizeof(pyramid_vertices) / sizeof(pyramid_vertices[0]),
    sizeof(pyramid_faces) / sizeof(pyramid_faces[0]),
};

static cpu3d_data_t *cpu3d_data(lv_obj_t *obj)
{
    airui_component_meta_t *meta = airui_component_meta_get(obj);
    return meta != NULL ? meta->user_data : NULL;
}

static uint16_t cpu3d_angle(int32_t degrees)
{
    degrees %= 360;
    return (uint16_t)(degrees < 0 ? degrees + 360 : degrees);
}

static int32_t cpu3d_div_round(int32_t value, int32_t divisor)
{
    return (value + (value < 0 ? -divisor / 2 : divisor / 2)) / divisor;
}

static cpu3d_vec_t cpu3d_rotate(cpu3d_vec_t p, const cpu3d_rotation_t *r)
{
    /* Yaw around +Y, then pitch around +X; the camera looks towards +Z. */
    int32_t x = cpu3d_div_round(p.x * r->cy + p.z * r->sy, LV_TRIGO_SIN_MAX);
    int32_t z = cpu3d_div_round(p.z * r->cy - p.x * r->sy, LV_TRIGO_SIN_MAX);
    cpu3d_vec_t out = {
        (int16_t)x,
        (int16_t)cpu3d_div_round(p.y * r->cx - z * r->sx, LV_TRIGO_SIN_MAX),
        (int16_t)cpu3d_div_round(p.y * r->sx + z * r->cx, LV_TRIGO_SIN_MAX),
    };
    return out;
}

static lv_color_t cpu3d_shade(lv_color_t color, cpu3d_vec_t normal)
{
    int32_t diffuse = -128 * normal.x + 128 * normal.y - 181 * normal.z;
    int32_t light = 105 + LV_MIN(65536, LV_MAX(0, diffuse)) * 150 / 65536;
    return lv_color_make(color.red * light / 255, color.green * light / 255,
                         color.blue * light / 255);
}

static int32_t cpu3d_winding(lv_point_t a, lv_point_t b, lv_point_t c)
{
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
}

static void cpu3d_draw_wire(lv_layer_t *layer, const cpu3d_data_t *data,
                               const lv_point_t *points)
{
    uint8_t drawn[CPU3D_MAX_VERTICES] = {0};
    lv_draw_line_dsc_t line;
    lv_draw_line_dsc_init(&line);
    line.color = data->color;
    line.width = 1;
    for (uint8_t i = 0; i < data->mesh->face_count; i++) {
        const cpu3d_face_t *face = &data->mesh->faces[i];
        for (uint8_t j = 0; j < face->count; j++) {
            uint8_t a = face->v[j];
            uint8_t b = face->v[(j + 1) % face->count];
            uint8_t lo = LV_MIN(a, b);
            uint8_t bit = (uint8_t)(1u << LV_MAX(a, b));
            if ((drawn[lo] & bit) != 0) {
                continue;
            }
            drawn[lo] |= bit;
            if (points[a].x == points[b].x && points[a].y == points[b].y) {
                continue;
            }
            line.p1 = lv_point_to_precise(&points[a]);
            line.p2 = lv_point_to_precise(&points[b]);
            lv_draw_line(layer, &line);
        }
    }
}

static void cpu3d_fill_triangle(lv_layer_t *layer, lv_draw_triangle_dsc_t *triangle,
                                   lv_point_t a, lv_point_t b, lv_point_t c)
{
    triangle->p[0] = lv_point_to_precise(&a);
    triangle->p[1] = lv_point_to_precise(&b);
    triangle->p[2] = lv_point_to_precise(&c);
    lv_draw_triangle(layer, triangle);
}

static void cpu3d_fill_diagonal(lv_layer_t *layer, lv_color_t color,
                                   lv_point_t a, lv_point_t c, int32_t min_winding)
{
    int32_t dx = c.x - a.x;
    int32_t dy = c.y - a.y;
    int32_t span = LV_MAX(LV_ABS(dx), LV_ABS(dy));
    if (span <= 4 || min_winding <= 3 * span) {
        return;
    }
    /* LVGL antialiases both halves independently; underpaint the shared edge
     * so the background cannot show through. Inset the ends at the silhouette. */
    int32_t ix = cpu3d_div_round(2 * dx, span);
    int32_t iy = cpu3d_div_round(2 * dy, span);
    lv_point_t p1 = {a.x + ix, a.y + iy};
    lv_point_t p2 = {c.x - ix, c.y - iy};
    lv_draw_line_dsc_t line;
    lv_draw_line_dsc_init(&line);
    line.width = 2;
    line.color = color;
    line.p1 = lv_point_to_precise(&p1);
    line.p2 = lv_point_to_precise(&p2);
    lv_draw_line(layer, &line);
}

static void cpu3d_draw_solid(lv_layer_t *layer, const cpu3d_data_t *data,
                                const cpu3d_rotation_t *r, const lv_point_t *points)
{
    lv_draw_triangle_dsc_t triangle;
    lv_draw_triangle_dsc_init(&triangle);
    /* The built-ins are convex: front faces do not overlap except at their edges. */
    for (uint8_t i = 0; i < data->mesh->face_count; i++) {
        const cpu3d_face_t *face = &data->mesh->faces[i];
        lv_point_t a = points[face->v[0]];
        lv_point_t b = points[face->v[1]];
        lv_point_t c = points[face->v[2]];
        lv_point_t d = points[face->v[3]];
        /* Positive winding is front-facing because screen Y points down. */
        int32_t abc = cpu3d_winding(a, b, c);
        int32_t acd = face->count == 4 ? cpu3d_winding(a, c, d) : 0;
        if (abc <= 0 && acd <= 0) {
            continue;
        }
        triangle.color = cpu3d_shade(data->color, cpu3d_rotate(face->normal, r));
        if (abc > 0 && acd > 0) {
            cpu3d_fill_diagonal(layer, triangle.color, a, c, LV_MIN(abc, acd));
        }
        if (abc > 0) {
            cpu3d_fill_triangle(layer, &triangle, a, b, c);
        }
        if (acd > 0) {
            cpu3d_fill_triangle(layer, &triangle, a, c, d);
        }
    }
}

/* Custom mesh loading, lighting and rasterization. */

static lua_Integer mesh_integer(lua_State *L, int array, int index,
                                lua_Integer min, lua_Integer max)
{
    lua_rawgeti(L, array, index);
    int valid;
    lua_Integer value = lua_tointegerx(L, -1, &valid);
    lua_pop(L, 1);
    if (!valid || value < min || value > max) {
        luaL_error(L, "cpu3d: invalid mesh integer at index %d", index);
    }
    return value;
}

static size_t mesh_array(lua_State *L, int table, const char *key, size_t min, size_t max)
{
    lua_pushstring(L, key);
    lua_rawget(L, table);
    if (!lua_istable(L, -1)) {
        luaL_error(L, "cpu3d: mesh.%s must be an array", key);
    }
    size_t size = lua_rawlen(L, -1);
    if (size < min || size > max) {
        luaL_error(L, "cpu3d: mesh.%s has invalid length", key);
    }
    return size;
}

/* RGB565 little-endian texels are copied while the Lua string is rooted. */
static const char *mesh_read_texture(lua_State *L, int idx, uint16_t *width, uint16_t *height)
{
    lua_pushliteral(L, "texture");
    lua_rawget(L, idx);
    if (lua_isnil(L, -1)) {
        lua_pop(L, 1);
        return NULL;
    }
    luaL_checktype(L, -1, LUA_TTABLE);
    int config = lua_gettop(L);
    lua_getfield(L, config, "width");
    lua_getfield(L, config, "height");
    lua_Integer w = luaL_checkinteger(L, -2), h = luaL_checkinteger(L, -1);
    lua_pop(L, 2);
    if (w < 1 || w > MESH_TEXTURE_MAX_SPAN || h < 1 || h > MESH_TEXTURE_MAX_SPAN) {
        luaL_error(L, "cpu3d: texture width and height must be in 1..256");
    }
    lua_getfield(L, config, "rgb565");
    luaL_checktype(L, -1, LUA_TSTRING);
    size_t length;
    const char *pixels = luaL_checklstring(L, -1, &length);
    if (length != (size_t)w * h * 2) {
        luaL_error(L, "cpu3d: incorrect RGB565 texture length");
    }
    *width = (uint16_t)w;
    *height = (uint16_t)h;
    return pixels;
}

static void mesh_read_vertices(lua_State *L, int array, cpu3d_vec_t *vertices, size_t count,
                               mesh_uv_t *uv, uint16_t tex_width, uint16_t tex_height)
{
    for (size_t i = 0; i < count; i++) {
        lua_rawgeti(L, array, i + 1);
        size_t length = lua_istable(L, -1) ? lua_rawlen(L, -1) : 0;
        if (length != 3 && (length != 5 || !uv)) {
            luaL_error(L, "cpu3d: expected {x,y,z} or {x,y,z,u,v} with a texture");
        }
        int row = lua_gettop(L);
        int x = (int)mesh_integer(L, row, 1, -MESH_RADIUS, MESH_RADIUS);
        int y = (int)mesh_integer(L, row, 2, -MESH_RADIUS, MESH_RADIUS);
        int z = (int)mesh_integer(L, row, 3, -MESH_RADIUS, MESH_RADIUS);
        if (x*x + y*y + z*z > MESH_RADIUS*MESH_RADIUS) {
            luaL_error(L, "cpu3d: vertex is outside model radius 445");
        }
        vertices[i] = (cpu3d_vec_t){(int16_t)x, (int16_t)y, (int16_t)z};
        if (uv) {
            uv[i].u = length == 5 ? (uint16_t)mesh_integer(L, row, 4, 0, tex_width - 1) : UINT16_MAX;
            uv[i].v = length == 5 ? (uint16_t)mesh_integer(L, row, 5, 0, tex_height - 1) : 0;
        }
        lua_pop(L, 1);
    }
}

static cpu3d_vec_t mesh_normal(cpu3d_vec_t a, cpu3d_vec_t b, cpu3d_vec_t c)
{
    int32_t ux = b.x - a.x, uy = b.y - a.y, uz = b.z - a.z;
    int32_t vx = c.x - a.x, vy = c.y - a.y, vz = c.z - a.z;
    int32_t nx = uy*vz - uz*vy, ny = uz*vx - ux*vz, nz = ux*vy - uy*vx;
    double length = sqrt((double)nx*nx + (double)ny*ny + (double)nz*nz);
    if (length == 0) {
        return (cpu3d_vec_t){0, 0, 0};
    }
    return (cpu3d_vec_t){(int16_t)(256 * nx / length),
                            (int16_t)(256 * ny / length),
                            (int16_t)(256 * nz / length)};
}

static mesh_material_t mesh_read_material(lua_State *L, int row)
{
    lua_rawgeti(L, row, 5);
    const char *name = luaL_checkstring(L, -1);
    mesh_material_t material;
    if (strcmp(name, "matte") == 0) {
        material = MESH_MATERIAL_MATTE;
    } else if (strcmp(name, "plastic") == 0) {
        material = MESH_MATERIAL_PLASTIC;
    } else if (strcmp(name, "metal") == 0) {
        material = MESH_MATERIAL_METAL;
    } else {
        luaL_error(L, "cpu3d: material must be matte, plastic or metal");
        return MESH_MATERIAL_LEGACY;
    }
    lua_pop(L, 1);
    return material;
}

static void mesh_read_faces(lua_State *L, int array, mesh_face_t *faces, size_t count,
                            const cpu3d_vec_t *vertices, size_t vertex_count, lv_color_t color)
{
    for (size_t i = 0; i < count; i++) {
        lua_rawgeti(L, array, i + 1);
        size_t length = lua_istable(L, -1) ? lua_rawlen(L, -1) : 0;
        if (length < 3 || length > 5) {
            luaL_error(L, "cpu3d: triangle must be {a,b,c[,color[,material]]}");
        }
        int row = lua_gettop(L);
        mesh_face_t *face = &faces[i];
        for (int j = 0; j < 3; j++) {
            face->index[j] = (uint16_t)(mesh_integer(L, row, j + 1, 1, vertex_count) - 1);
        }
        face->normal = mesh_normal(vertices[face->index[0]], vertices[face->index[1]],
                                   vertices[face->index[2]]);
        face->color = length >= 4 ? lv_color_hex((uint32_t)mesh_integer(L, row, 4, 0, 0xffffff)) : color;
        face->material = length == 5 ? mesh_read_material(L, row) : MESH_MATERIAL_LEGACY;
        face->receives_shadow = false;
        face->part = 0;
        lua_pop(L, 1);
    }
}

/* Moving parts own disjoint, inclusive vertex ranges. A triangle must be rigid. */
static const uint8_t *mesh_read_parts(lua_State *L, int idx, mesh_part_t *parts, size_t *count,
                                     size_t vertex_count, mesh_face_t *faces, size_t face_count)
{
    lua_pushliteral(L, "parts");
    lua_rawget(L, idx);
    if (lua_isnil(L, -1)) {
        lua_pop(L, 1);
        return NULL;
    }
    luaL_checktype(L, -1, LUA_TTABLE);
    *count = lua_rawlen(L, -1);
    if (*count == 0 || *count > MESH_MAX_PARTS) {
        luaL_error(L, "cpu3d: expected 1..16 movable parts");
    }
    int part_array = lua_gettop(L);
    uint8_t *owners = lua_newuserdata(L, vertex_count);
    memset(owners, 0, vertex_count);
    for (size_t i = 0; i < *count; ++i) {
        lua_rawgeti(L, part_array, i + 1);
        int row = lua_gettop(L);
        if (!lua_istable(L, row) || lua_rawlen(L, row) != 2) {
            luaL_error(L, "cpu3d: part must be {first,last}");
        }
        size_t first = (size_t)mesh_integer(L, row, 1, 1, vertex_count) - 1;
        size_t last = (size_t)mesh_integer(L, row, 2, first + 1, vertex_count) - 1;
        parts[i].first = (uint16_t)first;
        parts[i].last = (uint16_t)last;
        for (size_t v = first; v <= last; ++v) {
            if (owners[v] != 0) {
                luaL_error(L, "cpu3d: overlapping part ranges");
            }
            owners[v] = (uint8_t)(i + 1);
        }
        lua_pop(L, 1);
    }
    for (size_t i = 0; i < face_count; ++i) {
        mesh_face_t *face = &faces[i];
        uint8_t owner = owners[face->index[0]];
        if (owners[face->index[1]] != owner || owners[face->index[2]] != owner) {
            luaL_error(L, "cpu3d: triangle crosses part boundaries");
        }
        face->part = owner;
    }
    return owners;
}

static bool mesh_read_shadow_plane(lua_State *L, int idx, const cpu3d_vec_t *vertices,
                                  mesh_face_t *faces, size_t count, mesh_shadow_plane_t *plane,
                                  const uint8_t *owners)
{
    lua_pushliteral(L, "shadow_y");
    lua_rawget(L, idx);
    if (lua_isnil(L, -1)) {
        lua_pop(L, 1);
        return false;
    }
    lua_Integer height = luaL_checkinteger(L, -1);
    lua_pop(L, 1);
    if (height < -MESH_RADIUS || height > MESH_RADIUS) {
        luaL_error(L, "cpu3d: shadow_y must be within the model radius");
    }
    *plane = (mesh_shadow_plane_t){(int16_t)height, MESH_RADIUS, -MESH_RADIUS,
                                   MESH_RADIUS, -MESH_RADIUS};
    for (size_t i = 0; i < count; i++) {
        mesh_face_t *face = &faces[i];
        const cpu3d_vec_t a = vertices[face->index[0]];
        const cpu3d_vec_t b = vertices[face->index[1]];
        const cpu3d_vec_t c = vertices[face->index[2]];
        if ((owners && owners[face->index[0]]) ||
            face->normal.y <= 0 || a.y != height || b.y != height || c.y != height) {
            continue;
        }
        face->receives_shadow = true;
        plane->x_min = LV_MIN(plane->x_min, LV_MIN3(a.x, b.x, c.x));
        plane->x_max = LV_MAX(plane->x_max, LV_MAX3(a.x, b.x, c.x));
        plane->z_min = LV_MIN(plane->z_min, LV_MIN3(a.z, b.z, c.z));
        plane->z_max = LV_MAX(plane->z_max, LV_MAX3(a.z, b.z, c.z));
    }
    if (plane->x_min >= plane->x_max || plane->z_min >= plane->z_max) {
        luaL_error(L, "cpu3d: shadow_y needs an upward-facing surface at that height");
    }
    return true;
}

static int32_t mesh_edge(mesh_point_t a, mesh_point_t b, int x, int y)
{
    return (b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x);
}

static lv_point_t mesh_shadow_project(cpu3d_vec_t point, const mesh_shadow_plane_t *plane)
{
    int32_t height = point.y - plane->y;
    int32_t x = point.x - cpu3d_div_round(height * mesh_key_light.x, mesh_key_light.y);
    int32_t z = point.z - cpu3d_div_round(height * mesh_key_light.z, mesh_key_light.y);
    return (lv_point_t){
        cpu3d_div_round((x - plane->x_min) * (MESH_SHADOW_WIDTH - 1), plane->x_max - plane->x_min),
        cpu3d_div_round((z - plane->z_min) * (MESH_SHADOW_HEIGHT - 1), plane->z_max - plane->z_min),
    };
}

static int64_t mesh_shadow_edge(lv_point_t a, lv_point_t b, int x, int y)
{
    return (int64_t)(b.x - a.x) * (y - a.y) - (int64_t)(b.y - a.y) * (x - a.x);
}

static void mesh_shadow_stamp(uint8_t *mask, lv_point_t a, lv_point_t b, lv_point_t c)
{
    int64_t area = mesh_shadow_edge(a, b, c.x, c.y);
    if (area == 0) {
        return;
    }
    if (area < 0) {
        lv_point_t swap = b;
        b = c;
        c = swap;
    }
    int x_min = LV_MAX(0, LV_MIN3(a.x, b.x, c.x));
    int x_max = LV_MIN(MESH_SHADOW_WIDTH - 1, LV_MAX3(a.x, b.x, c.x));
    int y_min = LV_MAX(0, LV_MIN3(a.y, b.y, c.y));
    int y_max = LV_MIN(MESH_SHADOW_HEIGHT - 1, LV_MAX3(a.y, b.y, c.y));
    for (int y = y_min; y <= y_max; y++) {
        int64_t ab = mesh_shadow_edge(a, b, x_min, y);
        int64_t bc = mesh_shadow_edge(b, c, x_min, y);
        int64_t ca = mesh_shadow_edge(c, a, x_min, y);
        for (int x = x_min; x <= x_max; x++) {
            if ((ab | bc | ca) >= 0) {
                mask[y * MESH_SHADOW_WIDTH + x] = 255;
            }
            ab += a.y - b.y;
            bc += b.y - c.y;
            ca += c.y - a.y;
        }
    }
}

/* Clip a triangle against the receiver before projecting its shadow. */
static int mesh_shadow_clip(const cpu3d_vec_t points[3], int16_t y, cpu3d_vec_t out[4])
{
    int count = 0;
    for (int j = 0; j < 3; j++) {
        cpu3d_vec_t a = points[j];
        cpu3d_vec_t b = points[(j + 1) % 3];
        if (a.y >= y) {
            out[count++] = a;
        }
        if ((a.y < y && b.y > y) || (a.y > y && b.y < y)) {
            /* Order the endpoints so the fixed-point divisor stays positive. */
            cpu3d_vec_t low = a.y < b.y ? a : b;
            cpu3d_vec_t high = a.y < b.y ? b : a;
            int32_t offset = y - low.y;
            int32_t height = high.y - low.y;
            out[count++] = (cpu3d_vec_t){
                (int16_t)(low.x + cpu3d_div_round((high.x - low.x) * offset, height)),
                y,
                (int16_t)(low.z + cpu3d_div_round((high.z - low.z) * offset, height)),
            };
        }
    }
    return count;
}

static void mesh_bake_shadow(cpu3d_custom_mesh_t *mesh, uint8_t *coverage, const uint8_t *owners)
{
    const mesh_shadow_plane_t *plane = &mesh->shadow_plane;
    memset(coverage, 0, MESH_SHADOW_WIDTH * MESH_SHADOW_HEIGHT);
    for (uint16_t i = 0; i < mesh->face_count; i++) {
        const mesh_face_t *face = &mesh->faces[i];
        if (owners && owners[face->index[0]]) {
            continue;
        }
        const cpu3d_vec_t points[3] = {
            mesh->vertices[face->index[0]], mesh->vertices[face->index[1]], mesh->vertices[face->index[2]],
        };
        if (LV_MAX3(points[0].y, points[1].y, points[2].y) <= plane->y) {
            continue;
        }
        cpu3d_vec_t clipped[4];
        int count = mesh_shadow_clip(points, plane->y, clipped);
        if (count < 3) {
            continue;
        }
        lv_point_t a = mesh_shadow_project(clipped[0], plane);
        lv_point_t b = mesh_shadow_project(clipped[1], plane);
        for (int j = 2; j < count; j++) {
            lv_point_t c = mesh_shadow_project(clipped[j], plane);
            mesh_shadow_stamp(coverage, a, b, c);
            b = c;
        }
    }

    /* A small box blur gives the fixed lamp a soft edge, once at creation. */
    for (int y = 0; y < MESH_SHADOW_HEIGHT; y++) {
        for (int x = 0; x < MESH_SHADOW_WIDTH; x++) {
            int sum = 0;
            for (int ky = -2; ky <= 2; ky++) {
                int iy = LV_CLAMP(0, y + ky, MESH_SHADOW_HEIGHT - 1);
                for (int kx = -2; kx <= 2; kx++) {
                    int ix = LV_CLAMP(0, x + kx, MESH_SHADOW_WIDTH - 1);
                    sum += coverage[iy * MESH_SHADOW_WIDTH + ix];
                }
            }
            mesh->shadow_mask[y * MESH_SHADOW_WIDTH + x] = (uint8_t)(sum / 25);
        }
    }
}

static void cpu3d_mesh_destroy(cpu3d_custom_mesh_t *mesh)
{
    if (mesh == NULL) {
        return;
    }
    if (mesh->image) {
        lv_image_cache_drop(mesh->image);
        lv_draw_buf_destroy(mesh->image);
    }
    luat_heap_free(mesh->uv);
    luat_heap_free(mesh->texture);
    luat_heap_free(mesh->parts);
    luat_heap_free(mesh->shadow_mask);
    luat_heap_free(mesh->depth);
    luat_heap_free(mesh->raster_faces);
    luat_heap_free(mesh->projected);
    luat_heap_free(mesh->faces);
    luat_heap_free(mesh->vertices);
    luat_heap_free(mesh);
}

static cpu3d_custom_mesh_t *cpu3d_mesh_create(lua_State *L, int idx, uint16_t width, uint16_t height,
                                            lv_color_t default_color, uint8_t render_divisor,
                                            bool tight_bounds)
{
    idx = lua_absindex(L, idx);
    int stack_top = lua_gettop(L);
    size_t vertex_count = mesh_array(L, idx, "vertices", 3, MESH_MAX_VERTICES);
    int vertex_array = lua_gettop(L);
    size_t face_count = mesh_array(L, idx, "triangles", 1, MESH_MAX_TRIANGLES);
    int face_array = lua_gettop(L);

    /* Lua owns the scratch memory until all validation errors are past. */
    size_t vertex_bytes = vertex_count * sizeof(cpu3d_vec_t);
    size_t face_bytes = face_count * sizeof(mesh_face_t);
    cpu3d_vec_t *vertices = lua_newuserdata(L, vertex_bytes);
    mesh_face_t *faces = lua_newuserdata(L, face_bytes);
    uint16_t tex_width = 0, tex_height = 0;
    const char *texture = mesh_read_texture(L, idx, &tex_width, &tex_height);
    size_t uv_bytes = vertex_count * sizeof(mesh_uv_t);
    size_t tex_bytes = (size_t)tex_width * tex_height * 2;
    mesh_uv_t *uv = texture ? lua_newuserdata(L, uv_bytes) : NULL;
    mesh_read_vertices(L, vertex_array, vertices, vertex_count, uv, tex_width, tex_height);
    mesh_read_faces(L, face_array, faces, face_count, vertices, vertex_count, default_color);
    for (size_t i = 0; i < face_count; ++i) {
        mesh_face_t *face = &faces[i];
        unsigned with_uv = 0;
        if (uv) {
            for (unsigned j = 0; j < 3; ++j) {
                with_uv += uv[face->index[j]].u != UINT16_MAX;
            }
        }
        if (with_uv != 0 && with_uv != 3) {
            luaL_error(L, "cpu3d: textured triangles require UVs on all three vertices");
        }
        face->textured = with_uv == 3;
    }
    mesh_part_t parts[MESH_MAX_PARTS] = {0};
    size_t part_count = 0;
    const uint8_t *owners = mesh_read_parts(L, idx, parts, &part_count, vertex_count, faces, face_count);
    mesh_shadow_plane_t shadow_plane = {0};
    bool has_shadow = mesh_read_shadow_plane(L, idx, vertices, faces, face_count, &shadow_plane, owners);
    uint8_t *coverage = has_shadow ? lua_newuserdata(L, MESH_SHADOW_WIDTH * MESH_SHADOW_HEIGHT) : NULL;

    cpu3d_custom_mesh_t *mesh = luat_heap_malloc(sizeof(*mesh));
    if (mesh != NULL) {
        memset(mesh, 0, sizeof(*mesh));
        mesh->vertices = luat_heap_malloc(vertex_bytes);
        mesh->faces = luat_heap_malloc(face_bytes);
        mesh->projected = luat_heap_malloc(vertex_count * sizeof(*mesh->projected));
        mesh->raster_faces = luat_heap_malloc(face_count * sizeof(*mesh->raster_faces));
        mesh->depth = luat_heap_malloc(width * MESH_STRIP_ROWS * sizeof(*mesh->depth));
        mesh->image = lv_draw_buf_create(width, height, LV_COLOR_FORMAT_RGB565A8, LV_STRIDE_AUTO);
        if (has_shadow) {
            mesh->shadow_mask = luat_heap_malloc(MESH_SHADOW_WIDTH * MESH_SHADOW_HEIGHT);
        }
        if (part_count) {
            mesh->parts = luat_heap_malloc(part_count * sizeof(*parts));
        }
        if (texture) {
            mesh->texture = luat_heap_malloc(tex_bytes);
            mesh->uv = luat_heap_malloc(uv_bytes);
        }
        if (!mesh->vertices || !mesh->faces || !mesh->projected || !mesh->raster_faces ||
            !mesh->depth || !mesh->image || (has_shadow && !mesh->shadow_mask) ||
            (part_count && !mesh->parts) || (texture && (!mesh->texture || !mesh->uv))) {
            cpu3d_mesh_destroy(mesh);
            mesh = NULL;
        } else {
            memcpy(mesh->vertices, vertices, vertex_bytes);
            memcpy(mesh->faces, faces, face_bytes);
            mesh->vertex_count = (uint16_t)vertex_count;
            mesh->face_count = (uint16_t)face_count;
            memset(mesh->image->data, 0, mesh->image->data_size);
            mesh->width = width;
            mesh->height = height;
            mesh->render_divisor = render_divisor;
            mesh->tight_bounds = tight_bounds;
            if (texture) {
                memcpy(mesh->texture, texture, tex_bytes);
                memcpy(mesh->uv, uv, uv_bytes);
                mesh->tex_width = tex_width;
                mesh->tex_height = tex_height;
            }
            mesh->dirty = true;
            if (part_count) {
                memcpy(mesh->parts, parts, part_count * sizeof(*parts));
                mesh->part_count = (uint8_t)part_count;
            }
            if (has_shadow) {
                mesh->shadow_plane = shadow_plane;
                mesh_bake_shadow(mesh, coverage, owners);
            }
        }
    }
    lua_settop(L, stack_top);
    return mesh;
}

static int32_t mesh_dot(cpu3d_vec_t a, cpu3d_vec_t b)
{
    return (a.x * b.x + a.y * b.y + a.z * b.z) / 256;
}

static int32_t mesh_square(int32_t x)
{
    return x * x / 256;
}

static int32_t mesh_lit_channel(uint8_t color, int32_t light, int32_t specular)
{
    int32_t value = color * light / 256;
    return value + (255 - value) * specular / 256;
}

static lv_color_t mesh_shade(const mesh_face_t *face, cpu3d_vec_t normal_view,
                             cpu3d_vec_t half_vector)
{
    if (face->material == MESH_MATERIAL_LEGACY) {
        return cpu3d_shade(face->color, normal_view);
    }
    int32_t facing = LV_CLAMP(0, -normal_view.z, 256);
    int32_t diffuse = LV_CLAMP(0, mesh_dot(face->normal, mesh_key_light), 256);
    int32_t light = LV_MIN(256, 91 + (129 * diffuse + 37 * facing) / 256);
    int32_t specular = 0;
    if (face->material == MESH_MATERIAL_METAL || face->material == MESH_MATERIAL_PLASTIC) {
        int32_t h = LV_CLAMP(0, mesh_dot(normal_view, half_vector), 256);
        int32_t h4 = mesh_square(mesh_square(h));
        int32_t h8 = mesh_square(h4);
        if (face->material == MESH_MATERIAL_METAL) {
            specular = (120 * h8 + 52 * mesh_square(256 - facing)) / 256;
        } else {
            specular = 88 * mesh_square(h8) / 256;
        }
    }
    return lv_color_make(mesh_lit_channel(face->color.red, light, specular),
                         mesh_lit_channel(face->color.green, light, specular),
                         mesh_lit_channel(face->color.blue, light, specular));
}

static void mesh_prepare_faces(cpu3d_custom_mesh_t *mesh, const cpu3d_rotation_t *rotation)
{
    cpu3d_vec_t light = cpu3d_rotate(mesh_key_light, rotation);
    int32_t view_z = light.z - 256;
    int32_t length = (int32_t)sqrt((double)light.x * light.x + (double)light.y * light.y +
                                   (double)view_z * view_z);
    cpu3d_vec_t half_vector = {0, 0, -256};
    if (length > 0) {
        half_vector = (cpu3d_vec_t){(int16_t)(256 * light.x / length),
                                       (int16_t)(256 * light.y / length),
                                       (int16_t)(256 * view_z / length)};
    }
    for (uint16_t i = 0; i < mesh->face_count; i++) {
        const mesh_face_t *face = &mesh->faces[i];
        mesh_raster_face_t *raster = &mesh->raster_faces[i];
        raster->y_max = -1;
        if (face->part && mesh->parts[face->part - 1].hidden) {
            continue;
        }
        mesh_point_t a = mesh->projected[face->index[0]];
        mesh_point_t b = mesh->projected[face->index[1]];
        mesh_point_t c = mesh->projected[face->index[2]];
        int32_t area = mesh_edge(a, b, c.x, c.y);
        if (area <= 0) {
            continue;
        }

        raster->x_min = LV_MAX(0, LV_MIN3(a.x, b.x, c.x));
        raster->x_max = LV_MIN((int32_t)mesh->image->header.w - 1, LV_MAX3(a.x, b.x, c.x));
        raster->y_min = LV_MAX(0, LV_MIN3(a.y, b.y, c.y));
        raster->y_max = LV_MIN((int32_t)mesh->image->header.h - 1, LV_MAX3(a.y, b.y, c.y));
        int32_t ab = b.depth - a.depth;
        int32_t ac = c.depth - a.depth;
        raster->depth_dx = (int32_t)((int64_t)(ab * (c.y - a.y) - ac * (b.y - a.y)) * MESH_DEPTH_FRAC / area);
        raster->depth_dy = (int32_t)((int64_t)(ac * (b.x - a.x) - ab * (c.x - a.x)) * MESH_DEPTH_FRAC / area);
        lv_color_t color = mesh_shade(face, cpu3d_rotate(face->normal, rotation), half_vector);
        raster->color = lv_color_to_u16(color);
    }
}

/* Interpolate shadow UV divided by Z, then undo the reciprocal at the pixel. */
static mesh_varying_t mesh_perspective_varying(mesh_point_t a, mesh_point_t b, mesh_point_t c,
                                         int32_t ua, int32_t ub, int32_t uc)
{
    int32_t area = mesh_edge(a, b, c.x, c.y);
    int32_t value = ua * a.depth;
    int64_t ab = ub * b.depth - value;
    int64_t ac = uc * c.depth - value;
    return (mesh_varying_t){
        (int64_t)value * MESH_DEPTH_FRAC,
        (ab * (c.y - a.y) - ac * (b.y - a.y)) * MESH_DEPTH_FRAC / area,
        (ac * (b.x - a.x) - ab * (c.x - a.x)) * MESH_DEPTH_FRAC / area,
    };
}

static int32_t mesh_shadow_coord(int value, int min, int max, int texels)
{
    return cpu3d_div_round((value - min) * (texels - 1) * MESH_SHADOW_SUBPIXELS, max - min);
}

static uint16_t mesh_shadow_color(uint16_t color, const uint8_t *mask, int u, int v)
{
    u = LV_CLAMP(0, u, (MESH_SHADOW_WIDTH - 1) * MESH_SHADOW_SUBPIXELS);
    v = LV_CLAMP(0, v, (MESH_SHADOW_HEIGHT - 1) * MESH_SHADOW_SUBPIXELS);
    int x = u / MESH_SHADOW_SUBPIXELS, y = v / MESH_SHADOW_SUBPIXELS;
    int fx = u % MESH_SHADOW_SUBPIXELS, fy = v % MESH_SHADOW_SUBPIXELS;
    int x_next = LV_MIN(x + 1, MESH_SHADOW_WIDTH - 1);
    int y_next = LV_MIN(y + 1, MESH_SHADOW_HEIGHT - 1);
    int upper = mask[y * MESH_SHADOW_WIDTH + x] * (MESH_SHADOW_SUBPIXELS - fx) +
                mask[y * MESH_SHADOW_WIDTH + x_next] * fx;
    int lower = mask[y_next * MESH_SHADOW_WIDTH + x] * (MESH_SHADOW_SUBPIXELS - fx) +
                mask[y_next * MESH_SHADOW_WIDTH + x_next] * fx;
    int opacity = (upper * (MESH_SHADOW_SUBPIXELS - fy) + lower * fy) /
                  (MESH_SHADOW_SUBPIXELS * MESH_SHADOW_SUBPIXELS);
    if (opacity == 0) {
        return color;
    }
    int light = 256 - (opacity * 107 / 256);
    int red = ((color >> 11) * light + 128) / 256;
    int green = (((color >> 5) & 63) * light + 128) / 256;
    int blue = ((color & 31) * light + 128) / 256;
    return (uint16_t)((red << 11) | (green << 5) | blue);
}

static int32_t mesh_sample_coord(mesh_varying_t varying, int x, int y, uint16_t depth)
{
    int32_t uv_depth = (int32_t)((varying.a + varying.dx * x + varying.dy * y) / MESH_DEPTH_FRAC);
    return (uv_depth + depth / 2) / depth;
}

static uint16_t mesh_texture_color(const cpu3d_custom_mesh_t *mesh, int u, int v)
{
    u = LV_CLAMP(0, u, mesh->tex_width - 1);
    v = LV_CLAMP(0, v, mesh->tex_height - 1);
    const uint8_t *pixel = mesh->texture + 2 * (v * mesh->tex_width + u);
    return (uint16_t)(pixel[0] | (pixel[1] << 8));
}

static void mesh_fill_face(const cpu3d_custom_mesh_t *mesh, uint16_t index, int top, int bottom,
                           uint16_t *rgb, uint8_t *alpha, int stride)
{
    const mesh_raster_face_t *raster = &mesh->raster_faces[index];
    int last_y = LV_MIN(bottom, raster->y_max);
    if (last_y < top) {
        return;
    }
    int first_y = LV_MAX(top, raster->y_min);
    if (first_y > last_y) {
        return;
    }
    int first_x = raster->x_min;
    const mesh_face_t *face = &mesh->faces[index];
    mesh_point_t a = mesh->projected[face->index[0]];
    mesh_point_t b = mesh->projected[face->index[1]];
    mesh_point_t c = mesh->projected[face->index[2]];
    mesh_varying_t u = {0}, v = {0};
    if (face->receives_shadow) {
        const mesh_shadow_plane_t *plane = &mesh->shadow_plane;
        const cpu3d_vec_t pa = mesh->vertices[face->index[0]];
        const cpu3d_vec_t pb = mesh->vertices[face->index[1]];
        const cpu3d_vec_t pc = mesh->vertices[face->index[2]];
        u = mesh_perspective_varying(a, b, c,
            mesh_shadow_coord(pa.x, plane->x_min, plane->x_max, MESH_SHADOW_WIDTH),
            mesh_shadow_coord(pb.x, plane->x_min, plane->x_max, MESH_SHADOW_WIDTH),
            mesh_shadow_coord(pc.x, plane->x_min, plane->x_max, MESH_SHADOW_WIDTH));
        v = mesh_perspective_varying(a, b, c,
            mesh_shadow_coord(pa.z, plane->z_min, plane->z_max, MESH_SHADOW_HEIGHT),
            mesh_shadow_coord(pb.z, plane->z_min, plane->z_max, MESH_SHADOW_HEIGHT),
            mesh_shadow_coord(pc.z, plane->z_min, plane->z_max, MESH_SHADOW_HEIGHT));
    }

    mesh_varying_t tex_u = {0}, tex_v = {0};
    if (face->textured) {
        const mesh_uv_t ta = mesh->uv[face->index[0]];
        const mesh_uv_t tb = mesh->uv[face->index[1]];
        const mesh_uv_t tc = mesh->uv[face->index[2]];
        tex_u = mesh_perspective_varying(a, b, c, ta.u, tb.u, tc.u);
        tex_v = mesh_perspective_varying(a, b, c, ta.v, tb.v, tc.v);
    }

    for (int y = first_y; y <= last_y; y++) {
        int64_t row_u = u.a + u.dy * (y - a.y);
        int64_t row_v = v.a + v.dy * (y - a.y);
        int32_t ab = mesh_edge(a, b, first_x, y);
        int32_t bc = mesh_edge(b, c, first_x, y);
        int32_t ca = mesh_edge(c, a, first_x, y);
        int64_t depth = a.depth * MESH_DEPTH_FRAC +
                        (int64_t)raster->depth_dx * (first_x - a.x) +
                        (int64_t)raster->depth_dy * (y - a.y);
        uint16_t *row_depth = mesh->depth + (y - top) * mesh->image->header.w;
        uint16_t *row_rgb = rgb + y * stride;
        uint8_t *row_alpha = alpha + y * stride;
        for (int x = first_x; x <= raster->x_max; x++) {
            if ((ab | bc | ca) >= 0) {
                uint16_t sample = (uint16_t)(depth / MESH_DEPTH_FRAC);
                if (sample > row_depth[x]) {
                    uint16_t color = raster->color;
                    if (face->textured) {
                        color = mesh_texture_color(mesh,
                            mesh_sample_coord(tex_u, x - a.x, y - a.y, sample),
                            mesh_sample_coord(tex_v, x - a.x, y - a.y, sample));
                    }
                    if (face->receives_shadow) {
                        int32_t u_depth = (int32_t)((row_u + u.dx * (x - a.x)) / MESH_DEPTH_FRAC);
                        int32_t v_depth = (int32_t)((row_v + v.dx * (x - a.x)) / MESH_DEPTH_FRAC);
                        color = mesh_shadow_color(color, mesh->shadow_mask,
                                                  (u_depth + sample / 2) / sample,
                                                  (v_depth + sample / 2) / sample);
                    }
                    row_depth[x] = sample;
                    row_rgb[x] = color;
                    row_alpha[x] = 255;
                }
            }
            ab += a.y - b.y;
            bc += b.y - c.y;
            ca += c.y - a.y;
            depth += raster->depth_dx;
        }
    }
}

static void mesh_draw_edge(const cpu3d_custom_mesh_t *mesh, mesh_point_t a, mesh_point_t b,
                           uint16_t color, uint16_t *rgb, uint8_t *alpha, int stride)
{
    int x = a.x, y = a.y;
    int dx = LV_ABS(b.x - x), dy = -LV_ABS(b.y - y);
    int sx = x < b.x ? 1 : -1, sy = y < b.y ? 1 : -1;
    int error = dx + dy;
    for (;;) {
        if (x >= 0 && y >= 0 && x < (int32_t)mesh->image->header.w && y < (int32_t)mesh->image->header.h) {
            rgb[y * stride + x] = color;
            alpha[y * stride + x] = 255;
        }
        if (x == b.x && y == b.y) {
            break;
        }
        int step = 2 * error;
        if (step >= dy) { error += dy; x += sx; }
        if (step <= dx) { error += dx; y += sy; }
    }
}

static void mesh_project(cpu3d_custom_mesh_t *mesh, const cpu3d_rotation_t *rotation, int32_t focal)
{
    for (uint16_t i = 0; i < mesh->vertex_count; i++) {
        cpu3d_vec_t p = cpu3d_rotate(mesh->vertices[i], rotation);
        int32_t z = CPU3D_CAMERA_Z + p.z;
        mesh->projected[i] = (mesh_point_t){
            (int16_t)((mesh->width - 1) / 2 + cpu3d_div_round(focal * p.x, z)),
            (int16_t)((mesh->height - 1) / 2 - cpu3d_div_round(focal * p.y, z)),
            (uint16_t)(MESH_DEPTH_SCALE / z),
        };
    }

}

static lv_area_t mesh_projected_area(const cpu3d_custom_mesh_t *mesh)
{
    lv_area_t full = {.x2 = mesh->width - 1, .y2 = mesh->height - 1};
    if (!mesh->tight_bounds) {
        return full;
    }

    lv_area_t bounds = {.x1 = INT32_MAX, .y1 = INT32_MAX, .x2 = INT32_MIN, .y2 = INT32_MIN};
    for (uint16_t i = 0; i < mesh->face_count; ++i) {
        const mesh_face_t *face = &mesh->faces[i];
        if (face->part && mesh->parts[face->part - 1].hidden) {
            continue;
        }
        for (int j = 0; j < 3; ++j) {
            mesh_point_t point = mesh->projected[face->index[j]];
            bounds.x1 = LV_MIN(bounds.x1, point.x);
            bounds.x2 = LV_MAX(bounds.x2, point.x);
            bounds.y1 = LV_MIN(bounds.y1, point.y);
            bounds.y2 = LV_MAX(bounds.y2, point.y);
        }
    }
    bounds.x1 = LV_MAX(full.x1, bounds.x1);
    bounds.y1 = LV_MAX(full.y1, bounds.y1);
    bounds.x2 = LV_MIN(full.x2, bounds.x2);
    bounds.y2 = LV_MIN(full.y2, bounds.y2);
    if (bounds.x1 > bounds.x2 || bounds.y1 > bounds.y2) {
        return (lv_area_t){0};
    }

    /* About 90% utilization: add roughly 2.7% of each dimension to each side. */
    int32_t pad_x = LV_MAX(2, (lv_area_get_width(&bounds) + 18) / 37);
    int32_t pad_y = LV_MAX(2, (lv_area_get_height(&bounds) + 18) / 37);
    bounds.x1 = LV_MAX(full.x1, bounds.x1 - pad_x);
    bounds.y1 = LV_MAX(full.y1, bounds.y1 - pad_y);
    bounds.x2 = LV_MIN(full.x2, bounds.x2 + pad_x);
    bounds.y2 = LV_MIN(full.y2, bounds.y2 + pad_y);
    return bounds;
}

static void mesh_render(cpu3d_custom_mesh_t *mesh, const cpu3d_rotation_t *rotation,
                        int32_t focal, bool wireframe)
{
    mesh_project(mesh, rotation, focal);
    lv_area_t region = mesh_projected_area(mesh);
    uint32_t w = (uint32_t)lv_area_get_width(&region);
    uint32_t h = (uint32_t)lv_area_get_height(&region);
    if (w != mesh->image->header.w || h != mesh->image->header.h) {
        lv_image_cache_drop(mesh->image);
        if (!lv_draw_buf_reshape(mesh->image, LV_COLOR_FORMAT_RGB565A8, w, h, LV_STRIDE_AUTO)) {
            return;
        }
    }
    mesh->render_area = region;
    mesh->has_render_area = true;
    for (uint16_t i = 0; i < mesh->vertex_count; ++i) {
        mesh->projected[i].x -= (int16_t)region.x1;
        mesh->projected[i].y -= (int16_t)region.y1;
    }

    int stride = mesh->image->header.stride / 2;
    uint16_t *rgb = (uint16_t *)mesh->image->data;
    uint8_t *alpha = mesh->image->data + mesh->image->header.stride * h;
    memset(alpha, 0, stride * h);
    if (wireframe) {
        for (uint16_t i = 0; i < mesh->face_count; i++) {
            const mesh_face_t *face = &mesh->faces[i];
            if (face->part && mesh->parts[face->part - 1].hidden) {
                continue;
            }
            uint16_t color = lv_color_to_u16(face->color);
            for (int j = 0; j < 3; j++) {
                mesh_draw_edge(mesh, mesh->projected[face->index[j]],
                               mesh->projected[face->index[(j + 1) % 3]], color, rgb, alpha, stride);
            }
        }
    } else {
        mesh_prepare_faces(mesh, rotation);
        /* One strip of inverse depth suffices for correct occlusion across parts. */
        for (int top = 0; top < (int)h; top += MESH_STRIP_ROWS) {
            int bottom = LV_MIN((int)h, top + MESH_STRIP_ROWS) - 1;
            memset(mesh->depth, 0, (bottom - top + 1) * w * sizeof(*mesh->depth));
            for (uint16_t i = 0; i < mesh->face_count; i++) {
                mesh_fill_face(mesh, i, top, bottom, rgb, alpha, stride);
            }
        }
    }
    lv_draw_buf_flush_cache(mesh->image, NULL);
    mesh->dirty = false;
}

static void cpu3d_mesh_draw(cpu3d_custom_mesh_t *mesh, lv_layer_t *layer, const lv_area_t *area,
                       const cpu3d_rotation_t *rotation, int32_t focal, bool wireframe)
{
    if (mesh->dirty) {
        mesh_render(mesh, rotation, focal / mesh->render_divisor, wireframe);
    }
    lv_draw_image_dsc_t image;
    lv_draw_image_dsc_init(&image);
    image.src = mesh->image;
    if (mesh->render_divisor > 1) {
        image.scale_x = LV_SCALE_NONE * mesh->render_divisor;
        image.scale_y = image.scale_x;
        image.antialias = false;
    }
    lv_area_t coords;
    coords.x1 = area->x1 + mesh->render_area.x1 * mesh->render_divisor;
    coords.y1 = area->y1 + mesh->render_area.y1 * mesh->render_divisor;
    coords.x2 = coords.x1 + mesh->image->header.w - 1;
    coords.y2 = coords.y1 + mesh->image->header.h - 1;
    lv_draw_image(layer, &image, &coords);
}

static cpu3d_rotation_t cpu3d_rotation(const cpu3d_data_t *data)
{
    return (cpu3d_rotation_t){
        lv_trigo_sin(data->pitch), lv_trigo_cos(data->pitch),
        lv_trigo_sin(data->yaw), lv_trigo_cos(data->yaw),
    };
}

/* LVGL widget and its input handling. */

static void cpu3d_draw(lv_event_t *event)
{
    lv_obj_t *obj = lv_event_get_current_target(event);
    lv_layer_t *layer = lv_event_get_layer(event);
    const cpu3d_data_t *data = cpu3d_data(obj);
    lv_area_t area;
    lv_obj_get_content_coords(obj, &area);
    int32_t span = LV_MIN(lv_area_get_width(&area), lv_area_get_height(&area));
    if (data == NULL || layer == NULL || span < 8) {
        return;
    }

    /* Vertex radius is below 445, so camera-space Z is always positive.
     * The focal length fits the whole rotating model inside the smaller dimension. */
    int32_t focal = LV_MIN(span, CPU3D_MAX_SPAN) * data->zoom / 100;
    int32_t cx = area.x1 + (lv_area_get_width(&area) - 1) / 2;
    int32_t cy = area.y1 + (lv_area_get_height(&area) - 1) / 2;
    cpu3d_rotation_t r = cpu3d_rotation(data);
    if (data->custom_mesh != NULL) {
        cpu3d_mesh_draw(data->custom_mesh, layer, &area, &r, focal, data->wireframe);
        return;
    }
    lv_point_t points[CPU3D_MAX_VERTICES];
    for (uint8_t i = 0; i < data->mesh->vertex_count; i++) {
        cpu3d_vec_t p = cpu3d_rotate(data->mesh->vertices[i], &r);
        int32_t z = CPU3D_CAMERA_Z + p.z;
        points[i].x = cx + cpu3d_div_round(focal * p.x, z);
        points[i].y = cy - cpu3d_div_round(focal * p.y, z);
    }
    if (data->wireframe) {
        cpu3d_draw_wire(layer, data, points);
    } else {
        cpu3d_draw_solid(layer, data, &r, points);
    }
}

static void cpu3d_anchor_drag(cpu3d_data_t *data)
{
    data->drag_start = data->point[0];
    data->drag_pitch = data->pitch > 180 ? (int16_t)(data->pitch - 360) : (int16_t)data->pitch;
    data->drag_yaw = data->yaw;
}

static uint32_t cpu3d_pinch_distance(const cpu3d_data_t *data)
{
    int64_t dx = (int64_t)data->point[1].x - data->point[0].x;
    int64_t dy = (int64_t)data->point[1].y - data->point[0].y;
    dx = LV_CLAMP(-INT16_MAX, dx, INT16_MAX);
    dy = LV_CLAMP(-INT16_MAX, dy, INT16_MAX);
    uint32_t square = (uint32_t)(dx * dx + dy * dy);
    return (uint32_t)lv_sqrt32(square);
}

static void cpu3d_apply_pointer(lv_obj_t *obj, cpu3d_data_t *data)
{
    if (data->pointer[1]) {
        uint32_t distance = cpu3d_pinch_distance(data);
        if (data->pinch_distance < CPU3D_PINCH_MIN_DISTANCE) {
            if (distance >= CPU3D_PINCH_MIN_DISTANCE) {
                data->pinch_distance = distance;
                data->pinch_start_zoom = data->zoom;
            }
            return;
        }

        int32_t zoom = (data->pinch_start_zoom * distance + data->pinch_distance / 2) /
                       data->pinch_distance;
        airui_cpu3d_set_zoom(obj, LV_CLAMP(CPU3D_MIN_ZOOM, zoom, CPU3D_MAX_ZOOM));
        return;
    }

    if (data->draggable) {
        int32_t dx = data->point[0].x - data->drag_start.x;
        int32_t dy = data->point[0].y - data->drag_start.y;
        int32_t pitch = LV_CLAMP(-82, data->drag_pitch - dy / 2, 82);
        airui_cpu3d_set_rotation(obj, pitch, data->drag_yaw + dx / 2);
    }
}

static void cpu3d_press(lv_event_t *event)
{
    lv_obj_t *obj = lv_event_get_current_target(event);
    cpu3d_data_t *data = cpu3d_data(obj);
    lv_event_code_t code = lv_event_get_code(event);
    lv_indev_t *indev = lv_event_get_indev(event);
    if (indev == NULL || lv_indev_get_type(indev) != LV_INDEV_TYPE_POINTER) {
        return;
    }

    int slot = data->pointer[0] == indev ? 0 : (data->pointer[1] == indev ? 1 : -1);
    if (code == LV_EVENT_PRESSED) {
        if (slot >= 0 || data->pointer[1]) {
            return;
        }
        slot = data->pointer[0] ? 1 : 0;
        if (slot == 1 && !data->pinch_zoom) {
            return;
        }
        data->pointer[slot] = indev;
        lv_indev_get_point(indev, &data->point[slot]);
        if (slot == 0) {
            cpu3d_anchor_drag(data);
        } else {
            data->pinch_distance = cpu3d_pinch_distance(data);
            data->pinch_start_zoom = data->zoom;
        }
        return;
    }

    if (slot < 0) {
        return;
    }
    if (code == LV_EVENT_PRESSING || (code == LV_EVENT_RELEASED && !data->pointer[1])) {
        lv_indev_get_point(indev, &data->point[slot]);
        cpu3d_apply_pointer(obj, data);
    }
    if (code == LV_EVENT_RELEASED || code == LV_EVENT_PRESS_LOST) {
        if (slot == 0) {
            data->pointer[0] = data->pointer[1];
            data->point[0] = data->point[1];
        }
        data->pointer[1] = NULL;
        data->pinch_distance = 0;
        if (data->pointer[0]) {
            cpu3d_anchor_drag(data);
        }
    }
}

static void cpu3d_release(void *ptr)
{
    cpu3d_data_t *data = ptr;
    cpu3d_mesh_destroy(data->custom_mesh);
    luat_heap_free(data);
}

static void cpu3d_invalidate(lv_obj_t *obj, cpu3d_data_t *data)
{
    cpu3d_custom_mesh_t *mesh = data->custom_mesh;
    if (mesh) {
        mesh->dirty = true;
        if (mesh->tight_bounds && mesh->has_render_area) {
            lv_area_t area;
            lv_obj_get_content_coords(obj, &area);
            int32_t span = LV_MIN(lv_area_get_width(&area), lv_area_get_height(&area));
            if (span >= 8) {
                cpu3d_rotation_t r = cpu3d_rotation(data);
                int32_t focal = (LV_MIN(span, CPU3D_MAX_SPAN) * data->zoom / 100) / mesh->render_divisor;
                mesh_project(mesh, &r, focal);
                lv_area_t next = mesh_projected_area(mesh);
                const lv_area_t *old = &mesh->render_area;
                int32_t scale = mesh->render_divisor;
                /* Include the old footprint to erase it and the new one to paint it. */
                lv_area_t dirty = {
                    .x1 = area.x1 + scale * LV_MIN(old->x1, next.x1),
                    .y1 = area.y1 + scale * LV_MIN(old->y1, next.y1),
                    .x2 = area.x1 + scale * (LV_MAX(old->x2, next.x2) + 1) - 1,
                    .y2 = area.y1 + scale * (LV_MAX(old->y2, next.y2) + 1) - 1,
                };
                lv_obj_invalidate_area(obj, &dirty);
                return;
            }
        }
    }
    lv_obj_invalidate(obj);
}

lv_obj_t *airui_cpu3d_create_from_config(airui_ctx_t *ctx, void *vm, int idx)
{
    lua_State *L = vm;
    idx = lua_absindex(L, idx);
    lv_obj_t *parent = airui_marshal_parent(L, idx);
    int x = airui_marshal_integer(L, idx, "x", 0);
    int y = airui_marshal_integer(L, idx, "y", 0);
    int w = airui_marshal_integer(L, idx, "w", 120);
    int h = airui_marshal_integer(L, idx, "h", 120);
    int zoom = airui_marshal_integer(L, idx, "zoom", 85);
    if (w < 1 || w > CPU3D_MAX_SPAN || h < 1 || h > CPU3D_MAX_SPAN) {
        luaL_error(L, "cpu3d: width and height must be in 1..4096");
        return NULL;
    }
    if (zoom < CPU3D_MIN_ZOOM || zoom > CPU3D_MAX_ZOOM) {
        luaL_error(L, "cpu3d: zoom must be in 25..100");
        return NULL;
    }

    bool draggable = airui_marshal_bool(L, idx, "draggable", false);
    bool pinch_zoom = airui_marshal_bool(L, idx, "pinch_zoom", false);
    cpu3d_data_t config = {
        .color = lv_color_hex(0x36bdf8),
        .pitch = cpu3d_angle(airui_marshal_integer(L, idx, "pitch", 20)),
        .yaw = cpu3d_angle(airui_marshal_integer(L, idx, "yaw", 30)),
        .zoom = (uint8_t)zoom,
        .wireframe = airui_marshal_bool(L, idx, "wireframe", false),
    };
    airui_marshal_color(L, idx, "color", &config.color);

    lua_getfield(L, idx, "model");
    if (lua_istable(L, -1)) {
        if (w > CPU3D_MESH_MAX_SPAN || h > CPU3D_MESH_MAX_SPAN) {
            luaL_error(L, "cpu3d: mesh viewport must be at most 768x768");
            return NULL;
        }
        int divisor = airui_marshal_integer(L, idx, "render_divisor", 1);
        if (divisor != 1 && (divisor != 2 || w % 2 || h % 2 || w < 16 || h < 16)) {
            luaL_error(L, "cpu3d: render_divisor must be 1 or 2 with an even viewport of at least 16x16");
            return NULL;
        }
        bool tight_bounds = airui_marshal_bool(L, idx, "tight_bounds", false);
        config.custom_mesh = cpu3d_mesh_create(L, -1, (uint16_t)(w / divisor), (uint16_t)(h / divisor),
                                               config.color, (uint8_t)divisor, tight_bounds);
        if (config.custom_mesh == NULL) {
            lua_pop(L, 1);
            return NULL;
        }
    } else {
        const char *model = lua_isnil(L, -1) ? "cube" : luaL_checkstring(L, -1);
        if (strcmp(model, "cube") == 0) {
            config.mesh = &cube;
        } else if (strcmp(model, "pyramid") == 0) {
            config.mesh = &pyramid;
        } else {
            luaL_error(L, "cpu3d: model must be 'cube', 'pyramid' or a mesh table");
            return NULL;
        }
    }
    lua_pop(L, 1);

    lv_obj_t *obj = lv_obj_create(parent);
    if (obj == NULL) {
        cpu3d_mesh_destroy(config.custom_mesh);
        return NULL;
    }
    airui_component_meta_t *meta = airui_component_meta_alloc(ctx, obj, AIRUI_COMPONENT_CPU3D);
    if (meta == NULL) {
        cpu3d_mesh_destroy(config.custom_mesh);
        lv_obj_delete(obj);
        return NULL;
    }
    cpu3d_data_t *data = luat_heap_malloc(sizeof(*data));
    if (data == NULL) {
        cpu3d_mesh_destroy(config.custom_mesh);
        lv_obj_delete(obj);
        return NULL;
    }
    *data = config;
    data->draggable = draggable;
    data->pinch_zoom = pinch_zoom;
    airui_component_meta_set_user_data(meta, data, cpu3d_release);

    lv_obj_remove_style_all(obj);
    lv_obj_set_pos(obj, x, y);
    lv_obj_set_size(obj, w, h);
    lv_obj_remove_flag(obj, LV_OBJ_FLAG_CLICKABLE | LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_flag(obj, LV_OBJ_FLAG_IGNORE_LAYOUT);
    lv_obj_add_event_cb(obj, cpu3d_draw, LV_EVENT_DRAW_MAIN, NULL);
    if (draggable || pinch_zoom) {
        lv_obj_add_flag(obj, LV_OBJ_FLAG_CLICKABLE | LV_OBJ_FLAG_PRESS_LOCK);
        lv_obj_add_event_cb(obj, cpu3d_press, LV_EVENT_PRESSED, NULL);
        lv_obj_add_event_cb(obj, cpu3d_press, LV_EVENT_PRESSING, NULL);
        lv_obj_add_event_cb(obj, cpu3d_press, LV_EVENT_RELEASED, NULL);
        lv_obj_add_event_cb(obj, cpu3d_press, LV_EVENT_PRESS_LOST, NULL);
    }
    return obj;
}

void airui_cpu3d_set_rotation(lv_obj_t *obj, int32_t pitch, int32_t yaw)
{
    cpu3d_data_t *data = cpu3d_data(obj);
    uint16_t p = cpu3d_angle(pitch);
    uint16_t y = cpu3d_angle(yaw);
    if (data->pitch != p || data->yaw != y) {
        data->pitch = p;
        data->yaw = y;
        cpu3d_invalidate(obj, data);
    }
}

int airui_cpu3d_set_zoom(lv_obj_t *obj, int32_t zoom)
{
    if (zoom < CPU3D_MIN_ZOOM || zoom > CPU3D_MAX_ZOOM) {
        return AIRUI_ERR_INVALID_PARAM;
    }
    cpu3d_data_t *data = cpu3d_data(obj);
    if (data->zoom != zoom) {
        data->zoom = (uint8_t)zoom;
        cpu3d_invalidate(obj, data);
    }
    return AIRUI_OK;
}

int airui_cpu3d_get_zoom(lv_obj_t *obj)
{
    return cpu3d_data(obj)->zoom;
}

int airui_cpu3d_set_part_offset(lv_obj_t *obj, int32_t index, int32_t x, int32_t y, int32_t z)
{
    cpu3d_data_t *data = cpu3d_data(obj);
    cpu3d_custom_mesh_t *mesh = data->custom_mesh;
    const int32_t limit = 2 * MESH_RADIUS;
    if (!mesh || index < 1 || index > mesh->part_count ||
        x < -limit || x > limit || y < -limit || y > limit || z < -limit || z > limit) {
        return AIRUI_ERR_INVALID_PARAM;
    }
    mesh_part_t *part = &mesh->parts[index - 1];
    int32_t dx = x - part->offset.x, dy = y - part->offset.y, dz = z - part->offset.z;
    if (dx == 0 && dy == 0 && dz == 0) {
        return AIRUI_OK;
    }

    /* Check the entire part before changing any vertices. */
    for (uint16_t i = part->first; i <= part->last; ++i) {
        const cpu3d_vec_t *v = &mesh->vertices[i];
        int32_t nx = v->x + dx, ny = v->y + dy, nz = v->z + dz;
        if (nx * nx + ny * ny + nz * nz > MESH_RADIUS * MESH_RADIUS) {
            return AIRUI_ERR_INVALID_PARAM;
        }
    }
    for (uint16_t i = part->first; i <= part->last; ++i) {
        mesh->vertices[i].x += (int16_t)dx;
        mesh->vertices[i].y += (int16_t)dy;
        mesh->vertices[i].z += (int16_t)dz;
    }
    part->offset = (cpu3d_vec_t){(int16_t)x, (int16_t)y, (int16_t)z};
    cpu3d_invalidate(obj, data);
    return AIRUI_OK;
}

int airui_cpu3d_set_part_visible(lv_obj_t *obj, int32_t index, bool visible)
{
    cpu3d_data_t *data = cpu3d_data(obj);
    cpu3d_custom_mesh_t *mesh = data->custom_mesh;
    if (!mesh || index < 1 || index > mesh->part_count) {
        return AIRUI_ERR_INVALID_PARAM;
    }
    mesh_part_t *part = &mesh->parts[index - 1];
    bool hidden = !visible;
    if (part->hidden != hidden) {
        part->hidden = hidden;
        cpu3d_invalidate(obj, data);
    }
    return AIRUI_OK;
}

void airui_cpu3d_set_wireframe(lv_obj_t *obj, bool enabled)
{
    cpu3d_data_t *data = cpu3d_data(obj);
    if (data->wireframe != enabled) {
        data->wireframe = enabled;
        cpu3d_invalidate(obj, data);
    }
}

#endif /* LUAT_USE_AIRUI_CPU3D */
