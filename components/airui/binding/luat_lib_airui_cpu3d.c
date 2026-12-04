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
 * model.shadow_y 可设为接收阴影的水平面高度（整数），该高度需有朝上的面。
 * 自定义网格最多 1024 顶点和 2048 三角形，视口宽高最多 768。
 * @bool config.draggable true 可用鼠标或触摸旋转，默认 false
 * @int config.pitch 绕 X 轴旋转角度（整数度），默认 20
 * @int config.yaw 绕 Y 轴旋转角度（整数度），默认 30；先 yaw 再 pitch
 * @int config.zoom 缩放百分比，25..100，默认 85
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
 * @int zoom 25..100
 */
static int l_cpu3d_set_zoom(lua_State *L)
{
    lv_obj_t *obj = airui_check_component(L, 1, AIRUI_CPU3D_MT);
    lua_Integer zoom = luaL_checkinteger(L, 2);
    luaL_argcheck(L, zoom >= INT32_MIN && zoom <= INT32_MAX &&
                  airui_cpu3d_set_zoom(obj, (int32_t)zoom) == AIRUI_OK, 2, "expected 25..100");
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
        {"set_wireframe", l_cpu3d_set_wireframe},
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
