
/*
@module  mobile
@summary 蜂窝网络
@version 1.0
@date    2022.8.9
@demo    mobile
@tag LUAT_USE_MOBILE
@usage
-- 简单演示

log.info("imei", mobile.imei())
log.info("imsi", mobile.imsi())
local sn = mobile.sn()
if sn then
    log.info("sn",   sn:toHex())
end
log.info("muid", mobile.muid())
log.info("iccid", mobile.iccid())
log.info("csq", mobile.csq())
log.info("rssi", mobile.rssi())
log.info("rsrq", mobile.rsrq())
log.info("rsrp", mobile.rsrp())
log.info("snr", mobile.snr())
log.info("simid", mobile.simid())
*/
#include "luat_base.h"
#include "luat_mem.h"
#include "luat_malloc.h"
#include "luat_rtos.h"
#include "luat_msgbus.h"

#include "luat_mobile.h"
#ifdef LUAT_USE_CC_PCM_BRIDGE
#include "luat_cc_pcm_bridge.h"
#endif
#include "luat_network_adapter.h"
#include <string.h>

#define LUAT_LOG_TAG "mobile"
#include "luat_log.h"
extern void luat_cc_start_speech(uint32_t param);
extern void luat_cc_play_tone(uint32_t param);
extern void net_lwip_check_switch(uint8_t onoff);
#ifdef LUAT_USE_AIRLINK
#include "luat_airlink.h"
#endif
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
#include "luat_airlink_rpc.h"
#include "luat_airlink_drv_rpc_mobile.h"
#endif
/**
获取IMEI
@api mobile.imei(index)
@int 编号,默认0. 在支持双卡的模块上才会出现0或1的情况
@return string 当前的IMEI值,若失败返回nil
@usage
-- 注意, 当前所有模块只支持单待,所以IMEI总是同一个
 */
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
// lua_yieldk 的 continuation: 解码 raw_bytes → IMEI 字符串
// lua_yieldk continuation: RPC 响应到达后 lua_resume 恢复协程, 从栈上 raw_bytes 解码 IMEI
static int imei_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushnil(L);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    char imei[16] = {0};
    int ret = luat_airlink_drv_rpc_mobile_decode_imei(
        (const uint8_t*)raw, (uint16_t)raw_len, imei, sizeof(imei));
    if (ret > 0) {
        lua_pushlstring(L, imei, strlen(imei));
    } else {
        lua_pushnil(L);
    }
    return 1;
}

static int imsi_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushnil(L);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    char imsi[16] = {0};
    int ret = luat_airlink_drv_rpc_mobile_decode_imsi(
        (const uint8_t*)raw, (uint16_t)raw_len, imsi, sizeof(imsi));
    if (ret > 0) {
        lua_pushlstring(L, imsi, strlen(imsi));
    } else {
        lua_pushnil(L);
    }
    return 1;
}

static int iccid_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushnil(L);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    char iccid[21] = {0};
    int ret = luat_airlink_drv_rpc_mobile_decode_iccid(
        (const uint8_t*)raw, (uint16_t)raw_len, iccid, sizeof(iccid));
    if (ret > 0) {
        lua_pushlstring(L, iccid, strlen(iccid));
    } else {
        lua_pushnil(L);
    }
    return 1;
}

static int sn_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushnil(L);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    char sn[33] = {0};
    int ret = luat_airlink_drv_rpc_mobile_decode_sn(
        (const uint8_t*)raw, (uint16_t)raw_len, sn, sizeof(sn));
    if (ret > 0) {
        lua_pushlstring(L, sn, ret);
    } else {
        lua_pushnil(L);
    }
    return 1;
}

static int muid_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushnil(L);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    char muid[33] = {0};
    int ret = luat_airlink_drv_rpc_mobile_decode_muid(
        (const uint8_t*)raw, (uint16_t)raw_len, muid, sizeof(muid));
    if (ret > 0) {
        lua_pushlstring(L, muid, strlen(muid));
    } else {
        lua_pushnil(L);
    }
    return 1;
}

static int status_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushinteger(L, LUAT_MOBILE_STATUS_UNREGISTER);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    int reg = luat_airlink_drv_rpc_mobile_decode_register_status(
        (const uint8_t*)raw, (uint16_t)raw_len);
    lua_pushinteger(L, reg);
    return 1;
}

static int csq_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushinteger(L, 0);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    int csq = luat_airlink_drv_rpc_mobile_decode_csq(
        (const uint8_t*)raw, (uint16_t)raw_len);
    lua_pushinteger(L, csq);
    return 1;
}

static int rssi_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushinteger(L, 0);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    int16_t rssi = 0;
    luat_airlink_drv_rpc_mobile_decode_signal_info(
        (const uint8_t*)raw, (uint16_t)raw_len, &rssi, NULL, NULL, NULL);
    lua_pushinteger(L, rssi);
    return 1;
}

static int rsrp_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushinteger(L, 0);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    int16_t rsrp = 0;
    luat_airlink_drv_rpc_mobile_decode_signal_info(
        (const uint8_t*)raw, (uint16_t)raw_len, NULL, &rsrp, NULL, NULL);
    lua_pushinteger(L, rsrp);
    return 1;
}

static int rsrq_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushinteger(L, 0);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    int16_t rsrq = 0;
    luat_airlink_drv_rpc_mobile_decode_signal_info(
        (const uint8_t*)raw, (uint16_t)raw_len, NULL, NULL, &rsrq, NULL);
    lua_pushinteger(L, rsrq);
    return 1;
}

static int snr_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_pushinteger(L, 0);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);
    int16_t snr = 0;
    luat_airlink_drv_rpc_mobile_decode_signal_info(
        (const uint8_t*)raw, (uint16_t)raw_len, NULL, NULL, NULL, &snr);
    lua_pushinteger(L, snr);
    return 1;
}

static int scell_yield_cont(lua_State* L, int status, lua_KContext k_ctx) {
    (void)k_ctx;
    if (status != LUA_OK) {
        lua_newtable(L);
        return 1;
    }
    size_t raw_len = 0;
    const char* raw = lua_tolstring(L, -1, &raw_len);

    luat_airlink_drv_rpc_mobile_scell_info_t scell;
    int ret = luat_airlink_drv_rpc_mobile_decode_scell(
        (const uint8_t*)raw, (uint16_t)raw_len, &scell);
    if (ret != 0) {
        lua_newtable(L);
        return 1;
    }

    lua_newtable(L);

    lua_pushinteger(L, (lua_Integer)scell.mcc);
    lua_setfield(L, -2, "mcc");
    lua_pushinteger(L, (lua_Integer)scell.mnc);
    lua_setfield(L, -2, "mnc");
    lua_pushinteger(L, (lua_Integer)scell.earfcn);
    lua_setfield(L, -2, "earfcn");
    lua_pushinteger(L, (lua_Integer)scell.pci);
    lua_setfield(L, -2, "pci");
    lua_pushinteger(L, (lua_Integer)scell.band);
    lua_setfield(L, -2, "band");

    lua_pushinteger(L, (lua_Integer)scell.eci);
    lua_setfield(L, -2, "eci");
    lua_pushinteger(L, (lua_Integer)scell.cid);
    lua_setfield(L, -2, "cid");
    lua_pushinteger(L, (lua_Integer)scell.tac);
    lua_setfield(L, -2, "tac");

    lua_pushinteger(L, (lua_Integer)scell.snr);
    lua_setfield(L, -2, "snr");
    lua_pushinteger(L, (lua_Integer)scell.rsrp);
    lua_setfield(L, -2, "rsrp");
    lua_pushinteger(L, (lua_Integer)scell.rsrq);
    lua_setfield(L, -2, "rsrq");
    lua_pushinteger(L, (lua_Integer)scell.rssi);
    lua_setfield(L, -2, "rssi");

    return 1;
}
#endif

static int l_mobile_imei(lua_State* L) {
    char buff[24] = {0};
    int ret = 0;
    int index = luaL_optinteger(L, 1, 0);

#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    // 协程上下文走 lua_yieldk 非阻塞路径, 非协程上下文 (如 timer 回调) 走下方阻塞路径
    if (lua_isyieldable(L)) {
        ret = luat_airlink_drv_rpc_mobile_sim_identity_status_yield(
            L, (uint8_t)index, imei_yield_cont, 0);
        if (ret < 0) {
            lua_pushnil(L);
            return 1;
        }
        // lua_yieldk 挂起协程, 响应到达后 imei_yield_cont 恢复并设置返回值
        return 0;
    }
#endif

    ret = luat_mobile_get_imei(index, buff, 24);
    if (ret > 0) {
        buff[23] = 0x00;
        lua_pushlstring(L, buff, strlen(buff));
    }
    else
        lua_pushnil(L);
    return 1;
}

/**
获取IMSI
@api mobile.imsi(index)
@int 编号,默认0. 在支持双卡的模块上才会出现0或1的情况
@return string 当前的IMSI值,若失败返回nil
@usage
-- 注意, 当前所有模块只支持单待,所以IMSI总是同一个
 */
static int l_mobile_imsi(lua_State* L) {
    char buff[24] = {0};
    // size_t len = 0;
    // size_t wlen = 0;
    int ret = 0;
    int index = luaL_optinteger(L, 1, 0);
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        ret = luat_airlink_drv_rpc_mobile_sim_identity_status_yield(
            L, (uint8_t)index, imsi_yield_cont, 0);
        if (ret < 0) {
            lua_pushnil(L);
            return 1;
        }
        return 0;
    }
#endif
    ret = luat_mobile_get_imsi(index, buff, 24);
    // if (lua_isstring(L, 2)) {
    //     const char* wbuff = luaL_checklstring(L, 2, &wlen);
    //     if (wlen >= 1) {
    //         ret = luat_mobile_set_imsi(index, wbuff, wlen);
    //         LLOGI("IMSI write %d %s ret %d", index, wbuff, ret);
    //     }
    // }
    if (ret > 0){
        buff[23] = 0x00; // 确保能结束
        lua_pushlstring(L, buff, strlen(buff));
    }
    else
        lua_pushnil(L);
    return 1;
}



/**
获取SN
@api mobile.sn()
@return string 当前的SN值,若失败返回nil. 注意, SN可能包含不可见字符
@usage
-- 注意, 出厂未必有写SN
-- 一般用途的唯一id, 可以用mobile.imei()代替
-- 如需要真正的唯一ID, 使用 mcu.unique_id()
 */
static int l_mobile_sn(lua_State* L) {
    char buff[32] = {0};
    // size_t len = 0;
    // size_t wlen = 0;
    int ret = 0;
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        ret = luat_airlink_drv_rpc_mobile_global_status_yield(
            L, sn_yield_cont, 0);
        if (ret < 0) {
            lua_pushnil(L);
            return 1;
        }
        return 0;
    }
#endif
    ret = luat_mobile_get_sn(buff, 32);
    // if (lua_isstring(L, 1)) {
    //     const char* wbuff = luaL_checklstring(L, 1, &wlen);
    //     if (wlen >= 1) {
    //         ret = luat_mobile_set_sn(wbuff, wlen);
    //         LLOGI("SN write %d %s ret %d", index, wbuff, ret);
    //     }
    // }
    if (ret > 0) {        
        //buff[63] = 0x00; // 确保能结束
        lua_pushlstring(L, buff, ret);
    }
    else
        lua_pushnil(L);
    return 1;
}


/**
获取MUID
@api mobile.muid()
@return string 当前的MUID值,若失败返回nil
 */
static int l_mobile_muid(lua_State* L) {
    char buff[33] = {0};
    // size_t len = 0;
    // size_t wlen = 0;
    int ret = 0;
    // LLOGI("l_mobile_muid called");
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        ret = luat_airlink_drv_rpc_mobile_global_status_yield(
            L, muid_yield_cont, 0);
        if (ret < 0) {
            lua_pushnil(L);
            return 1;
        }
        return 0;
    }
#endif
    ret = luat_mobile_get_muid(buff, sizeof(buff));
    // LLOGI("l_mobile_muid ret=%d", ret);
    if (lua_isstring(L, 1)) {
        // const char* wbuff = luaL_checklstring(L, 1, &wlen);
        // if (wlen >= 15) {
        //     ret = luat_mobile_set_muid(index, wbuff, wlen);
        //     LLOGI("SN write %d %s ret %d", index, wbuff, ret);
        // }
    }
    if (ret > 0)  {        
        lua_pushlstring(L, buff, strlen(buff));
    }
    else
        lua_pushnil(L);
    return 1;
}

#if 0
/**
设置MUID，已经废弃不要使用
@api mobile.muidSet(muid)
@string muid MUID字符串
@return int 0成功, -1失败
 */
static int l_mobile_muid_set(lua_State* L) {
    size_t len = 0;
    const char *muid = luaL_checklstring(L, 1, &len);
    lua_pushinteger(L, luat_mobile_set_muid(muid, len));
    return 1;
}
#endif

/**
获取或设置ICCID
@api mobile.iccid(id)
@int SIM卡的编号, 例如0, 1, 默认0
@return string ICCID值,若失败返回nil
 */
static int l_mobile_iccid(lua_State* L) {
    char buff[24] = {0};
    // size_t len = 0;
    // size_t wlen = 0;
    int ret = 0;
    int index = luaL_optinteger(L, 1, 0);
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        ret = luat_airlink_drv_rpc_mobile_sim_identity_status_yield(
            L, (uint8_t)index, iccid_yield_cont, 0);
        if (ret < 0) {
            lua_pushnil(L);
            return 1;
        }
        return 0;
    }
#endif
    ret = luat_mobile_get_iccid(index, buff, 24);
    if (ret > 0) {        
        buff[23] = 0x00; // 确保能结束
        lua_pushlstring(L, buff, strlen(buff));
    }
    else
        lua_pushnil(L);
    return 1;
}

/**
获取手机卡号，注意，只有写入了手机号才能读出，因此有可能读出来是空的
@api mobile.number(id)
@int SIM卡的编号, 例如0, 1, 默认0
@return string number值,若失败返回nil
 */
static int l_mobile_number(lua_State* L) {
    char buff[24] = {0};
    // size_t len = 0;
    // size_t wlen = 0;
    int ret = 0;
    int index = luaL_optinteger(L, 1, 0);
    ret = luat_mobile_get_sim_number(index, buff, 24);
    if (ret > 0) {
        buff[23] = 0x00; // 确保能结束
        lua_pushlstring(L, buff, strlen(buff));
    }
    else
        lua_pushnil(L);
    return 1;
}

/**
获取当前SIM卡槽,或者切换卡槽
@api mobile.simid(id)
@int SIM卡的编号, 例如0, 1, 如果支持双卡，例如Air780EXXX，可以填2来自适应，但是会占用掉4个IO(gpio4/5/6/23)。如果不填就直接读取当前卡槽
@boolean 是否优先用SIM0，只有SIM卡编号写2自适应才有用！！！。true优先用SIM0，false则由具体平台决定，支持双卡双待SIM0优先，不支持的是上一次检测到的优先，默认是false，必须在开机就配置，否则就无效了
@return int 当前sim卡槽编号,若失败返回-1
@usage
mobile.simid(0) -- 固定使用SIM0
mobile.simid(1) -- 固件使用SIM1
mobile.simid(2) -- 自动识别SIM0, SIM1, 优先级看具体平台
mobile.simid(2, true) -- -- 自动识别SIM0, SIM1, 且SIM0优先
-- 提醒, 自动识别是会增加时间的
 */
static int l_mobile_simid(lua_State* L) {
    // char buff[24] = {0};
    int ret = 0;
    int id = 0;
    if (lua_isinteger(L, 1)) {
        id = luaL_checkinteger(L, 1);
        ret = luat_mobile_set_sim_id(id);
        LLOGI("sim set to %d , ret %d", id, ret);
    }
    if (LUA_TBOOLEAN == lua_type(L, 2)) {
    	if (lua_toboolean(L, 2)) {
    		luat_mobile_set_sim_detect_sim0_first();
    	}
    }
    ret = luat_mobile_get_sim_id(&id);
    if (ret == 0) {
        lua_pushinteger(L, id);
    }
    else {
        lua_pushinteger(L, -1);
    }
    return 1;
}

/**
检测当前SIM卡是否准备好，对SIM卡的PIN码做相关操作
@api mobile.simPin(id,operation,pin1,pin2)
@int SIM卡的编号, 例如0, 1, 支持双卡双待的才需要选择
@int PIN码操作类型，只能是mobile.PIN_XXXX，不操作就留空
@string 更换pin时操作的pin码，或者验证操作的pin码，或者解锁pin码时的PUK，4~8字节
@string 更换pin码操作时的新的pin码，解锁pin码时的新PIN，4~8字节
@return boolean 当无PIN操作时，返回SIM卡是否准备好，有PIN操作时，返回是否成功
@usage
local cpin_is_ready = mobile.simPin() -- 当前sim卡是否准备好，一般返回false就是没卡
local succ = mobile.simPin(0, mobile.PIN_VERIFY, "1234")	-- 输入pin码验证
 */
static int l_mobile_sim_pin(lua_State* L) {
    char old[9] = {0};
    char new[9] = {0};
    int id = luaL_optinteger(L, 1, 0);
    int operation = luaL_optinteger(L, 2, -1);
    size_t old_len, new_len;
    if (lua_isstring(L, 3))
    {
    	const char *old_pin = lua_tolstring(L, 3, &old_len);
    	memcpy(old, old_pin, (old_len > 8)?8:old_len);
    }
    if (lua_isstring(L, 4))
    {
    	const char *new_pin = lua_tolstring(L, 4, &new_len);
    	memcpy(new, new_pin, (new_len > 8)?8:new_len);
    }
    if (operation != -1)
    {
    	lua_pushboolean(L, (luat_mobile_set_sim_pin(id, operation, old, new) == 0));
    }
    else
    {
    	lua_pushboolean(L, (luat_mobile_get_sim_ready(id) == 1));
    }
    return 1;
}

#ifdef LUAT_USE_MOBILE_APDU_ASYNC
static int apdu_is_hex(char c) {
    return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f');
}

typedef struct {
    uint64_t wait_id;
    luat_mobile_apdu_op_t op;
    uint16_t input_len;
    uint16_t response_len;
    uint8_t channel;
    char data[]; /* NUL-terminated input followed by the optional response buffer. */
} mobile_apdu_request_t;

/* Only the Lua task changes this flag, including in the completion handler. */
static int apdu_request_busy;
static char apdu_completion_token;

static int apdu_push_failure(lua_State *L, luat_mobile_apdu_op_t op, const char *reason) {
    static const char *const names[] = {
        [LUAT_MOBILE_APDU_CSIM] = "CSIM",
        [LUAT_MOBILE_APDU_CCHO] = "CCHO",
        [LUAT_MOBILE_APDU_CGLA] = "CGLA",
        [LUAT_MOBILE_APDU_CCHC] = "CCHC",
    };
    LLOGW("%s failed: %s", names[op], reason);
    lua_pushboolean(L, 0);
    return 1;
}

static const char *apdu_status_reason(int status) {
    switch (status) {
    case LUAT_MOBILE_APDU_ERR_INVALID:
        return "invalid request";
    case LUAT_MOBILE_APDU_ERR_BUSY:
        return "SIM or request queue busy";
    case LUAT_MOBILE_APDU_ERR_SIM_NOT_READY:
        return "SIM not ready";
    default:
        return "underlying APDU operation failed";
    }
}

static int apdu_has_response(luat_mobile_apdu_op_t op) {
    return op == LUAT_MOBILE_APDU_CSIM || op == LUAT_MOBILE_APDU_CGLA;
}

static char *apdu_response_buffer(mobile_apdu_request_t *req) {
    return req->data + req->input_len + 1;
}

static const char *apdu_result_error(mobile_apdu_request_t *req, int status) {
    if (status != 0) return apdu_status_reason(status);
    if (req->op == LUAT_MOBILE_APDU_CCHO && (req->channel < 1 || req->channel > 19)) {
        return "invalid logical channel in response";
    }
    if (!apdu_has_response(req->op)) return NULL;

    uint16_t len = req->response_len;
    if (len < 4 || len >= LUAT_MOBILE_APDU_RSP_BUF_SIZE || (len & 1)) {
        return "invalid response length";
    }
    char *response = apdu_response_buffer(req);
    for (uint16_t i = 0; i < len; ++i) {
        char c = response[i];
        if (!apdu_is_hex(c)) return "non-HEX response";
        if (c >= 'a' && c <= 'f') response[i] = (char)(c - 'a' + 'A');
    }
    return NULL;
}

static int apdu_push_result(lua_State *L) {
    mobile_apdu_request_t *req = lua_touserdata(L, 1);
    if (apdu_has_response(req->op)) {
        lua_pushlstring(L, apdu_response_buffer(req), req->response_len);
    } else if (req->op == LUAT_MOBILE_APDU_CCHO) {
        lua_pushinteger(L, req->channel);
    } else {
        lua_pushboolean(L, 1);
    }
    return 1;
}

static void apdu_complete_request(lua_State *L, void *context,
                                  const luat_mobile_apdu_result_t *result) {
    mobile_apdu_request_t *req = context;
    req->channel = result->channel;
    req->response_len = result->response_len;
    const char *reason = apdu_result_error(req, result->status);

    lua_pushlightuserdata(L, &apdu_completion_token);
    if (!reason) {
        lua_pushcfunction(L, apdu_push_result);
        lua_pushlightuserdata(L, req);
        int lua_status = lua_pcall(L, 1, 1, 0);
        if (lua_status != LUA_OK) {
            lua_pop(L, 1);
            reason = "could not create Lua result";
        }
    }
    if (reason) apdu_push_failure(L, req->op, reason);

    uint64_t wait_id = req->wait_id;
    luat_heap_free(req);
    apdu_request_busy = 0;
    luat_cbcwait(L, wait_id, 2);
}

static int apdu_finish_wait(lua_State *L, int status, lua_KContext ctx) {
    if ((status != LUA_OK && status != LUA_YIELD) ||
        lua_touserdata(L, -2) != &apdu_completion_token) {
        /* An external resume may wake the task before the transaction completes. */
        return apdu_push_failure(L, (luat_mobile_apdu_op_t)ctx, "wait interrupted");
    }
    if (!lua_toboolean(L, -1) || ctx == LUAT_MOBILE_APDU_CCHC) return 1;

    lua_pushboolean(L, 1);
    lua_insert(L, -2);
    return 2;
}

static int apdu_submit(lua_State *L, luat_mobile_apdu_op_t op, uint8_t channel,
                       const char *input, uint16_t input_len) {
    if (!lua_isyieldable(L)) return apdu_push_failure(L, op, "must be called from a yieldable Lua task");
    if (apdu_request_busy) return apdu_push_failure(L, op, "another APDU request is pending");
    int pub_type = lua_getglobal(L, "sys_pub");
    lua_pop(L, 1);
    if (pub_type != LUA_TFUNCTION) return apdu_push_failure(L, op, "sys library required");

    uint64_t wait_id = luat_pushcwait(L);
    if (!wait_id || !lua_istable(L, -1) || lua_getfield(L, -1, "wait") != LUA_TFUNCTION) {
        return apdu_push_failure(L, op, "could not create a sys wait");
    }

    uint16_t response_capacity = apdu_has_response(op) ? LUAT_MOBILE_APDU_RSP_BUF_SIZE : 0;
    mobile_apdu_request_t *req = luat_heap_malloc(sizeof(*req) + input_len + 1 + response_capacity);
    if (!req) return apdu_push_failure(L, op, "out of memory");
    *req = (mobile_apdu_request_t){
        .wait_id = wait_id,
        .op = op,
        .input_len = input_len,
        .channel = channel,
    };
    if (input_len) memcpy(req->data, input, input_len);
    req->data[input_len] = '\0';
    char *response = response_capacity ? apdu_response_buffer(req) : NULL;
    if (response) memset(response, 0, response_capacity);

    apdu_request_busy = 1;
    int result = luat_mobile_apdu_submit(op, channel, input_len ? req->data : NULL, input_len,
                                         response, response_capacity, apdu_complete_request, req);
    if (result != 0) {
        apdu_request_busy = 0;
        luat_heap_free(req);
        return apdu_push_failure(L, op, apdu_status_reason(result));
    }

    /* Completion owns the request independently of the Lua wait. */
    int status = lua_pcallk(L, 0, 2, 0, op, apdu_finish_wait);
    return apdu_finish_wait(L, status, op);
}

static const char *apdu_check_hex(lua_State *L, int index, size_t *len, size_t min, size_t max) {
    if (lua_type(L, index) != LUA_TSTRING) return NULL;
    const char *text = lua_tolstring(L, index, len);
    if (*len < min || *len > max || (*len & 1)) return NULL;
    for (size_t i = 0; i < *len; ++i) {
        if (!apdu_is_hex(text[i])) return NULL;
    }
    return text;
}

static uint8_t apdu_check_channel(lua_State *L, int index) {
    if (!lua_isinteger(L, index)) return 0;
    lua_Integer channel = lua_tointeger(L, index);
    return channel >= 1 && channel <= 19 ? (uint8_t)channel : 0;
}

/* The single active SIM interface is numbered 0. */
static int apdu_valid_index(lua_State *L) {
    return lua_isinteger(L, 1) && lua_tointeger(L, 1) == 0;
}

/*
在当前 SIM 的基本通道上发送 APDU。需加载 sys 并在可挂起的任务中调用。
CSIM、CGLA 和 CCHO 成功时返回 true 和操作结果，CCHC 成功时只返回 true。
四个 APDU 接口失败时只返回 false 并记录原因。一次只处理一个请求。
等待由底层 SDK 控制。返回保留卡片状态字，不自动处理 61xx 或 6Cxx。
@api mobile.csim(index, apdu)
@int 必填的 SIM 接口编号，双卡单待固定为 0。通过 mobile.simid 切换当前激活的物理卡槽
@string 8 到 520 个 HEX 字符，长度必须为偶数
@return boolean 接口执行成功返回 true，失败返回 false
@return string 成功时返回大写响应 HEX（含 SW1SW2）
@usage
local ok, resp = mobile.csim(0, "00A40004023F00")
*/
static int l_mobile_csim(lua_State *L) {
    if (!apdu_valid_index(L)) return apdu_push_failure(L, LUAT_MOBILE_APDU_CSIM, "SIM index must be integer 0");
    size_t len;
    const char *apdu = apdu_check_hex(L, 2, &len, 8, LUAT_MOBILE_APDU_MAX_HEX_LEN);
    if (!apdu) return apdu_push_failure(L, LUAT_MOBILE_APDU_CSIM, "invalid APDU HEX");
    return apdu_submit(L, LUAT_MOBILE_APDU_CSIM, 0, apdu, (uint16_t)len);
}

/*
在当前 SIM 上打开逻辑通道并选择 AID。需加载 sys 并在可挂起的任务中调用。
@api mobile.ccho(index, aid)
@int 必填的 SIM 接口编号，双卡单待固定为 0
@string 2 到 32 个 HEX 字符，长度必须为偶数
@return boolean 接口执行成功返回 true，失败返回 false
@return int 成功时返回逻辑通道号 1 到 19
*/
static int l_mobile_ccho(lua_State *L) {
    if (!apdu_valid_index(L)) return apdu_push_failure(L, LUAT_MOBILE_APDU_CCHO, "SIM index must be integer 0");
    size_t len;
    const char *aid = apdu_check_hex(L, 2, &len, 2, LUAT_MOBILE_APDU_MAX_AID_HEX_LEN);
    if (!aid) return apdu_push_failure(L, LUAT_MOBILE_APDU_CCHO, "invalid AID HEX");
    return apdu_submit(L, LUAT_MOBILE_APDU_CCHO, 0, aid, (uint16_t)len);
}

/*
在已打开的逻辑通道上发送 APDU。需加载 sys 并在可挂起的任务中调用。
返回保留卡片状态字，不自动处理 61xx 或 6Cxx。
@api mobile.cgla(index, channel, apdu)
@int 必填的 SIM 接口编号，双卡单待固定为 0
@int 逻辑通道号 1 到 19
@string 8 到 520 个 HEX 字符，长度必须为偶数
@return boolean 接口执行成功返回 true，失败返回 false
@return string 成功时返回大写响应 HEX（含 SW1SW2）
*/
static int l_mobile_cgla(lua_State *L) {
    if (!apdu_valid_index(L)) return apdu_push_failure(L, LUAT_MOBILE_APDU_CGLA, "SIM index must be integer 0");
    uint8_t channel = apdu_check_channel(L, 2);
    if (!channel) return apdu_push_failure(L, LUAT_MOBILE_APDU_CGLA, "logical channel must be 1 to 19");
    size_t len;
    const char *apdu = apdu_check_hex(L, 3, &len, 8, LUAT_MOBILE_APDU_MAX_HEX_LEN);
    if (!apdu) return apdu_push_failure(L, LUAT_MOBILE_APDU_CGLA, "invalid APDU HEX");
    return apdu_submit(L, LUAT_MOBILE_APDU_CGLA, channel, apdu, (uint16_t)len);
}

/*
关闭已打开的逻辑通道。需加载 sys 并在可挂起的任务中调用。
@api mobile.cchc(index, channel)
@int 必填的 SIM 接口编号，双卡单待固定为 0
@int 逻辑通道号 1 到 19
@return boolean 成功只返回 true，失败只返回 false
*/
static int l_mobile_cchc(lua_State *L) {
    if (!apdu_valid_index(L)) return apdu_push_failure(L, LUAT_MOBILE_APDU_CCHC, "SIM index must be integer 0");
    uint8_t channel = apdu_check_channel(L, 2);
    if (!channel) return apdu_push_failure(L, LUAT_MOBILE_APDU_CCHC, "logical channel must be 1 to 19");
    return apdu_submit(L, LUAT_MOBILE_APDU_CCHC, channel, NULL, 0);
}
#endif

/**
设置RRC自动释放时间间隔，当开启时后，遇到极弱信号+频繁数据操作可能会引起网络严重故障，因此需要额外设置自动重启协议栈
@api mobile.rtime(time, auto_reset_stack, data_first, idle_time)
@int RRC自动释放时间，等同于Air724的AT+RTIME，单位秒，写0或者不写则是停用，不要超过20秒，没有意义
@boolean 网络遇到严重故障时尝试自动恢复，和飞行模式/SIM卡切换冲突，true开启，false关闭，留空时，如果设置了时间则自动开启。本参数于2023年9月14日已废弃
@boolean 是否启用数据传输优化，true启用，false关闭，留空为false，开启后必须等到TCP数据ACK或者超时失败，或者socket CONNECT完成（无论成功或者失败）才允许RRC提前释放，可能会增加功耗。本参数于2024年8月12日启用
@int 允许RRC快速释放的前置空闲时间，首次入网后或者上次RRC release到本次RRC connect超过idle_time，才允许快速释放，如果本参数为nil则无此限制。建议值不小于55，本参数于2024年8月12日启用
@return nil 无返回值
@usage
mobile.rtime(3)	--与基站无数据交互3秒后提前释放RRC
mobile.rtime(3,nil,true) --启用数据传输优化，与基站无数据交互3秒后，提前释放RRC
 */
static int l_mobile_set_rrc_auto_release_time(lua_State* L) {
	uint8_t release_time = luaL_optinteger(L, 1, 0);

    if (LUA_TBOOLEAN == lua_type(L, 3)) {
    	net_lwip_check_switch(lua_toboolean(L, 3));
    }
    uint32_t idle_time = luaL_optinteger(L, 4, 0);
    if (idle_time >= 10)
    {
    	luat_mobile_set_auto_rrc(release_time, idle_time);
    }
    else
    {
    	luat_mobile_set_rrc_auto_release_time(release_time);
    }
    return 0;
}

/**
设置一些辅助周期性或者自动功能，目前支持SIM卡暂时脱离后恢复，周期性获取小区信息，网络遇到严重故障时尝试自动恢复
@api mobile.setAuto(check_sim_period, get_cell_period, search_cell_time, auto_reset_stack, network_check_period)
@int SIM卡自动恢复时间，单位毫秒，建议5000~10000，和飞行模式/SIM卡切换冲突，不能再同一时间使用，必须错开执行。写0或者不写则是关闭功能
@int 周期性获取小区信息的时间间隔，单位毫秒。获取小区信息会增加部分功耗。写0或者不写则是关闭功能
@int 每次搜索小区时最大搜索时间，单位秒。不要超过8秒
@boolean 网络遇到严重故障时尝试自动恢复，和飞行模式/SIM卡切换冲突，true开启，false关闭，开始状态是false，留空则不做改变
@int 设置定时检测网络是否正常并且在检测到长时间无网时通过重启协议栈来恢复，无网恢复时长，单位ms，建议60000以上，为网络搜索网络保留足够的时间，留空则不做更改
@return nil 无返回值
 */
static int l_mobile_set_auto_work(lua_State* L) {
	luat_mobile_set_period_work(luaL_optinteger(L, 2, 0), luaL_optinteger(L, 1, 0), luaL_optinteger(L, 3, 0));
    if (LUA_TBOOLEAN == lua_type(L, 4)) {
    	luat_mobile_fatal_error_auto_reset_stack(lua_toboolean(L, 4));
    }
    if (lua_isinteger(L, 5)) {
    	luat_mobile_set_check_network_period(luaL_optinteger(L, 5, 0));
    }

	return 0;
}

/**
获取或设置APN，设置APN必须在入网前就设置好，比如在SIM卡识别完成前就设置好
@api mobile.apn(index, cid, new_apn_name, user_name, password, ip_type, protocol, is_del)
@int 编号,默认0. 在支持双卡的模块上才会出现0或1的情况
@int cid, 默认0，如果要用非默认APN来激活，必须>0
@string 新的APN,不填就是获取APN, 填了就是设置APN, 是否支持设置取决于底层实现
@string 新的APN的username,如果APN不是空,那必须填写,如果没有留个空字符串""。如果APN是空的，那可以nil
@string 新的APN的password,如果APN不是空,那必须填写,如果没有留个空字符串""。如果APN是空的，那可以nil
@int 激活APN时的IP TYPE,1=IPV4 2=IPV6 3=IPV4V6,默认是1
@int 激活APN时,如果需要username和password,就要写鉴权协议类型,1~3,默认3,代表1和2都尝试一下。不需要鉴权的写0
@boolean 是否删除APN,true是,其他都否,只有参数3新的APN不是string的时候才有效果
@return string 如果网络注册成功，返回注册用的APN值，反之是nil。设置好不会立刻有返回值，需要等网络注册成功
@usage
-- 注意, 在国内, 公网卡基本上都不需要设置APN, 专网卡才需要设置
mobile.apn(0,1,"cmiot","","",nil,0)

-- 专网卡设置的demo，name，user，password联系卡商获取
-- 设置后, 再次立即获取, 并不会返回设置的值, 要等联网成功 - 设置好不会立刻有返回值，需要等网络注册成功
mobile.apn(0,1,"name","user","password",nil,3)
 */
static int l_mobile_apn(lua_State* L) {
    char buff[64] = {0};
    // size_t len = 0;
    size_t wlen = 0;
    int ret = 0;
    int index = luaL_optinteger(L, 1, 0);
    int cid = luaL_optinteger(L, 2, 0);
    ret = luat_mobile_get_apn(index, cid, buff, sizeof(buff) - 1);
	if (lua_isstring(L, 3)) {
		const char* wbuff = luaL_checklstring(L, 3, &wlen);
		size_t user_name_len = 0;
		size_t password_len = 0;
		const char* user_name = luaL_checklstring(L, 4, &user_name_len);
		const char* password = luaL_checklstring(L, 5, &password_len);
		uint8_t ip_type = luaL_optinteger(L, 6, 1);
		uint8_t protocol = luaL_optinteger(L, 7, 3);
		if (!user_name_len && !password_len)
		{
			protocol = 0;
		}
		if (wlen) {
			luat_mobile_user_apn_auto_active(index, cid, ip_type, protocol, wbuff, wlen, user_name, user_name_len, password, password_len);
		}
		else
		{
			luat_mobile_user_apn_auto_active(index, cid, ip_type, 0xff, NULL, 0, NULL, 0, NULL, 0);
		}
	}
	else
	{
    	if (lua_isboolean(L, 8) && lua_toboolean(L, 8))
    	{
    		luat_mobile_del_apn(index, cid, 0);
    	}
	}
    if (ret > 0) {
        lua_pushlstring(L, buff, strlen(buff));
    }
    else
        lua_pushnil(L);
    return 1;
}

/**
是否默认开启IPV6功能，必须在LTE网络连接前就设置好
@api mobile.ipv6(onff)
@boolean 开关 true开启 false 关闭
@return boolean true 当前是开启的，false 当前是关闭的
@usage
-- 注意, 开启ipv6后, 开机联网会慢2~3秒
 */
static int l_mobile_ipv6(lua_State* L) {
    // char buff[24] = {0};
//	uint8_t onoff;
    if (LUA_TBOOLEAN == lua_type(L, 1)) {
    	luat_mobile_set_default_pdn_ipv6(lua_toboolean(L, 1));
    }
    lua_pushboolean(L, luat_mobile_get_default_pdn_ipv6());
    return 1;
}

/**
获取csq
@api mobile.csq()
@return int 当前CSQ值, 若失败返回0. 范围 0 - 31, 越大越好
@usage
-- 注意, 4G模块的CSQ值仅供参考, rsrp/rsrq才是真正的信号强度指标
 */
static int l_mobile_csq(lua_State* L) {
    // luat_mobile_signal_strength_info_t info = {0};
    uint8_t csq = 0;
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        int ret = luat_airlink_drv_rpc_mobile_signal_yield(
            L, csq_yield_cont, 0);
        if (ret < 0) {
            lua_pushinteger(L, 0);
            return 1;
        }
        return 0;
    }
#endif
    if (luat_mobile_get_signal_strength(&csq) == 0) {
        lua_pushinteger(L, (int)csq);
    }
    else {
        lua_pushinteger(L, 0);
    }
    return 1;
}

/**
获取rssi
@api mobile.rssi()
@return int 当前rssi值,若失败返回0. 范围 0 到 -114, 越小越好
 */
static int l_mobile_rssi(lua_State* L) {
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        int ret = luat_airlink_drv_rpc_mobile_signal_yield(
            L, rssi_yield_cont, 0);
        if (ret < 0) {
            lua_pushinteger(L, 0);
            return 1;
        }
        return 0;
    }
#endif
    luat_mobile_signal_strength_info_t info = {0};
    if (luat_mobile_get_signal_strength_info(&info) == 0) {
        lua_pushinteger(L, info.lte_signal_strength.rssi);
    }
    else {
        lua_pushinteger(L, 0);
    }
    return 1;
}

/**
获取rsrp,参考信号接收功率
@api mobile.rsrp()
@return int 当前rsrp值,若失败返回0. 取值范围: -44 ~ -140 ，值越大越好
 */
static int l_mobile_rsrp(lua_State* L) {
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        int ret = luat_airlink_drv_rpc_mobile_signal_yield(
            L, rsrp_yield_cont, 0);
        if (ret < 0) {
            lua_pushinteger(L, 0);
            return 1;
        }
        return 0;
    }
#endif
    luat_mobile_signal_strength_info_t info = {0};
    if (luat_mobile_get_signal_strength_info(&info) == 0) {
        lua_pushinteger(L, info.lte_signal_strength.rsrp);
    }
    else {
        lua_pushinteger(L, 0);
    }
    return 1;
}

/**
获取rsrq,参考信号发送功率
@api mobile.rsrq()
@return int 当前rsrq值,若失败返回0.  取值范围: -3 ~ -19.5 ，值越大越好
 */
static int l_mobile_rsrq(lua_State* L) {
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        int ret = luat_airlink_drv_rpc_mobile_signal_yield(
            L, rsrq_yield_cont, 0);
        if (ret < 0) {
            lua_pushinteger(L, 0);
            return 1;
        }
        return 0;
    }
#endif
    luat_mobile_signal_strength_info_t info = {0};
    if (luat_mobile_get_signal_strength_info(&info) == 0) {
        lua_pushinteger(L, info.lte_signal_strength.rsrq);
    }
    else {
        lua_pushinteger(L, 0);
    }
    return 1;
}

/**
获取snr,信噪比
@api mobile.snr()
@return int 当前snq值,若失败返回0.范围 0 - 30, 越大越好
 */
static int l_mobile_snr(lua_State* L) {
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        int ret = luat_airlink_drv_rpc_mobile_signal_yield(
            L, snr_yield_cont, 0);
        if (ret < 0) {
            lua_pushinteger(L, 0);
            return 1;
        }
        return 0;
    }
#endif
    luat_mobile_signal_strength_info_t info = {0};
    if (luat_mobile_get_signal_strength_info(&info) == 0) {
        lua_pushinteger(L, info.lte_signal_strength.snr);
    }
    else {
        lua_pushinteger(L, 0);
    }
    return 1;
}

/**
获取当前服务小区的ECI(E-UTRAN Cell Identifier)
@api mobile.eci()
@return int 当前eci值,若失败返回-1
 */
static int l_mobile_eci(lua_State* L) {
    uint32_t eci;
    if (luat_mobile_get_service_cell_identifier(&eci) == 0) {
        lua_pushinteger(L, eci);
    }
    else {
        lua_pushinteger(L, -1);
    }
    return 1;
}

/**
获取当前服务小区的TAC或者LAC
@api mobile.tac()
@return int 当前eci值,若失败返回-1. 如果尚未注册到网络,会返回0
@usage
-- 本API于 2023.7.9 新增
 */
static int l_mobile_tac(lua_State* L) {
    uint16_t tac;
    if (luat_mobile_get_service_tac_or_lac(&tac) == 0) {
        lua_pushinteger(L, tac);
    }
    else {
        lua_pushinteger(L, -1);
    }
    return 1;
}

/**
获取当前服务小区的eNBID(eNodeB Identifier)
@api mobile.enbid()
@return int 当前enbid值,若失败返回-1
 */
static int l_mobile_enbid(lua_State* L) {
    uint32_t eci;
    if (luat_mobile_get_service_cell_identifier(&eci) == 0) {
        lua_pushinteger(L, eci>>8);
    }
    else {
        lua_pushinteger(L, -1);
    }
    return 1;
}


static inline uint16_t u162bcd(uint16_t src) {
    uint8_t high = (src >> 8) & 0xFF;
    uint8_t low  = src & 0xFF;
    uint16_t dst = 0;
    dst += (low & 0x0F) + (low >> 4) * 10;
    dst += ((high & 0x0F) + (high >> 4) * 10) * 100;
    //LLOGD("src %04X dst %d", src, dst);
    return dst;
}

/**
获取当前服务小区更详细的信息
@api mobile.scell()
@return table 服务小区的信息
@usage
-- 本API于 2024.9.12 新增
log.info("cell", json.encode(mobile.scell()))
-- 返回值示例
{
    "mnc": 11,
    "mcc": 460,
    "rssi": -78,
    "pci": 115,
    "rsrp": -107,
    "tac": 30005,
    "eci": 124045360,
    "cid": 124045360,
    "rsrq": -9,
    "snr": 15,
    "earfcn": 1850
}
 */
static int l_mobile_scell_extern_info(lua_State* L) {
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        int ret = luat_airlink_drv_rpc_mobile_scell_yield(
            L, scell_yield_cont, 0);
        if (ret < 0) {
            lua_newtable(L);
            return 1;
        }
        return 0;
    }
#endif
    luat_mobile_scell_extern_info_t info = {0};
    int ret = 0;
    ret = luat_mobile_get_extern_service_cell_info(&info);
    if (ret) {
        return 0;
    }
    lua_newtable(L);

    // 驻网信息相关
    lua_pushinteger(L, u162bcd(info.mcc));
    lua_setfield(L, -2, "mcc");
    lua_pushinteger(L, u162bcd(info.mnc));
    lua_setfield(L, -2, "mnc");
    lua_pushinteger(L, info.earfcn);
    lua_setfield(L, -2, "earfcn");
    lua_pushinteger(L, info.pci);
    lua_setfield(L, -2, "pci");

    ret = luat_mobile_get_band_from_earfcn(info.earfcn);
    lua_pushinteger(L, ret);
    lua_setfield(L, -2, "band");

    // 基站相关
    uint32_t eci = 0;
    uint16_t tac = 0;
    luat_mobile_get_service_cell_identifier(&eci);
    lua_pushinteger(L, eci);
    lua_setfield(L, -2, "eci");

    lua_pushinteger(L, eci);
    lua_setfield(L, -2, "cid");

    luat_mobile_get_service_tac_or_lac(&tac);
    lua_pushinteger(L, tac);
    lua_setfield(L, -2, "tac");

    // 信号强度相关的值
    luat_mobile_signal_strength_info_t sinfo = {0};
    luat_mobile_get_signal_strength_info(&sinfo);

    lua_pushinteger(L, sinfo.lte_signal_strength.snr);
    lua_setfield(L, -2, "snr");
    lua_pushinteger(L, sinfo.lte_signal_strength.rsrp);
    lua_setfield(L, -2, "rsrp");
    lua_pushinteger(L, sinfo.lte_signal_strength.rsrq);
    lua_setfield(L, -2, "rsrq");
    lua_pushinteger(L, sinfo.lte_signal_strength.rssi);
    lua_setfield(L, -2, "rssi");

    return 1;
}


LUAT_WEAK int luat_mobile_set_flymode_async(int index, int mode)
{
	return luat_mobile_set_flymode(index, mode);
}
/**
进出飞行模式
@api mobile.flymode(index, enable, is_async)
@int 编号,默认0. 在支持双卡的模块上才会出现0或1的情况
@bool 是否设置为飞行模式,true为设置, false为退出,可选
@bool 是否异步执行，true异步，false同步，兼容之前的使用情况，默认是false。2026.4.15启用
@return bool 原飞行模式的状态
 */
static int l_mobile_flymode(lua_State* L) {
    int index = luaL_optinteger(L, 1, 0);
    int flymode = luat_mobile_get_flymode(index);
    uint8_t is_async = 0;
    if (lua_isboolean(L, 3))
    {
    	is_async = lua_toboolean(L, 3);
    }
    if (lua_isboolean(L, 2)) {
    	if (is_async)
    	{
    		luat_mobile_set_flymode_async(index, lua_toboolean(L, 2));
    	}
    	else
    	{
    		luat_mobile_set_flymode(index, lua_toboolean(L, 2));
    	}
    }
    lua_pushboolean(L, flymode == 1 ? 0 : 1);
    return 1;
}

/**
配置基站同步时间开关，默认开启
@api mobile.syncTime(enable)
@bool 开启,true开启, false关闭, nil不设置
@return bool 当前开关状态
@usage
mobile.syncTime() --获取当前开关状态
mobile.syncTime(false) --关闭基站同步时间
 */
static int l_mobile_sync_time(lua_State* L) {
    if (lua_isboolean(L, 1)) {
    	luat_mobile_set_sync_time(lua_toboolean(L, 1));
    }
    lua_pushboolean(L, luat_mobile_get_sync_time());
    return 1;
}

/**
获取网络状态
@api mobile.status()
@return int 当前网络状态
@usage
-- 状态描述
-- 0:网络未注册
-- 1:网络已注册
-- 2:正在搜网中
-- 3:网络注册被拒绝
-- 4:网络状态未知
-- 5:漫游,且已注册
-- 6:仅SMS可用
-- 7:仅SMS可用,且漫游状态
-- 8:仅紧急呼叫. 注意, 国内不支持此状态,模块也不支持紧急呼叫

-- 当不是1或者5的时候，无法通过蜂窝移动网络上网
-- 不能使用本API判断联网状态, 可联网状态应该以连上目标服务器为准
 */
static int l_mobile_status(lua_State* L) {
#if defined(LUAT_USE_AIRLINK_RPC) && defined(LUAT_USE_DRV_MOBILE) && !defined(LUAT_USE_AIRLINK_EXEC_MOBILE)
    if (lua_isyieldable(L)) {
        int ret = luat_airlink_drv_rpc_mobile_global_status_yield(
            L, status_yield_cont, 0);
        if (ret < 0) {
            lua_pushinteger(L, LUAT_MOBILE_STATUS_UNREGISTER);
            return 1;
        }
        return 0;
    }
#endif
    int LUAT_MOBILE_REGISTER_STATUS_E = luat_mobile_get_register_status();
    lua_pushinteger(L, LUAT_MOBILE_REGISTER_STATUS_E);
    return 1;
}


/**
获取基站信息
@api mobile.getCellInfo()
@return table 包含基站数据的数组
@usage
-- 注意: 从2023.06.20开始, 需要主动请求一次reqCellInfo才会有基站数据.

--示例输出(原始数据是table, 下面是json格式化后的内容)
--[[
[
    {"rsrq":-10,"rssi":-55,"cid":124045360,"mnc":17,"pci":115,"earfcn":1850,"snr":15,"rsrp":-85,"mcc":1120,"tdd":0},
    {"pci":388,"rsrq":-11,"mnc":17,"earfcn":2452,"snr":5,"rsrp":-67,"mcc":1120,"cid":124045331},
    {"pci":100,"rsrq":-9,"mnc":17,"earfcn":75,"snr":17,"rsrp":-109,"mcc":1120,"cid":227096712}
]
]]

mobile.reqCellInfo(60)
-- 订阅
sys.subscribe("CELL_INFO_UPDATE", function()
    log.info("cell", json.encode(mobile.getCellInfo()))
end)

-- 定期轮训式
sys.taskInit(function()
    sys.wait(3000)
    while 1 do
        mobile.reqCellInfo(15)
        sys.waitUntil("CELL_INFO_UPDATE", 15000)
        log.info("cell", json.encode(mobile.getCellInfo()))
    end
end)
 */
static int l_mobile_get_cell_info(lua_State* L) {
    lua_newtable(L);
    luat_mobile_cell_info_t* info = luat_heap_malloc(sizeof(luat_mobile_cell_info_t));
    if (info == NULL) {
        LLOGE("out of memory when malloc cell_info");
        return 1;
    }
    int ret = luat_mobile_get_last_notify_cell_info(info);
    if (ret != 0) {
        LLOGI("none cell info found %d", ret);
        goto exit;
    }

    //LLOGD("cid %d neighbor %d", info->lte_service_info.cid, info->lte_neighbor_info_num);

    // 当前仅返回lte信息
    if (info->lte_info_valid == 0 || info->lte_service_info.cid == 0) {
        if (0 == luat_mobile_get_service_cell_identifier(&info->lte_service_info.cid) && info->lte_service_info.cid) {
            LLOGW("请先调用 mobile.reqCellInfo()!!");
        }
        else {
            LLOGI("lte cell info not found");
        }
        goto exit;
    }
    
    lua_newtable(L);
    lua_pushinteger(L, info->lte_service_info.pci);
    lua_setfield(L, -2, "pci");
    lua_pushinteger(L, info->lte_service_info.cid);
    lua_setfield(L, -2, "cid");
    lua_pushinteger(L, info->lte_service_info.earfcn);
    lua_setfield(L, -2, "earfcn");
    lua_pushinteger(L, info->lte_service_info.rsrp);
    lua_setfield(L, -2, "rsrp");
    lua_pushinteger(L, info->lte_service_info.rsrq);
    lua_setfield(L, -2, "rsrq");
    lua_pushinteger(L, info->lte_service_info.rssi);
    lua_setfield(L, -2, "rssi");
    lua_pushinteger(L, info->lte_service_info.is_tdd);
    lua_setfield(L, -2, "tdd");
    lua_pushinteger(L, info->lte_service_info.snr);
    lua_setfield(L, -2, "snr");
    lua_pushinteger(L, u162bcd(info->lte_service_info.mcc));
    lua_setfield(L, -2, "mcc");
    lua_pushinteger(L, u162bcd(info->lte_service_info.mnc));
    lua_setfield(L, -2, "mnc");
    lua_pushinteger(L, info->lte_service_info.tac);
    lua_setfield(L, -2, "tac");
    lua_pushinteger(L, info->lte_service_info.band);
    lua_setfield(L, -2, "band");
    lua_pushinteger(L, info->lte_service_info.ulbandwidth);
    lua_setfield(L, -2, "ulbandwidth");
    lua_pushinteger(L, info->lte_service_info.dlbandwidth);
    lua_setfield(L, -2, "dlbandwidth");
    lua_seti(L, -2, 1);

    if (info->lte_neighbor_info_num > 0) {
        for (size_t i = 0; i < info->lte_neighbor_info_num; i++)
        {
            lua_settop(L, 1);
            //LLOGD("add neighbor %d", i);
            lua_newtable(L);
            lua_pushinteger(L, info->lte_info[i].pci);
            lua_setfield(L, -2, "pci");
            lua_pushinteger(L, info->lte_info[i].cid);
            lua_setfield(L, -2, "cid");
            if (0x8850 == info->version)
            {
                lua_pushinteger(L, info->lte_info[i].rssi);
                lua_setfield(L, -2, "rssi");
                lua_pushinteger(L, info->lte_info[i].celltype);
                lua_setfield(L, -2, "celltype");
                lua_pushinteger(L, info->lte_info[i].bandwidth);
                lua_setfield(L, -2, "bandwidth");
            }
            lua_pushinteger(L, info->lte_info[i].earfcn);
            lua_setfield(L, -2, "earfcn");
            lua_pushinteger(L, info->lte_info[i].rsrp);
            lua_setfield(L, -2, "rsrp");
            lua_pushinteger(L, info->lte_info[i].rsrq);
            lua_setfield(L, -2, "rsrq");
            lua_pushinteger(L, u162bcd(info->lte_info[i].mcc));
            lua_setfield(L, -2, "mcc");
            lua_pushinteger(L, u162bcd(info->lte_info[i].mnc));
            lua_setfield(L, -2, "mnc");
            lua_pushinteger(L, info->lte_info[i].snr);
            lua_setfield(L, -2, "snr");
            lua_pushinteger(L, info->lte_info[i].tac);
            lua_setfield(L, -2, "tac");

            lua_seti(L, -2, i + 2);
        }
    }
    lua_settop(L, 1);

    exit:
        luat_heap_free(info);
    return 1;
}
/**
发起基站信息查询,含临近小区
@api mobile.reqCellInfo(timeout)
@int 超时时长,单位秒,默认15. 最少5, 最高60
@return nil 无返回值
@usage
-- 参考 mobile.getCellInfo 函数
 */
static int l_mobile_request_cell_info(lua_State* L) {
    int timeout = luaL_optinteger(L, 1, 15);
    if (timeout > 60)
        timeout = 60;
    else if (timeout < 5)
        timeout = 5;
    luat_mobile_get_cell_info_async(timeout);
    return 0;
}

/**
锁定/解锁小区，仅用于外场测试，没接触过的，或者生产环境中请勿使用
@api mobile.lockCell(mode, earfcn, pci)
@int 操作码 0删除优先的频点，1设置优先频点，2锁定小区，3解锁小区
@int 下行频点
@int phycellid
@return bool 成功true 失败false
@usage
mobile.lockCell(2,1860,32)	--锁定小区
mobile.lockCell(3)			--解锁小区
 */
static int l_mobile_lock_cell(lua_State* L) {

	lua_pushboolean(L, !luat_mobile_lock_cell(luaL_optinteger(L, 1, 4), luaL_optinteger(L, 2, 0), luaL_optinteger(L, 3, 0)));
	return 1;
}

/**
重启协议栈
@api mobile.reset()
@return nil 无返回值
@usage
-- 重启LTE协议栈
mobile.reset()
 */
static int l_mobile_reset(lua_State* L) {
    luat_mobile_reset_stack();
    return 0;
}

/**
数据量流量处理
@api mobile.dataTraffic(clearUplink, clearDownlink)
@boolean 清空上行流量累计值，true清空，其他忽略
@boolean 清空下行流量累计值，true清空，其他忽略
@return int 上行流量GB
@return int 上行流量B
@return int 下行流量GB
@return int 下行流量B
@usage
-- 获取上下行流量累计值
-- 上行流量值Byte = uplinkGB * 1024 * 1024 * 1024 + uplinkB
-- 下行流量值Byte = downlinkGB * 1024 * 1024 * 1024 + downlinkB
local uplinkGB, uplinkB, downlinkGB, downlinkB = mobile.dataTraffic()

-- 清空上下行流量累计值
mobile.dataTraffic(true, true)

-- 仅记录开机后的流量,复位/重启会归零
 */
static int l_mobile_data_traffic(lua_State* L) {
    uint64_t uplink;
    uint64_t downlink;
    uint8_t clear_uplink = 0;
    uint8_t clear_downlink = 0;
    volatile uint32_t temp;
    if (LUA_TBOOLEAN == lua_type(L, 1)) {
    	clear_uplink = lua_toboolean(L, 1);
    }
    if (LUA_TBOOLEAN == lua_type(L, 2)) {
    	clear_downlink = lua_toboolean(L, 2);
    }
    luat_mobile_get_ip_data_traffic(&uplink, &downlink);
    if (clear_uplink || clear_downlink) {
    	luat_mobile_clear_ip_data_traffic(clear_uplink, clear_downlink);
    }
    temp = (uint32_t)(uplink >> 30);
    lua_pushinteger(L, temp);
    temp = (((uint32_t)uplink) & 0x3FFFFFFF);
    lua_pushinteger(L, temp);
    temp = (uint32_t)(downlink >> 30);
    lua_pushinteger(L, temp);
    temp = (((uint32_t)downlink) & 0x3FFFFFFF);
    lua_pushinteger(L, temp);
    return 4;
}

/**
网络特殊配置
@api mobile.config(item, value)
@int 配置项目，看mobile.CONF_XXX
@int 配置值,根据具体配置的item决定
@return boolean 是否成功
@usage
--针对不同平台有不同的配置，谨慎使用，目前只有Air780EXXX系列支持

-- Air780EXXX配置小区重选信号差值门限，不能大于15dbm，必须在飞行模式下才能用
mobile.flymode(0,true)
mobile.config(mobile.CONF_RESELTOWEAKNCELL, 15)
mobile.config(mobile.CONF_STATICCONFIG, 1) --开启网络静态优化
mobile.flymode(0,false)

-- Air780EXXX设置SIM写入次数的统计
-- 关闭统计
mobile.config(mobile.CONF_SIM_WC_MODE, 0)
-- 开启统计, 默认也是开启的.
mobile.config(mobile.CONF_SIM_WC_MODE, 1)
-- 读取统计值,异步, 需要通过系统消息SIM_IND获取
sys.subscribe("SIM_IND", function(stats, value)
    log.info("SIM_IND", stats)
    if stats == "SIM_WC" then
        log.info("sim", "write counter", value)
    end
end)
mobile.config(mobile.CONF_SIM_WC_MODE, 2)
-- 清空统计值
mobile.config(mobile.CONF_SIM_WC_MODE, 3)

-- USB网卡设置为ECM模式，NAT开启
pm.power(pm.USB ,false)
mobile.config(mobile.CONF_USB_ETHERNET, 7)
mobile.flymode(0, true)
mobile.flymode(0, false)
pm.power(pm.USB ,true)

 */
static int l_mobile_config(lua_State* L) {
    uint8_t item = luaL_optinteger(L, 1, 0);
    uint32_t value = luaL_optinteger(L, 2, 0);
    if (!item)
    {
    	lua_pushboolean(L, 0);
    }
    else
    {
    	lua_pushboolean(L, !luat_mobile_config(item, value));
    }
    return 1;
}

#include "luat_uart.h"
#include "luat_zbuff.h"

/**
获取当前使用/支持的band
@api mobile.getBand(band, is_default)
@zbuff 输出band
@boolean true默认支持，false当前支持的，默认是false，当前是预留功能，不要写true
@return boolean 成功返回true，失败放回false
@usage
local buff = zbuff.create(40)
mobile.getBand(buff) --输出当前使用的band，band号放在buff内，buff[0]，buff[1]，buff[2] .. buff[buff:used() - 1]
log.info("当前使用的band:")
--轮训方式打印所用band
for i=0,band:used()-1 do
    log.info("band", band[i])
end
 */
static int l_mobile_get_band(lua_State* L) {
    luat_zbuff_t *buff = ((luat_zbuff_t *)luaL_checkudata(L, 1, LUAT_ZBUFF_TYPE));
    uint8_t total_num = 0;
    int re;
    if (buff->len < 40)
    {
    	__zbuff_resize(buff, 40);
    }
    if (lua_isboolean(L, 2) && lua_toboolean(L, 2))
    {
    	re = luat_mobile_get_support_band(buff->addr,  &total_num);
    }
    else
    {
    	re = luat_mobile_get_band(buff->addr,  &total_num);
    }
    buff->used = total_num;
    lua_pushboolean(L, !re);
    return 1;
}

/**
设置使用的band
@api mobile.setBand(band, num)
@zbuff 输入使用的band
@int band数量
@return boolean 成功返回true，失败放回false
@usage
local buff = zbuff.create(40)
buff[0] = 3
buff[1] = 5
buff[2] = 8
buff[3] = 40
mobile.setBand(buff, 4) --设置使用的band一共4个，为3,5,8,40
 */
static int l_mobile_set_band(lua_State* L) {
	luat_zbuff_t *buff = ((luat_zbuff_t *)luaL_checkudata(L, 1, LUAT_ZBUFF_TYPE));
	int num = luaL_optinteger(L, 2, 1);
	lua_pushboolean(L, !luat_mobile_set_band(buff->addr,  num));
	return 1;
}

#ifdef LUAT_USE_MOBILE_ECNPICFG
/**
获取射频校准流程是否通过
@api mobile.ecnpicfg()
@return boolean true表示rfCaliDone和rfNSTDone均为1，否则返回false
@return table 三个校准标志位，包含rfCaliDone、rfNSTDone和rfCTDone
@usage
local passed, status = mobile.ecnpicfg()
-- true: rfCaliDone == 1 且 rfNSTDone == 1
-- status: {rfCaliDone=1, rfNSTDone=1, rfCTDone=0}
 */
static int l_mobile_ecnpicfg(lua_State* L) {
    uint8_t rf_cali_done = 0;
    uint8_t rf_nst_done = 0;
    uint8_t rf_ct_done = 0;
    int result = luat_mobile_get_ecnpicfg_status(&rf_cali_done, &rf_nst_done, &rf_ct_done);
    lua_pushboolean(L, result == 0 && rf_cali_done && rf_nst_done);
    lua_newtable(L);
    lua_pushinteger(L, rf_cali_done);
    lua_setfield(L, -2, "rfCaliDone");
    lua_pushinteger(L, rf_nst_done);
    lua_setfield(L, -2, "rfNSTDone");
    lua_pushinteger(L, rf_ct_done);
    lua_setfield(L, -2, "rfCTDone");
    return 2;
}
#endif

/**
初始化内置默认虚拟卡功能(不可用)
@api mobile.vsimInit()
@return nil 无返回值
@usage
mobile.vsimInit()
 */
static int l_mobile_init_vsim(lua_State* L) {
	luat_mobile_softsim_init_default();
    return 0;
}

/**
切换内置虚拟卡和外置实体卡，2024年8月13日启用，虚拟卡需要固件支持，否则切换后无网络，需要在飞行模式下切换，或者切换后重启协议栈
@api mobile.vsimOnOff(enable)
@bool 开启,true开启, false关闭
@return nil 无返回值
@usage
mobile.vsimOnOff(true) --使用内置虚拟卡
mobile.vsimOnOff(false) --使用外置实体卡
 */
static int l_mobile_vsim_onoff(lua_State* L) {
    if (lua_isboolean(L, 1)) {
    	luat_mobile_softsim_onoff(lua_toboolean(L, 1));
    }
    return 0;
}
/**
初始化自定义APN列表，主要用于海外SIM卡
@api mobile.apnTableInit()
@return nil 无返回值
@usage
mobile.apnTableInit()
 */
static int l_mobile_init_apn_table(lua_State* L) {
	luat_mobile_init_auto_apn_by_plmn();
    return 0;
}
/**
往自定义APN列表添加一条APN信息，主要用于海外SIM卡
@api mobile.apnTableAdd(mcc, mnc, ip_type, protocol, apn_name, user_name, password)
@int MCC码,16进制BCD码
@int MNC码,16进制BCD码
@int 激活APN时的IP TYPE,1=IPV4 2=IPV6 3=IPV4V6,默认是1
@int 激活APN时,如果需要username和password,就要写鉴权协议类型,1~3,默认3,代表1和2都尝试一下。不需要鉴权的写0
@string APN name,不能为空
@string APN的username
@string APN的password
@return nil 无返回值
@usage
mobile.apnTableInit() -- 先初始化，必须放在SIM卡识别完成前加入，最好就是写在开头
mobile.apnTableAdd(0x460,0x00,3,0,"cmiot","","") -- 单独添加一条APN信息，必须放在SIM卡识别完成前加入，最好就是写在开头，移动公网卡设置APN为cmiot（一般不用设置，这里只是举个例子）

 */
static int l_mobile_add_apn_table(lua_State* L) {

	size_t name_len = 0;
	size_t user_len = 0;
	size_t password_len = 0;
	uint16_t mcc = luaL_optinteger(L, 1, 0x460);
	uint16_t mnc = luaL_optinteger(L, 2, 0);
	uint8_t ip_type = luaL_optinteger(L, 3, 3);
	uint8_t protocol = luaL_optinteger(L, 4, 3);
	const char* name = luaL_checklstring(L, 5, &name_len);
	const char* user = luaL_optlstring(L, 6, "", &user_len);
	const char* password = luaL_optlstring(L, 7, "", &password_len);
	luat_mobile_add_auto_apn_item(mcc, mnc, ip_type, protocol, name, name_len, user, user_len, password, password_len, 1);
    return 0;
}
/**
打印自定义APN列表里的一条信息，在没有拿到卡的情况下，测试一下对应的APN信息是否和运营商提供的匹配
@api mobile.apnTablePrint(mcc, mnc)
@int MCC码,16进制BCD码
@int MNC码,16进制BCD码
@return nil 无返回值
@usage
mobile.apnTableInit()
mobile.apnTablePrint(0x202, 0x01)
 */
static int l_mobile_print_apn_table(lua_State* L) {

	uint16_t mcc = luaL_optinteger(L, 1, 0x460);
	uint16_t mnc = luaL_optinteger(L, 2, 0);
	luat_mobile_print_apn_by_mcc_mnc(mcc, mnc);
    return 0;
}

#include "rotable2.h"
static const rotable_Reg_t reg_mobile[] = {
#ifdef LUAT_USE_MOBILE_APDU_ASYNC
    {"csim", ROREG_FUNC(l_mobile_csim)},
    {"ccho", ROREG_FUNC(l_mobile_ccho)},
    {"cgla", ROREG_FUNC(l_mobile_cgla)},
    {"cchc", ROREG_FUNC(l_mobile_cchc)},
#endif
    {"status",          ROREG_FUNC(l_mobile_status)},
    {"imei",            ROREG_FUNC(l_mobile_imei)},
    {"imsi",            ROREG_FUNC(l_mobile_imsi)},
    {"sn",              ROREG_FUNC(l_mobile_sn)},
    {"iccid",           ROREG_FUNC(l_mobile_iccid)},
	{"number",          ROREG_FUNC(l_mobile_number)},
    {"muid",            ROREG_FUNC(l_mobile_muid)},

    {"apn",             ROREG_FUNC(l_mobile_apn)},
	{"ipv6",            ROREG_FUNC(l_mobile_ipv6)},
    {"csq",             ROREG_FUNC(l_mobile_csq)},
    {"rssi",            ROREG_FUNC(l_mobile_rssi)},
    {"rsrq",            ROREG_FUNC(l_mobile_rsrq)},
    {"rsrp",            ROREG_FUNC(l_mobile_rsrp)},
    {"snr",             ROREG_FUNC(l_mobile_snr)},
    {"eci",             ROREG_FUNC(l_mobile_eci)},
    {"tac",             ROREG_FUNC(l_mobile_tac)},
	{"scell",			ROREG_FUNC(l_mobile_scell_extern_info)},
    {"enbid",           ROREG_FUNC(l_mobile_enbid)},
    {"flymode",         ROREG_FUNC(l_mobile_flymode)},
    {"simid",           ROREG_FUNC(l_mobile_simid)},
	{"simPin",          ROREG_FUNC(l_mobile_sim_pin)},
	{"rtime",           ROREG_FUNC(l_mobile_set_rrc_auto_release_time)},
	{"setAuto",         ROREG_FUNC(l_mobile_set_auto_work)},
    {"getCellInfo",     ROREG_FUNC(l_mobile_get_cell_info)},
    {"reqCellInfo",     ROREG_FUNC(l_mobile_request_cell_info)},
	{"lockCell",		ROREG_FUNC(l_mobile_lock_cell)},
	{"reset",           ROREG_FUNC(l_mobile_reset)},
	{"dataTraffic",     ROREG_FUNC(l_mobile_data_traffic)},
	{"config",          ROREG_FUNC(l_mobile_config)},
	{"getBand",          ROREG_FUNC(l_mobile_get_band)},
	{"setBand",          ROREG_FUNC(l_mobile_set_band)},
#ifdef LUAT_USE_MOBILE_ECNPICFG
	{"ecnpicfg",         ROREG_FUNC(l_mobile_ecnpicfg)},
#endif
#ifdef LUAT_USE_VSIM
	{"vsimInit",          ROREG_FUNC(l_mobile_init_vsim)},
	{"vsimOnOff",          ROREG_FUNC(l_mobile_vsim_onoff)},
#endif
	{"syncTime",          ROREG_FUNC(l_mobile_sync_time)},
	{"apnTableInit",          ROREG_FUNC(l_mobile_init_apn_table)},
	{"apnTableAdd",          ROREG_FUNC(l_mobile_add_apn_table)},
	{"apnTablePrint",          ROREG_FUNC(l_mobile_print_apn_table)},
	//@const UNREGISTER number 未注册
    {"UNREGISTER",                  ROREG_INT(LUAT_MOBILE_STATUS_UNREGISTER)},
    //@const REGISTERED number 已注册
    {"REGISTERED",                  ROREG_INT(LUAT_MOBILE_STATUS_REGISTERED)},
	//@const SEARCH number 正在搜索中
	{"SEARCH",                      ROREG_INT(LUAT_MOBILE_STATUS_SEARCHING)},
	//@const DENIED number 注册被拒绝
    {"DENIED",                      ROREG_INT(LUAT_MOBILE_STATUS_DENIED)},
    //@const UNKNOW number 未知
    {"UNKNOW",                      ROREG_INT(LUAT_MOBILE_STATUS_UNKNOW)},
    //@const REGISTERED_ROAMING number 已注册,漫游
    {"REGISTERED_ROAMING",          ROREG_INT(LUAT_MOBILE_STATUS_REGISTERED_ROAMING)},
    //@const SMS_ONLY_REGISTERED number 已注册,仅SMS
    {"SMS_ONLY_REGISTERED",         ROREG_INT(LUAT_MOBILE_STATUS_SMS_ONLY_REGISTERED)},
    //@const SMS_ONLY_REGISTERED_ROAMING number 已注册,漫游,仅SMS
    {"SMS_ONLY_REGISTERED_ROAMING", ROREG_INT(LUAT_MOBILE_STATUS_SMS_ONLY_REGISTERED_ROAMING)},
    //@const EMERGENCY_REGISTERED number 已注册,紧急服务
    {"EMERGENCY_REGISTERED",        ROREG_INT(LUAT_MOBILE_STATUS_EMERGENCY_REGISTERED)},
    //@const CSFB_NOT_PREFERRED_REGISTERED number 已注册,非主要服务
    {"CSFB_NOT_PREFERRED_REGISTERED",  ROREG_INT(LUAT_MOBILE_STATUS_CSFB_NOT_PREFERRED_REGISTERED)},
    //@const CSFB_NOT_PREFERRED_REGISTERED_ROAMING number 已注册,非主要服务,漫游
    {"CSFB_NOT_PREFERRED_REGISTERED_ROAMING",  ROREG_INT(LUAT_MOBILE_STATUS_CSFB_NOT_PREFERRED_REGISTERED_ROAMING)},
	//@const CONF_RESELTOWEAKNCELL number 小区重选信号差值门限,需要飞行模式设置
	{"CONF_RESELTOWEAKNCELL",   ROREG_INT(MOBILE_CONF_RESELTOWEAKNCELL)},
	//@const CONF_STATICCONFIG number 网络静态模式优化,需要飞行模式设置
	{"CONF_STATICCONFIG",       ROREG_INT(MOBILE_CONF_STATICCONFIG)},
	//@const CONF_QUALITYFIRST number 网络切换以信号质量优先,需要飞行模式设置,0不开,1开启,2开启并加速切换,功耗会增加
	{"CONF_QUALITYFIRST",       ROREG_INT(MOBILE_CONF_QUALITYFIRST)},
	//@const CONF_USERDRXCYCLE number LTE跳paging,需要飞行模式设置,谨慎使用,0是不设置,1~7增大或减小DrxCycle周期倍数,1:1/8倍 2:1/4倍 3:1/2倍 4:2倍 5:4倍 6:8倍 7:16倍,8~12配置固定的DrxCycle周期,仅当该周期大于网络分配的DrxCycle周期时该配置才会生效,8:320ms 9:640ms 10:1280ms 11:2560ms 12:5120ms
	{"CONF_USERDRXCYCLE",       ROREG_INT(MOBILE_CONF_USERDRXCYCLE)},
	//@const CONF_T3324MAXVALUE number PSM模式中的T3324时间,单位S
	{"CONF_T3324MAXVALUE",      ROREG_INT(MOBILE_CONF_T3324MAXVALUE)},
	//@const CONF_PSM_MODE number PSM模式开关,0关,1开
	{"CONF_PSM_MODE",           ROREG_INT(MOBILE_CONF_PSM_MODE)},
	//@const CONF_CE_MODE number attach模式，0为EPS ONLY 2为混合，遇到IMSI detach脱网问题，设置为0，注意设置为EPS ONLY时会取消短信功能
	{"CONF_CE_MODE",            ROREG_INT(MOBILE_CONF_CE_MODE)},
    //@const CONF_SIM_WC_MODE number SIM写入次数的配置和读取
    {"CONF_SIM_WC_MODE",        ROREG_INT(MOBILE_CONF_SIM_WC_MODE)},
    //@const CONF_FAKE_CELL_BARTIME number 伪基站禁止接入的时间，取值为0时取消，0xffff永久
    {"CONF_FAKE_CELL_BARTIME",        ROREG_INT(MOBILE_CONF_FAKE_CELL_BARTIME)},
    //@const CONF_RESET_TO_FACTORY number 删除已保存的协议栈参数，重启后会使用默认配置
    {"CONF_RESET_TO_FACTORY",        ROREG_INT(MOBILE_CONF_RESET_TO_FACTORY)},
    //@const CONF_USB_ETHERNET number 蜂窝网络模块的usb以太网卡控制，bit0：开关，1是开，0是关，bit1：模式，1是NAT，0是独立IP(在usb以太网卡开启前可以修改，开启过就不行)，bit2：协议，1是ECM，0是RNDIS，切换模式需要重新开关usb和重启协议栈（进出一次飞行模式）
    {"CONF_USB_ETHERNET",        ROREG_INT(MOBILE_CONF_USB_ETHERNET)},
	//@const CONF_DISABLE_NCELL_MEAS number 关闭邻区测量 1关，0开，除了功耗测试外不建议使用
	{"CONF_DISABLE_NCELL_MEAS",        ROREG_INT(MOBILE_CONF_DISABLE_NCELL_MEAS)},
	//@const CONF_MAX_TX_POWER number 设置最大发射功率，0~23，必须在每次RRC=1时调用，RRC=0后会自动清除配置
	{"CONF_MAX_TX_POWER",        ROREG_INT(MOBILE_CONF_MAX_TX_POWER)},
	//@const PIN_VERIFY number 验证PIN码操作
	{"PIN_VERIFY",              ROREG_INT(LUAT_SIM_PIN_VERIFY)},
	//@const PIN_CHANGE number 更换PIN码操作
	{"PIN_CHANGE",              ROREG_INT(LUAT_SIM_PIN_CHANGE)},
	//@const PIN_ENABLE number 使能PIN码验证
	{"PIN_ENABLE",              ROREG_INT(LUAT_SIM_PIN_ENABLE)},
	//@const PIN_DISABLE number 关闭PIN码验证
	{"PIN_DISABLE",             ROREG_INT(LUAT_SIM_PIN_DISABLE)},
	//@const PIN_UNBLOCK number 解锁PIN码
	{"PIN_UNBLOCK",             ROREG_INT(LUAT_SIM_PIN_UNBLOCK)},
    {NULL,                      ROREG_INT(0)}
};

LUAMOD_API int luaopen_mobile( lua_State *L ) {
    luat_newlib2(L, reg_mobile);
    return 1;
}

/* 追加 PCM 通话归属信息，保持各事件的 value 参数位置不变。 */
static int l_mobile_cc_args(lua_State *L, void *session, int nargs) {
    (void)L;
    (void)session;
#ifdef LUAT_USE_CC_PCM_BRIDGE
    if (luat_cc_pcm_selected()) {
        if (nargs == 2) lua_pushnil(L);
        lua_pushinteger(L, (uint32_t)(uintptr_t)session);
        nargs = 4;
    }
#endif
    return nargs;
}

static int l_mobile_event_handle(lua_State* L, void* ptr) {
    LUAT_MOBILE_EVENT_E event = {0};
    uint8_t index = 0;
    uint8_t status = 0;
    int ret = 0;
    int16_t sIntraSearchP, sNonIntraSearchP, sIntraSearchQ, sNonIntraSearchQ;

    rtos_msg_t* msg = (rtos_msg_t*)lua_topointer(L, -1);
    event = msg->arg1;
    index = msg->arg2 >> 8;
    status = msg->arg2 & 0xFF;
#ifdef LUAT_USE_CC_PCM_BRIDGE
    if (event == LUAT_MOBILE_EVENT_CC && msg->ptr && status != LUAT_MOBILE_CC_READY &&
        (!luat_cc_pcm_selected() ||
         (status != LUAT_MOBILE_CC_DISCONNECTED && status != LUAT_MOBILE_CC_HANGUP_CALL_DONE &&
          status != LUAT_MOBILE_CC_MAKE_CALL_FAILED &&
          (uint32_t)(uintptr_t)msg->ptr != luat_cc_pcm_session()))) return 0;
#endif

	// luat_mobile_cell_info_t cell_info;
	// luat_mobile_signal_strength_info_t signal_info;
	// uint8_t csq, i;
	// char imsi[20];
	// char iccid[24] = {0};

    if (lua_getglobal(L, "sys_pub") != LUA_TFUNCTION) {
        return 0;
    };

	switch(event)
	{
	case LUAT_MOBILE_EVENT_CFUN:
		break;
	case LUAT_MOBILE_EVENT_SIM:
/*
@sys_pub mobile
sim卡状态变化
SIM_IND
@usage
sys.subscribe("SIM_IND", function(status, value)
    -- status的取值有:
    -- RDY SIM卡就绪, value为nil
    -- NORDY 无SIM卡, value为nil
    -- SIM_PIN 需要输入PIN, value为nil
    -- GET_NUMBER 获取到电话号码(不一定有值), value为nil
    -- SIM_WC SIM卡的写入次数统计,掉电归0, value为统计值
    log.info("sim status", status, value)
end)
*/
        switch (status)
        {
        case LUAT_MOBILE_SIM_READY:
            lua_pushstring(L, "SIM_IND");
            lua_pushstring(L, "RDY");
            lua_call(L, 2, 0);
            break;
        case LUAT_MOBILE_NO_SIM:
            lua_pushstring(L, "SIM_IND");
            lua_pushstring(L, "NORDY");
            lua_call(L, 2, 0);
            break;
        case LUAT_MOBILE_SIM_NEED_PIN:
            lua_pushstring(L, "SIM_IND");
            lua_pushstring(L, "SIM_PIN");
            lua_call(L, 2, 0);
            break;
        case LUAT_MOBILE_SIM_NUMBER:
            lua_pushstring(L, "SIM_IND");
            lua_pushstring(L, "GET_NUMBER");
            lua_call(L, 2, 0);
            break;
        case LUAT_MOBILE_SIM_WC:
            lua_pushstring(L, "SIM_IND");
            lua_pushstring(L, "SIM_WC");
            uint32_t tmp = (uint32_t)ptr;
            lua_pushinteger(L, tmp);
            lua_call(L, 3, 0);
            break;
        default:
            break;
        }
		break;
	case LUAT_MOBILE_EVENT_REGISTER_STATUS:
		break;
	case LUAT_MOBILE_EVENT_CELL_INFO:
        switch (status)
        {
        case LUAT_MOBILE_CELL_INFO_UPDATE:
/*
@sys_pub mobile
基站数据已更新
CELL_INFO_UPDATE
@usage
-- 订阅式
sys.subscribe("CELL_INFO_UPDATE", function()
    log.info("cell", json.encode(mobile.getCellInfo()))
end)
*/
            lua_pushstring(L, "CELL_INFO_UPDATE");
            lua_call(L, 1, 0);
		    break;
        case LUAT_MOBILE_SERVICE_CELL_UPDATE:
/*
@sys_pub mobile
服务小区额外信息更新
SCELL_INFO
@usage
-- 订阅式
sys.subscribe("SCELL_INFO", function()
    log.info("service cell", mobile.scell()))
end)
*/
            lua_pushstring(L, "SCELL_INFO");
            lua_call(L, 1, 0);
        default:
            break;
        }
		break;
	case LUAT_MOBILE_EVENT_PDP:
		LLOGD("cid%d, state%d", index, status);
		break;
	case LUAT_MOBILE_EVENT_NETIF:
		switch (status)
		{
		case LUAT_MOBILE_NETIF_LINK_ON:
            LLOGD("NETIF_LINK_ON -> IP_READY");
/*
@sys_pub mobile
已联网
IP_READY
@usage
-- 联网后会发一次这个消息
sys.subscribe("IP_READY", function(ip, adapter)
    log.info("mobile", "IP_READY", ip, (adapter or -1) == socket.LWIP_GP)
end)
*/
            lua_pushstring(L, "IP_READY");
            luat_ip_addr_t local_ip, net_mask, gate_way, ipv6;
            #ifdef LUAT_USE_LWIP
	        ipv6.type = 0xff;
	        ret = network_get_full_local_ip_info(NULL, NW_ADAPTER_INDEX_LWIP_GPRS, &local_ip, &net_mask, &gate_way, &ipv6);
            #else
	        void* userdata = NULL;
	        network_adapter_info* info = network_adapter_fetch(NW_ADAPTER_INDEX_LWIP_GPRS, &userdata);
	        if (info == NULL)
		        ret = -1;
            else
                ret = info->get_local_ip_info(&local_ip, &net_mask, &gate_way, userdata);
            #endif
            if (ret == 0) {
                #ifdef LUAT_USE_LWIP
		        lua_pushfstring(L, "%s", ipaddr_ntoa(&local_ip));
                #else
                lua_pushfstring(L, "%d.%d.%d.%d", (local_ip.ipv4 >> 24) & 0xFF, (local_ip.ipv4 >> 16) & 0xFF, (local_ip.ipv4 >> 8) & 0xFF, (local_ip.ipv4 >> 0) & 0xFF);
                #endif
            }
            else {
                lua_pushliteral(L, "0.0.0.0");
            }
            lua_pushinteger(L, NW_ADAPTER_INDEX_LWIP_GPRS);
            lua_call(L, 3, 0);
			break;
        case LUAT_MOBILE_NETIF_LINK_OFF:
            LLOGD("NETIF_LINK_OFF -> IP_LOSE");
/*
@sys_pub mobile
已断网
IP_LOSE
@usage
-- 断网后会发一次这个消息
sys.subscribe("IP_LOSE", function(adapter)
    log.info("mobile", "IP_LOSE", (adapter or -1) == socket.LWIP_GP)
end)
*/
            lua_pushstring(L, "IP_LOSE");
            lua_pushinteger(L, NW_ADAPTER_INDEX_LWIP_GPRS);
            lua_call(L, 2, 0);
            break;
		default:
			break;
		}
		break;
	case LUAT_MOBILE_EVENT_TIME_SYNC:
/*
@sys_pub mobile
时间已经同步
NTP_UPDATE
@usage
-- 对于电信/移动的卡, 联网后,基站会下发时间,但联通卡不会,务必留意
sys.subscribe("NTP_UPDATE", function()
    log.info("mobile", "time", os.date())
end)
*/
        LLOGD("TIME_SYNC %d tm %d", status, time(NULL));
        lua_pushstring(L, "NTP_UPDATE");
        lua_pushinteger(L, 1); // 代表通过移动网络同步的
        lua_call(L, 2, 0);
		break;
	case LUAT_MOBILE_EVENT_CSCON:
//		LLOGD("CSCON %d", status);
/*
@sys_pub mobile
RRC状态
CSCON
@usage
-- state 1 CONNECT 0 IDLE
sys.subscribe("CSCON", function(state)
	log.info("mobile", "CSCON", state)
end)
*/
		lua_pushstring(L, "CSCON");
		lua_pushinteger(L, status);
		lua_call(L, 2, 0);
		break;
	case LUAT_MOBILE_EVENT_BEARER:
		LLOGD("bearer act %d, result %d",status, index);
		break;
	case LUAT_MOBILE_EVENT_SMS:
		switch(status)
		{
/*
@sys_pub mobile
SMS就绪状态变化
SMS_READY
@usage
-- id 为SIM卡的索引
sys.subscribe("SMS_READY", function(id)
	log.info("mobile", "SMS_READY", id)
end)
*/
		case LUAT_MOBILE_SMS_READY:
			LLOGI("sim%d sms ready", index);
            lua_pushstring(L, "SMS_READY");
            lua_pushinteger(L, index);
            lua_call(L, 2, 0);
			break;
		case LUAT_MOBILE_NEW_SMS:
			break;
		case LUAT_MOBILE_SMS_SEND_DONE:
			break;
		case LUAT_MOBILE_SMS_ACK:
			break;
		}
		break;
	case LUAT_MOBILE_EVENT_IMS_REGISTER_STATUS:
        LLOGD("ims reg state %d", status);
		lua_pushstring(L, "IMS_REG");
		lua_pushinteger(L, status);
		lua_call(L, 2, 0);
		break;
    case LUAT_MOBILE_EVENT_CC:
        LLOGD("LUAT_MOBILE_EVENT_CC status %d",status);
/*
@sys_pub mobile
通话状态变化
CC_IND
@usage
sys.subscribe("CC_IND", function(status, value)
    log.info("cc status", status, value)
end)
*/
        switch(status){
        case LUAT_MOBILE_CC_READY:
            LLOGD("LUAT_MOBILE_CC_READY");
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "READY");
            lua_call(L, 2, 0);
            break;
        case LUAT_MOBILE_CC_INCOMINGCALL:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "INCOMINGCALL");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_CALL_NUMBER:
            // lua_pushstring(L, "CC_IND");
            // lua_pushstring(L, "CALL_NUMBER");
            // lua_call(L, 2, 0);
            break;
        case LUAT_MOBILE_CC_CONNECTED_NUMBER:
#ifdef LUAT_USE_CC_PCM_BRIDGE
            if (!luat_cc_pcm_selected()) break;
            /* 已验证的 IMS 呼出 Talking 路径会产生 COLP，
             * 但不会另发 CONNECTED 事件。此处仅转发接通状态，
             * 不转发接通号码及其类型。 */
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "CONNECTED_NUMBER");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
#endif
            break;
        case LUAT_MOBILE_CC_CONNECTED:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "CONNECTED");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_DISCONNECTED:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "DISCONNECTED");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_SPEECH_START:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "SPEECH_START");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_MAKE_CALL_OK:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "MAKE_CALL_OK");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_MAKE_CALL_FAILED:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "MAKE_CALL_FAILED");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_ANSWER_CALL_DONE:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "ANSWER_CALL_DONE");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_HANGUP_CALL_DONE:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "HANGUP_CALL_DONE");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_LIST_CALL_RESULT:
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "LIST_CALL_RESULT");
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 2), 0);
            break;
        case LUAT_MOBILE_CC_PLAY:// 最先 	
            lua_pushstring(L, "CC_IND");
            lua_pushstring(L, "PLAY");
            lua_pushinteger(L, index);
            lua_call(L, l_mobile_cc_args(L, msg->ptr, 3), 0);
            break;
        }
        break;
	case LUAT_MOBILE_EVENT_RRC:
		// LLOGD("LUAT_MOBILE_EVENT_RRC status %d",status);
/*
@sys_pub mobile
RRC部分信息上报,2025/9/15启用
RRC_IND
@usage
sys.subscribe("RRC_IND", function(event, value, ...)
	log.info("rrc status", event, value, ...)
end)
event目前有
1、"DRX",DRX周期值,后续跟1个参数为具体的DRX周期值,单位ms,目前只有320,640,1280,2560
2、"IDLE_MEAS_THRESHOLD",RRC IDLE下邻区测量阈值,后续跟4个参数为具体的测量阈值,单位dbm
4个参数分别为sIntraSearchP, sNonIntraSearchP, sIntraSearchQ, sNonIntraSearchQ
当rsrp <= sIntraSearchP,启动同频邻区测量,低功耗下功耗有所升高
当rsrp <= sNonIntraSearchP,启动异频邻区测量,低功耗下功耗显著升高
如果sIntraSearchQ不为0,当rsrq <= sIntraSearchQ,启动同频邻区测量,低功耗下功耗有所升高
如果sNonIntraSearchQ不为0,当rsrq <= sNonIntraSearchQ,启动异频邻区测量,低功耗下功耗显著升高
*/
		switch(status)
		{
		case LUAT_MOBILE_RRC_DRX_CYCLE_UPDATED:
            lua_pushstring(L, "RRC_IND");
            lua_pushstring(L, "DRX");
            lua_pushinteger(L, index * 320);
            lua_call(L, 3, 0);
			break;
		case LUAT_MOBILE_RRC_IDLE_MEAS_THRESHOLD:
            lua_pushstring(L, "RRC_IND");
            lua_pushstring(L, "IDLE_MEAS_THRESHOLD");
            luat_mobile_rrc_get_idle_meas_threshold(&sIntraSearchP, &sNonIntraSearchP, &sIntraSearchQ, &sNonIntraSearchQ);
            lua_pushinteger(L, sIntraSearchP);
            lua_pushinteger(L, sNonIntraSearchP);
            lua_pushinteger(L, sIntraSearchQ);
            lua_pushinteger(L, sNonIntraSearchQ);
            lua_call(L, 6, 0);
			break;
		}
		break;
	default:
		break;
	}
    return 0;
}

void luat_mobile_event_cb(LUAT_MOBILE_EVENT_E event, uint8_t index, uint8_t status, void* ptr) {
#if defined LUAT_USE_VOLTE
		switch (event){
    case LUAT_MOBILE_EVENT_CC:
        switch(status){
        case LUAT_MOBILE_CC_SPEECH_START:
        #ifndef LUAT_USE_AUDIO_V2
        	luat_cc_start_speech(index+1);
        #endif
            break;
        case LUAT_MOBILE_CC_PLAY:
        	luat_cc_play_tone(index);
            break;
        }
        break;
    default:
        break;
	}
#endif
#if defined LUAT_USE_AIRLINK_EXEC_MOBILE
    luat_airlink_mobile_event_callback(event, index, status, ptr);
#endif
#ifdef LUAT_USE_CC_PCM_BRIDGE
    if (event == LUAT_MOBILE_EVENT_CC && luat_cc_pcm_selected())
        ptr = (void *)(uintptr_t)luat_cc_pcm_session();
#endif
    rtos_msg_t msg = {
        .handler = l_mobile_event_handle,
        .arg1 = event,
        .arg2 = (index << 8) + status ,
        .ptr = ptr
    };
    luat_msgbus_put(&msg, 0);
}






