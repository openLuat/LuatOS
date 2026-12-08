/*
@module  airui.cpu3d
@summary AIRUI CPU 三维模型控件
@version 0.1.0
@tag     LUAT_USE_AIRUI, LUAT_USE_AIRUI_CPU3D
*/

#include "luat_base.h"
#include "luat_conf_bsp.h"
#include "lua.h"

#if defined(LUAT_USE_AIRUI_CPU3D) && LUAT_USE_AIRUI_CPU3D

#include "lauxlib.h"
#include "luat_airui_component.h"
#include "luat_airui_binding.h"

/**
 * 创建透明的 CPU 三维模型控件。先调用 airui.init()。
 * @api airui.cpu3d(config)
 * @table config 配置表
 * @int config.x X 坐标，默认 0
 * @int config.y Y 坐标，默认 0
 * @int config.w 宽度，默认 120
 * @int config.h 高度，默认 120
 * @param config.model "cube"（默认）、"pyramid"，或自定义网格表。
 * 自定义网格：{vertices={{x,y,z}, ...}, triangles={{a,b,c[,color[,material]]}, ...}}。
 * 整数顶点应位于以原点为中心、半径 445 的球内；面顶点索引从 1 开始，
 * 从物体外侧看按逆时针排列，可指定 0xRRGGBB 面色。
 * material 可设为 "matte"、"plastic" 或 "metal"，省略时沿用原着色。
 * model.parts 可选，最多 16 个可移动部件，每个为 {first,last}，顶点下标从 1 开始，
 * 范围不得重叠，三角形不得跨部件。未归入部件的顶点保持静止。
 * model.shadow_y 可设为静态阴影接收面的水平高度（整数），该高度需有朝上的静态面。
 * 自定义网格最多 1024 顶点和 2048 三角形，视口宽高最多 768。
 * model.texture 可设为 {width,height,rgb565}（小端 RGB565 字符串，最大 256×256）。
 * 带贴图的顶点为 {x,y,z,u,v}，u/v 为从 0 开始的像素坐标。
 * @int config.render_divisor 自定义网格的内部渲染缩小倍数，默认 1，可设 2。
 * @bool config.tight_bounds 自定义网格按投影范围局部绘制，默认 false，保持投影尺寸。
 * @bool config.draggable true 可用鼠标或触摸旋转，默认 false
 * @bool config.pinch_zoom true 可用双指缩放，默认 false
 * @int config.pitch 绕 X 轴旋转角度（整数度），默认 20
 * @int config.yaw 绕 Y 轴旋转角度（整数度），默认 30；先 yaw 再 pitch
 * @int config.zoom 缩放百分比，25..200，默认 85
 * @int config.color 物体底色 0xRRGGBB，默认 0x36bdf8
 * @bool config.wireframe true 显示全部轮廓边（含背面边），默认 false（实心）
 * @userdata config.parent 可选父对象，默认当前屏幕
 * @return userdata 控件，创建失败返回 nil
 * @usage
 * local cube = airui.cpu3d({x=16, y=24, w=160, h=160, model="cube"})
 * cube:set_rotation(26, 45)
 */
int airui_cpu3d_create(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    lua_getfield(L, LUA_REGISTRYINDEX, "airui_ctx");
    airui_ctx_t *ctx = lua_islightuserdata(L, -1) ? lua_touserdata(L, -1) : NULL;
    lua_pop(L, 1);
    if (ctx == NULL) {
        return luaL_error(L, "airui not initialized, call airui.init() first");
    }

    lv_obj_t *obj = airui_cpu3d_create_from_config(ctx, L, 1);
    if (obj == NULL) {
        lua_pushnil(L);
    } else {
        airui_push_component_userdata(L, obj, AIRUI_CPU3D_MT);
    }
    return 1;
}

/**
 * 设置俯仰和水平旋转，角度按 360 度循环。
 * @api cpu3d:set_rotation(pitch, yaw)
 * @int pitch 绕 X 轴旋转，整数度
 * @int yaw 绕 Y 轴旋转，整数度
 */
static int l_cpu3d_set_rotation(lua_State *L)
{
    lv_obj_t *obj = airui_check_component(L, 1, AIRUI_CPU3D_MT);
    lua_Integer pitch = luaL_checkinteger(L, 2);
    lua_Integer yaw = luaL_checkinteger(L, 3);
    airui_cpu3d_set_rotation(obj, (int32_t)(pitch % 360), (int32_t)(yaw % 360));
    return 0;
}

/**
 * 设置缩放百分比，超出范围时抛出参数错误。
 * @api cpu3d:set_zoom(zoom)
 * @int zoom 25..200
 */
static int l_cpu3d_set_zoom(lua_State *L)
{
    lv_obj_t *obj = airui_check_component(L, 1, AIRUI_CPU3D_MT);
    lua_Integer zoom = luaL_checkinteger(L, 2);
    luaL_argcheck(L, zoom >= INT32_MIN && zoom <= INT32_MAX &&
                  airui_cpu3d_set_zoom(obj, (int32_t)zoom) == AIRUI_OK, 2, "expected 25..200");
    return 0;
}

/**
 * 返回当前缩放百分比。
 * @api cpu3d:get_zoom()
 * @return int 缩放百分比
 */
static int l_cpu3d_get_zoom(lua_State *L)
{
    lv_obj_t *obj = airui_check_component(L, 1, AIRUI_CPU3D_MT);
    lua_pushinteger(L, airui_cpu3d_get_zoom(obj));
    return 1;
}

/**
 * 按模型坐标设置部件相对于初始位置的平移。平移后的顶点仍须位于半径 445 的球内。
 * @api cpu3d:set_part_offset(part, x, y, z)
 * @int part model.parts 内的部件编号，从 1 开始
 * @int x X 轴偏移
 * @int y Y 轴偏移
 * @int z Z 轴偏移
 */
static int l_cpu3d_set_part_offset(lua_State *L)
{
    lv_obj_t *obj = airui_check_component(L, 1, AIRUI_CPU3D_MT);
    int32_t args[4];
    for (int i = 0; i < 4; ++i) {
        lua_Integer n = luaL_checkinteger(L, i + 2);
        luaL_argcheck(L, n >= INT16_MIN && n <= INT16_MAX, i + 2, "integer out of range");
        args[i] = (int32_t)n;
    }
    if (airui_cpu3d_set_part_offset(obj, args[0], args[1], args[2], args[3]) != AIRUI_OK) {
        return luaL_error(L, "cpu3d: invalid part or offset outside model radius");
    }
    return 0;
}

/**
 * 控制模型中单个部件的可见性。
 * @api cpu3d:set_part_visible(part, visible)
 * @int part model.parts 中从 1 开始的部件编号
 * @bool visible true 显示，false 隐藏
 */
static int l_cpu3d_set_part_visible(lua_State *L)
{
    lv_obj_t *obj = airui_check_component(L, 1, AIRUI_CPU3D_MT);
    lua_Integer part = luaL_checkinteger(L, 2);
    luaL_argcheck(L, part >= 1 && part <= INT16_MAX, 2, "part out of range");
    luaL_checktype(L, 3, LUA_TBOOLEAN);
    if (airui_cpu3d_set_part_visible(obj, (int32_t)part, lua_toboolean(L, 3)) != AIRUI_OK) {
        return luaL_error(L, "cpu3d: invalid part");
    }
    return 0;
}

/**
 * 在线框和实心渲染间切换。
 * @api cpu3d:set_wireframe(enabled)
 * @bool enabled true 为线框，false 为实心
 */
static int l_cpu3d_set_wireframe(lua_State *L)
{
    lv_obj_t *obj = airui_check_component(L, 1, AIRUI_CPU3D_MT);
    luaL_checktype(L, 2, LUA_TBOOLEAN);
    airui_cpu3d_set_wireframe(obj, lua_toboolean(L, 2));
    return 0;
}

/**
 * 隐藏或显示控件。
 * @api cpu3d:set_hidden(hidden)
 * @bool hidden true 隐藏，false 显示
 */
static int l_cpu3d_set_hidden(lua_State *L)
{
    lv_obj_t *obj = airui_check_component(L, 1, AIRUI_CPU3D_MT);
    luaL_checktype(L, 2, LUA_TBOOLEAN);
    if (lua_toboolean(L, 2)) {
        lv_obj_add_flag(obj, LV_OBJ_FLAG_HIDDEN);
    } else {
        lv_obj_remove_flag(obj, LV_OBJ_FLAG_HIDDEN);
    }
    return 0;
}

/**
 * 主动销毁控件，之后不再更新它。
 * @api cpu3d:destroy()
 */
static int l_cpu3d_destroy(lua_State *L)
{
    return airui_component_destroy_userdata(L, 1, AIRUI_CPU3D_MT);
}

void airui_register_cpu3d_meta(lua_State *L)
{
    static const luaL_Reg methods[] = {
        {"set_rotation", l_cpu3d_set_rotation},
        {"set_zoom", l_cpu3d_set_zoom},
        {"get_zoom", l_cpu3d_get_zoom},
        {"set_wireframe", l_cpu3d_set_wireframe},
        {"set_part_offset", l_cpu3d_set_part_offset},
        {"set_part_visible", l_cpu3d_set_part_visible},
        {"set_hidden", l_cpu3d_set_hidden},
        {"destroy", l_cpu3d_destroy},
        {"is_destroyed", airui_component_is_destroyed},
        {NULL, NULL},
    };
    luaL_newmetatable(L, AIRUI_CPU3D_MT);
    airui_component_set_metatable_gc(L);
    luaL_newlib(L, methods);
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
}

#else

/* Match airui.map: keep the Lua entry discoverable, return nil when disabled. */
int airui_cpu3d_create(lua_State *L)
{
    lua_pushnil(L);
    return 1;
}

void airui_register_cpu3d_meta(lua_State *L)
{
    (void)L;
}

#endif /* LUAT_USE_AIRUI_CPU3D */
