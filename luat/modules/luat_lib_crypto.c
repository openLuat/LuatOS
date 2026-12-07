
/*
@module  crypto
@summary 加解密和hash函数
@version 1.0
@date    2020.07.03
@demo crypto
@tag LUAT_USE_CRYPTO
*/
#include "luat_base.h"
#include "luat_crypto.h"
#include "luat_mem.h"
#include "luat_str.h"
#include <time.h>
#include "luat_zbuff.h"
#include "luat_str.h"
#include "luat_fs.h"

#define LUAT_LOG_TAG "crypto"
#define LUAT_CRYPTO_TYPE "crypto"
#include "luat_log.h"

/**
计算md5值
@api crypto.md5(str)
@string 需要计算的字符串
@return string 计算得出的md5值的hex字符串
@usage
-- 计算字符串"abc"的md5
log.info("md5", crypto.md5("abc"))
 */
static int l_crypto_md5(lua_State *L) {
    size_t size = 0;
    const char* str = luaL_checklstring(L, 1, &size);
    char tmp[32] = {0};
    char dst[33] = {0};
    if (luat_crypto_md5_simple(str, size, tmp) == 0) {
        luat_str_tohex(tmp, 16, dst);
        lua_pushlstring(L, dst, 32);
        return 1;
    }
    return 0;
}

/**
计算hmac_md5值
@api crypto.hmac_md5(str, key)
@string 需要计算的字符串
@string 密钥
@return string 计算得出的hmac_md5值的hex字符串
@usage
-- 计算字符串"abc"的hmac_md5
log.info("hmac_md5", crypto.hmac_md5("abc", "1234567890"))
 */
static int l_crypto_hmac_md5(lua_State *L) {
    size_t str_size = 0;
    size_t key_size = 0;
    const char* str = luaL_checklstring(L, 1, &str_size);
    const char* key = luaL_checklstring(L, 2, &key_size);
    char tmp[32] = {0};
    char dst[33] = {0};
    if (luat_crypto_hmac_md5_simple(str, str_size, key, key_size, tmp) == 0) {
        luat_str_tohex(tmp, 16, dst);
        lua_pushlstring(L, dst, 32);
        return 1;
    }
    return 0;
}

/**
计算sha1值
@api crypto.sha1(str)
@string 需要计算的字符串
@return string 计算得出的sha1值的hex字符串
@usage
-- 计算字符串"abc"的sha1
log.info("sha1", crypto.sha1("abc"))
 */
static int l_crypto_sha1(lua_State *L) {
    size_t size = 0;
    const char* str = luaL_checklstring(L, 1, &size);
    char tmp[40] = {0};
    char dst[41] = {0};
    if (luat_crypto_sha1_simple(str, size, tmp) == 0) {
        luat_str_tohex(tmp, 20, dst);
        lua_pushlstring(L, dst, 40);
        return 1;
    }
    return 0;
}

/**
计算hmac_sha1值
@api crypto.hmac_sha1(str, key)
@string 需要计算的字符串
@string 密钥
@return string 计算得出的hmac_sha1值的hex字符串
@usage
-- 计算字符串"abc"的hmac_sha1
log.info("hmac_sha1", crypto.hmac_sha1("abc", "1234567890"))
 */
static int l_crypto_hmac_sha1(lua_State *L) {
    size_t str_size = 0;
    size_t key_size = 0;
    const char* str = luaL_checklstring(L, 1, &str_size);
    const char* key = luaL_checklstring(L, 2, &key_size);
    char tmp[40] = {0};
    char dst[41] = {0};
    if (luat_crypto_hmac_sha1_simple(str, str_size, key, key_size, tmp) == 0) {
        luat_str_tohex(tmp, 20, dst);
        lua_pushlstring(L, dst, 40);
        return 1;
    }
    return 0;
}


/**
计算sha256值
@api crypto.sha256(str)
@string 需要计算的字符串
@return string 计算得出的sha256值的hex字符串
@usage
-- 计算字符串"abc"的sha256
log.info("sha256", crypto.sha256("abc"))
 */
static int l_crypto_sha256(lua_State *L) {
    size_t size = 0;
    const char* str = luaL_checklstring(L, 1, &size);
    char tmp[64] = {0};
    char dst[65] = {0};
    if (luat_crypto_sha256_simple(str, size, tmp) == 0) {
        luat_str_tohex(tmp, 32, dst);
        lua_pushlstring(L, dst, 64);
        return 1;
    }
    return 0;
}

/**
计算hmac_sha256值
@api crypto.hmac_sha256(str, key)
@string 需要计算的字符串
@string 密钥
@return string 计算得出的hmac_sha256值的hex字符串
@usage
-- 计算字符串"abc"的hmac_sha256
log.info("hmac_sha256", crypto.hmac_sha256("abc", "1234567890"))
 */
static int l_crypto_hmac_sha256(lua_State *L) {
    size_t str_size = 0;
    size_t key_size = 0;
    const char* str = luaL_checklstring(L, 1, &str_size);
    const char* key = luaL_checklstring(L, 2, &key_size);
    char tmp[64] = {0};
    char dst[65] = {0};

    if (key_size > 64) {
        luat_crypto_sha256_simple(key, key_size, dst);
        key = (const char*)dst;
        key_size = 32;  /* SHA-256 output is 32 bytes */
    }

    if (luat_crypto_hmac_sha256_simple(str, str_size, key, key_size, tmp) == 0) {
        luat_str_tohex(tmp, 32, dst);
        lua_pushlstring(L, dst, 64);
        return 1;
    }
    return 0;
}

//---

/**
计算sha512值
@api crypto.sha512(str)
@string 需要计算的字符串
@return string 计算得出的sha512值的hex字符串
@usage
-- 计算字符串"abc"的sha512
log.info("sha512", crypto.sha512("abc"))
 */
static int l_crypto_sha512(lua_State *L) {
    size_t size = 0;
    const char* str = luaL_checklstring(L, 1, &size);
    char tmp[128] = {0};
    char dst[129] = {0};
    if (luat_crypto_sha512_simple(str, size, tmp) == 0) {
        luat_str_tohex(tmp, 64, dst);
        lua_pushlstring(L, dst, 128);
        return 1;
    }
    return 0;
}

/**
计算hmac_sha512值
@api crypto.hmac_sha512(str, key)
@string 需要计算的字符串
@string 密钥
@return string 计算得出的hmac_sha512值的hex字符串
@usage
-- 计算字符串"abc"的hmac_sha512
log.info("hmac_sha512", crypto.hmac_sha512("abc", "1234567890"))
 */
static int l_crypto_hmac_sha512(lua_State *L) {
    size_t str_size = 0;
    size_t key_size = 0;
    const char* str = luaL_checklstring(L, 1, &str_size);
    const char* key = luaL_checklstring(L, 2, &key_size);
    char tmp[128] = {0};
    char dst[129] = {0};

    if (key_size > 128) {
        luat_crypto_sha512_simple(key, key_size, dst);
        key = (const char*)dst;
        key_size = 64;  /* SHA-512 output is 64 bytes */
    }

    if (luat_crypto_hmac_sha512_simple(str, str_size, key, key_size, tmp) == 0) {
        luat_str_tohex(tmp, 64, dst);
        lua_pushlstring(L, dst, 128);
        return 1;
    }
    return 0;
}

int l_crypto_cipher_xxx(lua_State *L, uint8_t flags) {
    luat_crypto_cipher_ctx_t cctx = {0};
    cctx.cipher = luaL_optlstring(L, 1, "AES-128-ECB", &cctx.cipher_size);
    cctx.pad = luaL_optlstring(L, 2, "PKCS7", &cctx.pad_size);
    cctx.str = luaL_checklstring(L, 3, &cctx.str_size);
    cctx.key = luaL_checklstring(L, 4, &cctx.key_size);
    cctx.iv = luaL_optlstring(L, 5, "", &cctx.iv_size);
    cctx.flags = flags;

    // 加密: 第 6 个参数是 AAD(附加认证数据), 可选
    // 解密: 第 6 个参数是 tag, 第 7 个参数是 AAD, 均可选
    // 传了 tag 就必须校验, 校验不过要返回失败, 不能把乱码当明文返回
    if (flags & 0x1) {
        cctx.aad = luaL_optlstring(L, 6, NULL, &cctx.aad_size);
    }
    else {
        size_t tag_size = 0;
        const char* tag = luaL_optlstring(L, 6, NULL, &tag_size);
        if (tag && tag_size > 0) {
            if (tag_size > sizeof(cctx.tag)) {
                return luaL_error(L, "invalid tag size %d, should be 1~%d", (int)tag_size, (int)sizeof(cctx.tag));
            }
            memcpy(cctx.tag, tag, tag_size);
            cctx.tag_len = (uint8_t)tag_size;
        }
        cctx.aad = luaL_optlstring(L, 7, NULL, &cctx.aad_size);
    }

    luaL_Buffer buff;
    luaL_buffinitsize(L, &buff, cctx.str_size + 32); // 预分配空间
    cctx.outbuff = buff.b;

    int ret = luat_crypto_cipher_xxx(&cctx);
    if (ret) {
        // 失败(含 GCM tag 校验失败)一律返回 nil + 错误码, 不返回半成品数据
        lua_pushnil(L);
        lua_pushinteger(L, ret);
        return 2;
    }
    luaL_pushresultsize(&buff, cctx.outlen);
    if (cctx.tag_len > 0 && (cctx.flags & 0x1)) {
        lua_pushlstring(L, (const char*)cctx.tag, cctx.tag_len);
        return 2;
    }
    else {
        return 1;
    }
}

/**
对称加密
@api crypto.cipher_encrypt(type, padding, str, key, iv, aad)
@string 算法名称, 例如 AES-128-ECB/AES-128-CBC, 可查阅crypto.cipher_list()
@string 对齐方式, 支持PKCS7/ZERO/ONE_AND_ZEROS/ZEROS_AND_LEN/NONE
@string 需要加密的数据
@string 密钥,需要对应算法的密钥长度
@string IV值, 非ECB算法需要
@string GCM/CCM/ChaCha20-Poly1305 模式下的附加认证数据(AAD), 可选参数, 不传等同于标准 GCM 的空 AAD
@return string 加密后的字符串
@return string GCM模式下的tag值, 可选返回
@usage
-- 计算AES
local data = crypto.cipher_encrypt("AES-128-ECB", "PKCS7", "1234567890123456", "1234567890123456")
local data2 = crypto.cipher_encrypt("AES-128-CBC", "PKCS7", "1234567890123456", "1234567890123456", "1234567890666666")
-- GCM, 不带 AAD
local cipher, tag = crypto.cipher_encrypt("AES-128-GCM", "NONE", "hello", "0123456789abcdef", "abcdef9876543210")
-- GCM, 带 AAD
local cipher2, tag2 = crypto.cipher_encrypt("AES-128-GCM", "NONE", "hello", "0123456789abcdef", "abcdef9876543210", "header")
 */
int l_crypto_cipher_encrypt(lua_State *L) {
    return l_crypto_cipher_xxx(L, 1);
}
/**
对称解密
@api crypto.cipher_decrypt(type, padding, str, key, iv, tag, aad)
@string 算法名称, 例如 AES-128-ECB/AES-128-CBC, 可查阅crypto.cipher_list()
@string 对齐方式, 支持PKCS7/ZERO/ONE_AND_ZEROS/ZEROS_AND_LEN/NONE
@string 需要解密的数据
@string 密钥,需要对应算法的密钥长度
@string IV值, 非ECB算法需要
@string GCM/CCM/ChaCha20-Poly1305 模式下的认证标签(tag), 可选参数; 传了就必须校验通过才返回明文
@string GCM/CCM/ChaCha20-Poly1305 模式下的附加认证数据(AAD), 可选参数, 不传等同于空 AAD
@return string 解密后的字符串, 失败时返回nil
@return int 失败时的错误码(成功时不返回)
@usage
-- 用AES加密,然后用AES解密
local data = crypto.cipher_encrypt("AES-128-ECB", "PKCS7", "1234567890123456", "1234567890123456")
local data2 = crypto.cipher_decrypt("AES-128-ECB", "PKCS7", data, "1234567890123456")
-- data的hex为 757CCD0CDC5C90EADBEEECF638DD0000
-- data2的值为 1234567890123456
-- GCM 解密, 密钥或 tag 不对时返回 nil, err
local plain, err = crypto.cipher_decrypt("AES-128-GCM", "NONE", cipher, "0123456789abcdef", "abcdef9876543210", tag)
 */
int l_crypto_cipher_decrypt(lua_State *L) {
    return l_crypto_cipher_xxx(L, 0);
}


typedef struct{
    const char *name;   //参数模型
    uint16_t crc16_polynomial;   //多项式
    uint16_t initial_value;  //初始值
    uint16_t finally_data;  //结果异或值
    uint8_t input_reverse; //输入数据反转
    uint8_t output_reverse; //输出数据反转
} crc16method;

static const crc16method crc16method_table[] = 
{
    {(const char*)"IBM", 0x8005, 0x0000, 0x0000, 1, 0},
    {(const char*)"MAXIM", 0x8005, 0x0000, 0xffff, 1, 0}, 
    {(const char*)"USB", 0x8005, 0xffff, 0xffff, 1, 0}, 
    {(const char*)"MODBUS", 0x8005, 0xffff, 0x0000, 1, 0}, 
    {(const char*)"CCITT", 0x1021, 0x0000, 0x0000, 1, 0}, 
    {(const char*)"CCITT-FALSE", 0x1021, 0xffff, 0x0000, 0, 0}, 
    {(const char*)"X25", 0x1021, 0xffff, 0xffff, 1, 0}, 
    {(const char*)"XMODEM", 0x1021, 0x0000,0x0000, 0, 0}, 
    {(const char*)"DNP", 0x3D65, 0x0000, 0xffff, 1, 0},
    {(const char*)"USER-DEFINED", 0x0000, 0x0000,0x0000, 0, 0},
};

static inline void InvertUint16(uint16_t *dBuf,uint16_t *srcBuf)  
{  
    int i;  
    uint16_t tmp[4];  
    tmp[0] = 0;  
    for(i=0;i< 16;i++)  
    {  
      if(srcBuf[0]& (1 << i))  
        tmp[0]|=1<<(15 - i);  
    }  
    dBuf[0] = tmp[0];  
} 

/**
计算CRC16
@api crypto.crc16(method, data, poly, initial, finally, inReversem, outReverse)
@string CRC16模式（"IBM","MAXIM","USB","MODBUS","CCITT","CCITT-FALSE","X25","XMODEM","DNP","USER-DEFINED"）
@string 字符串或者zbuff对象
@int poly值,默认0x0000,范围0-0xFFFF
@int initial值,默认0x0000,范围0-0xFFFF
@int finally值,默认0x0000,范围0-0xFFFF
@int 输入反转,1反转,默认0不反转
@int 输出反转,1反转,默认0不反转
@return int 对应的CRC16值
@usage
-- 计算字符串的CRC16
local crc = crypto.crc16("dfadfasfdsafdasf")
-- 使用zbuff时,会计算used之后的全部数据,建议使用前seek(0)
local zbuff = zbuff.create("dfadfasfdsafdasf")
zbuff:seek(0)
crc = crypto.crc16(zbuff)
 */
static int l_crypto_crc16(lua_State *L)
{
    size_t inputlen = 0;
    const unsigned char *inputData = NULL;
    const char  *inputmethod = (const char*)luaL_checkstring(L, 1);
    uint16_t poly_default = 0x0000;
    uint16_t initial_default = 0x0000;
    uint16_t finally_default = 0x0000;
    uint16_t in_reverse = 0;
    uint16_t out_reverse = 0;
    if(lua_isuserdata(L, 2))
    {
        luat_zbuff_t *buff = ((luat_zbuff_t *)luaL_checkudata(L, 2, LUAT_ZBUFF_TYPE));
        inputlen = buff->len - buff->cursor;
        inputData = (const unsigned char *)(buff->addr + buff->cursor);
    }else{
        inputData = (const unsigned char*)lua_tolstring(L,2,&inputlen);
    }    
    for (int i = 0; i < sizeof(crc16method_table)/sizeof(crc16method_table[0]); i++)
    {
        if (strcmp(crc16method_table[i].name, inputmethod) == 0)
        {
            poly_default = crc16method_table[i].crc16_polynomial;
            initial_default = crc16method_table[i].initial_value;
            finally_default = crc16method_table[i].finally_data;
            in_reverse = crc16method_table[i].input_reverse;
            out_reverse = crc16method_table[i].output_reverse;
        }
    }
    uint16_t poly = (uint16_t)luaL_optnumber(L,3,poly_default);
    uint16_t initial = (uint16_t)luaL_optnumber(L,4,initial_default);
    uint16_t finally = (uint16_t)luaL_optnumber(L,5,finally_default);
    uint8_t inReverse = (uint8_t)luaL_optnumber(L,6,in_reverse);
    uint8_t outReverse = (uint8_t)luaL_optnumber(L,7,out_reverse);
    
    uint16_t crc16 = luat_crc16(inputData, inputlen, initial, finally, poly, inReverse);
    if (outReverse)
    {
        uint16_t out = 0;
        InvertUint16(&out, &crc16);
        crc16 = out;
    }
    lua_pushinteger(L, crc16);
    return 1;
}

/**
直接计算modbus的crc16值
@api crypto.crc16_modbus(data, start)
@string 数据
@int 初始化值,默认0xFFFF
@return int 对应的CRC16值
@usage
-- 计算CRC16 modbus
local crc = crypto.crc16_modbus(data)
-- 2023.11.06 新增初始值设置
crc = crypto.crc16_modbus(data, 0xFFFF)
 */
static int l_crypto_crc16_modbus(lua_State *L)
{
    size_t len = 0;
    const unsigned char *inputData = (const unsigned char*)luaL_checklstring(L, 1, &len);
    // uint16_t crc_init = (uint16_t)luaL_optinteger(L, 2, 0xFFFF);

    lua_pushinteger(L, luat_crc16_modbus(inputData, len));
    return 1;
}

/**
计算crc32值
@api crypto.crc32(data, start, poly, endv)
@string 数据
@int 初始化值,默认0xFFFFFFFF
@int crc多项式，可选，默认0x04C11DB7
@int 结束值,可选，默认0xFFFFFFFF，计算结果异或结束值才是最终输出值
@return int 对应的CRC32值
@usage
-- 计算CRC32
local crc = crypto.crc32(data)
-- start和poly可选, 是 2025.4.14 新增的参数
local crc = crypto.crc32(data, 0xFFFFFFFF, 0x04C11DB7, 0xFFFFFFFF) --等同于crypto.crc32(data)
 */
static int l_crypto_crc32(lua_State *L)
{
    size_t len = 0;
    const unsigned char *inputData = (const unsigned char*)luaL_checklstring(L, 1, &len);
	uint32_t start = (uint32_t)luaL_optinteger(L, 2, 0xffffffff);
	uint32_t poly = (uint32_t)luaL_optinteger(L, 3, 0x04C11DB7);
	uint32_t end = (uint32_t)luaL_optinteger(L, 4, 0xffffffff);
    lua_pushinteger(L, luat_crc32(inputData, len, start, poly) ^ end);
    return 1;
}

/**
计算crc8值
@api crypto.crc8(data, poly, start, revert)
@string 数据
@int crc多项式，可选，如果不写，将忽略除了数据外所有参数
@int crc初始值，可选，默认0
@boolean 是否需要逆序处理，默认否
@return int 对应的CRC8值
@usage
-- 计算CRC8
local crc = crypto.crc8(data)
local crc = crypto.crc8(data, 0x31, 0xff, false)
 */
static int l_crypto_crc8(lua_State *L)
{
    size_t len = 0; 
    const unsigned char *inputData = (const unsigned char*)luaL_checklstring(L, 1, &len);
    if (!lua_isinteger(L, 2)) {
        lua_pushinteger(L, luat_crc8(inputData, len, 0x00, 0x07, 0));//poly默认值0x0000
    } else {
    	uint8_t poly = (uint8_t)lua_tointeger(L, 2);
    	uint8_t start = (uint8_t)luaL_optinteger(L, 3, 0);
    	uint8_t is_rev = 0;
    	if (lua_isboolean(L, 4)) {
    		is_rev = (uint8_t)lua_toboolean(L, 4);
    	}
		lua_pushinteger(L, luat_crc8(inputData, len, start, poly, is_rev));
    }
    return 1; 
}


/**
计算crc7值
@api crypto.crc7(data, poly, start)
@string 数据
@int crc多项式，可选，默认0xE5
@int crc初始值，可选，默认0x00
@return int 对应的CRC7值
@usage
-- 计算CRC7, 本API于2023.10.07新增
local crc = crypto.crc7(data)
local crc = crypto.crc7(data, 0x31, 0xff)
 */
static int l_crypto_crc7(lua_State* L) {
    size_t len = 0;
    const unsigned char *inputData = (const unsigned char*)luaL_checklstring(L, 1, &len);
    unsigned char poly = (unsigned char)luaL_optinteger(L, 2, 0xe5);
    unsigned char start = (unsigned char)luaL_optinteger(L, 3, 0);
    unsigned char result = luat_crc7(inputData, len, poly, start);
    lua_pushinteger(L, result);
    return 1;
}

/**
生成真随机数
@api crypto.trng(len)
@int 数据长度
@return string 指定随机数字符串
@usage
-- 生成32位随机数ir
local r = crypto.trng(4)
local _, ir = pack.unpack(r, "I")
 */
static int l_crypto_trng(lua_State *L) {
    int ret = 0;
    size_t len = luaL_checkinteger(L, 1);
    if (len < 1) {
        return 0;
    }
    if (len > 128)
        len = 128;
    char buff[128];
    ret = luat_crypto_trng(buff, len);
    if(ret ==0){
        lua_pushlstring(L, buff, len);
        return 1;
    }
    return 0;
}

/**
计算TOTP动态密码的结果
@api crypto.totp(secret,time)
@string 网站提供的密钥（就是BASE32编码后的结果）
@int 可选，时间戳，默认当前时间
@return int 计算得出的六位数结果 计算失败返回nil
@usage
--使用当前系统时间计算
local otp = crypto.totp("asdfassdfasdfass")
 */
static int l_crypto_totp(lua_State *L) {
    size_t len = 0;
    const char* secret_base32 = luaL_checklstring(L,1,&len);

    char * secret = (char *)luat_heap_malloc(len+1);
    if (secret == NULL) {
        LLOGE("out of memory when malloc secret");
        return 0;
    }
    int dlen = luat_str_base32_decode((const uint8_t * )secret_base32,(uint8_t*)secret,len+1);
    if (dlen < 0) {
        luat_heap_free(secret);
        return luaL_error(L, "invalid base32 secret");
    }
    len = (size_t)dlen;

    uint64_t t = 0;
    if (lua_isinteger(L, 2)) {
        t = (uint64_t)(luaL_checkinteger(L, 2))/30;
    }
    else {
        t = (uint64_t)(time(NULL)/30);
    }
    uint8_t data[sizeof(uint64_t)] = {0};
    for(size_t i=0;i<sizeof(uint64_t);i++)
        data[sizeof(uint64_t)-1-i] = *(((uint8_t*)&t)+i);
    uint8_t hmac[20] = {0};
    int ret = luat_crypto_hmac_sha1_simple((const char *)data, sizeof(data), (const char *)secret, len, hmac);
    luat_heap_free(secret);
    if(ret == 0)
    {
        uint8_t offset = hmac[19] & 0x0f;
        uint32_t r = (
                        ((uint32_t)((hmac[offset + 0] & 0x7f)) << 24) |
                        ((uint32_t)((hmac[offset + 1] & 0xff)) << 16) |
                        ((uint32_t)((hmac[offset + 2] & 0xff)) << 8) |
                        ((uint32_t)(hmac[offset + 3] & 0xff))
                    ) % 1000000;
        lua_pushinteger(L,r);
        return 1;
    }
    return 0;
}

/**
将数据进行base64编码
@api crypto.base64_encode(data)
@string 待编码的数据
@return string 编码后的数据
@usage
-- 本函数与 string.toBase64 是同一个
local data = "123"
local bdata = crypto.base64_encode(data)
log.info("base64", "encode", data, bdata)
data = crypto.base64_decode(data)
log.info("base64", "decode", data, bdata)
 */
int l_str_toBase64(lua_State *L);

/**
将数据进行base64解码
@api crypto.base64_decode(data)
@string 待解码的数据
@return string 解码后的数据
@usage
-- 本函数与 string.fromBase64 是同一个
local data = "123"
local bdata = crypto.base64_encode(data)
log.info("base64", "encode", data, bdata)
data = crypto.base64_decode(data)
log.info("base64", "decode", data, bdata)
 */
int l_str_fromBase64(lua_State *L);

/**
获取当前固件支持的cipher列表
@api crypto.cipher_list()
@return table 本固件支持的cipher列表,字符串数组
@usage
-- 本API于2022.07.27添加
local ciphers = crypto.cipher_list()
if ciphers then
    log.info("crypto", "ciphers list", json.encode(ciphers))
end
 */
int l_crypto_cipher_list(lua_State *L) {
    const char* list[64] = {0};
    size_t len = 64;
    lua_newtable(L);
    int ret = luat_crypto_cipher_list(list, &len);
    if (ret == 0) {
        for (size_t i = 0; i < len; i++){
            lua_pushstring(L, list[i]);
            lua_seti(L, -2, i + 1);
        }
    }
    else {
        LLOGD("bsp not support cipher_list");
    }
    return 1;
}

/**
获取当前固件支持的cipher suites列表
@api crypto.cipher_suites()
@return table 本固件支持的cipher suites列表,字符串数组
@usage
-- 本API于2022.11.16添加
local suites = crypto.cipher_suites()
if suites then
    log.info("crypto", "ciphers suites", json.encode(suites))
end
 */
int l_crypto_cipher_suites(lua_State *L) {
    const char* list[128] = {0};
    size_t len = 128;
    lua_newtable(L);
    int ret = luat_crypto_cipher_suites(list, &len);
    if (ret == 0) {
        for (size_t i = 0; i < len; i++){
            lua_pushstring(L, list[i]);
            lua_seti(L, -2, i + 1);
        }
    }
    else {
        LLOGD("bsp not support cipher_suites");
    }
    return 1;
}

/**
计算文件的hash值(md5/sha1/sha256及hmac形式)
@api crypto.md_file(tp, path, hmac)
@string hash类型, 大小字母, 例如 "MD5" "SHA1" "SHA256"
@string 文件路径, 例如 /luadb/logo.jpg
@string hmac值,可选
@return string HEX过的hash值,若失败会无返回值
@usage

-- 无hmac的hash值
log.info("md5", crypto.md_file("MD5", "/luadb/logo.jpg"))
log.info("sha1", crypto.md_file("SHA1", "/luadb/logo.jpg"))
log.info("sha256", crypto.md_file("SHA256", "/luadb/logo.jpg"))

-- 带hmac的hash值
log.info("hmac_md5", crypto.md_file("MD5", "/luadb/logo.jpg", "123456"))
log.info("hmac_sha1", crypto.md_file("SHA1", "/luadb/logo.jpg", "123456"))
log.info("hmac_sha256", crypto.md_file("SHA256", "/luadb/logo.jpg", "123456"))
 */
static int l_crypto_md_file(lua_State *L) {
    size_t key_len = 0;
    size_t path_size = 0;
    const char* key = NULL;
    const char *md = luaL_checkstring(L, 1);
    const char* path = luaL_checklstring(L, 2, &path_size);
    if (path_size < 2)
        return 0;
    if (lua_type(L, 3) == LUA_TSTRING) {
        key = luaL_checklstring(L, 3, &key_len);
    }
    char buff[129] = {0};
    char output[64];

    int ret = luat_crypto_md_file(md, output, key, key_len, path);
    if (ret < 1) {
        return 0;
    }

    luat_str_tohex(output, ret, buff);
    lua_pushlstring(L, buff, ret *2);
    return 1;
}

/**
计算数据的hash值(md5/sha1/sha256及hmac形式)
@api crypto.md(tp, data, hmac)
@string hash类型, 大小字母, 例如 "MD5" "SHA1" "SHA256"
@string 待处理的数据
@string hmac值,可选
@return string HEX过的hash值,若失败会无返回值
@usage

-- 无hmac的hash值
log.info("md5", crypto.md("MD5", "1234567890"))
log.info("sha1", crypto.md("SHA1", "1234567890"))
log.info("sha256", crypto.md("SHA256", "1234567890"))

-- 带hmac的hash值
log.info("hmac_md5", crypto.md("MD5", "1234567890", "123456"))
log.info("hmac_sha1", crypto.md("SHA1", "1234567890", "123456"))
log.info("hmac_sha256", crypto.md("SHA256", "1234567890", "123456"))
 */
static int l_crypto_md(lua_State *L) {
    size_t key_len = 0;
    size_t data_size = 0;
    const char* key = NULL;
    const char *md = luaL_checkstring(L, 1);
    const char* data = luaL_checklstring(L, 2, &data_size);
    if (lua_type(L, 3) == LUA_TSTRING) {
        key = luaL_checklstring(L, 3, &key_len);
    }
    char buff[129] = {0};
    char output[64];

    int ret = luat_crypto_md_v2(md, data, data_size, output, key, key_len);
    if (ret < 1) {
        LLOGE("luat_crypto_md return %d", ret);
        return 0;
    }

    luat_str_tohex(output, ret, buff);
    lua_pushlstring(L, buff, ret *2);
    return 1;
}

/*
创建流式hash用的stream
@api crypto.hash_init(tp, hmac)
@string hash类型, 大写字母, 例如 "MD5" "SHA1" "SHA256"
@string hmac值，可选
@return userdata 成功返回一个数据结构,否则返回nil
@usage
-- 无hmac的hash stream
local md5_stream = crypto.hash_init("MD5")
local sha1_stream = crypto.hash_init("SHA1")
local sha256_stream = crypto.hash_init("SHA256")

-- 带hmac的hash stream
local md5_stream = crypto.hash_init("MD5", "123456")
local sha1_stream = crypto.hash_init("SHA1", "123456")
local sha256_stream = crypto.hash_init("SHA256", "123456")
*/
static int l_crypt_hash_init(lua_State *L) {
    luat_crypt_stream_t *stream = (luat_crypt_stream_t *)lua_newuserdata(L, sizeof(luat_crypt_stream_t));
    if(stream == NULL) {
        return 0;
    } else {
        memset(stream, 0x00, sizeof(luat_crypt_stream_t));
        const char* key = NULL;
        const char* md = luaL_checkstring(L, 1);
        if(lua_type(L, 2) == LUA_TSTRING) {
            key = luaL_checklstring(L, 2, &(stream->key_len));
        }
        int ret = luat_crypto_md_init(md, key, stream);
        if (ret < 0) {
            return 0;
        } else {
            luaL_setmetatable(L, LUAT_CRYPTO_TYPE);
        }
    }
    return 1;
}

/*
流式hash更新数据
@api crypto.hash_update(stream, data)
@userdata crypto.hash_init()创建的stream, 必选
@string 待计算的数据,必选
@return nil 无返回值
@usage
crypto.hash_update(stream, "OK")
*/
static int l_crypt_hash_update(lua_State *L) {
    luat_crypt_stream_t *stream = (luat_crypt_stream_t *)luaL_checkudata(L, 1, LUAT_CRYPTO_TYPE);
    size_t data_len = 0;
    const char *data = luaL_checklstring(L, 2, &data_len);
    luat_crypto_md_update(data, data_len ,stream);
    return 0;
}

/*
获取流式hash校验值并释放创建的stream
@api crypto.hash_finish(stream)
@userdata crypto.hash_init()创建的stream,必选
@return string 成功返回计算得出的流式hash值的hex字符串，失败无返回
@usage
local hashResult = crypto.hash_finish(stream)
*/
static int l_crypt_hash_finish(lua_State *L) {
    luat_crypt_stream_t *stream = (luat_crypt_stream_t *)luaL_checkudata(L, 1, LUAT_CRYPTO_TYPE);
    char buff[129] = {0};
    char output[64];
    int ret = luat_crypto_md_finish(output, stream);
    //LLOGD("finish result %d", ret);
    if (ret < 1) {
        return 0;
    }
    luat_str_tohex(output, ret, buff);
    lua_pushlstring(L, buff, ret * 2);
    return 1;
}


/*
计算checksum校验和
@api crypto.checksum(data, mode)
@string 待计算的数据,必选
@int 模式,累加模式, 0 - 异或, 1 - 累加, 默认为0
@return int checksum值,校验和
@usage
-- 本函数在 2022.12.28 添加
-- 单纯计算checksum值
local ck = crypto.checksum("OK")
log.info("checksum", "ok", string.format("%02X", ck))
-- 第二个参数mode在2023.5.23日添加
*/
static int l_crypt_checksum(lua_State *L) {
    size_t len = 0;
    uint8_t checksum = 0x00;
    uint8_t tmp = 0;
    const char* sentence = luaL_checklstring(L, 1, &len);
    int mode = luaL_optinteger(L, 2, 0);
    // LLOGD("mode %d", mode);
    for (size_t i = 0; i < len; i++)
    {
        tmp = *sentence;
        if (mode == 1) {
            checksum += tmp;
        }
        else {
            checksum ^= tmp;
        }
        // LLOGD("> %02X > %02X", checksum, tmp);
        sentence ++;
    }
    lua_pushinteger(L, checksum);
    return 1;
}

/**
计算文件的CRC校验值
@api crypto.crc_file(mode, path, ...)
@string CRC模式, "crc32" 计算crc32, "crc8" 计算crc8, "crc16_modbus" 计算modbus crc16, 其他值作为crc16的method参数(IBM/MAXIM/USB/MODBUS/CCITT/CCITT-FALSE/X25/XMODEM/DNP/USER-DEFINED)
@string 文件路径
@return int CRC值,若文件不存在则无返回值
@usage
-- 计算文件的CRC32
local crc = crypto.crc_file("crc32", "/luadb/test.bin")
-- 计算文件的CRC32,自定义参数
local crc = crypto.crc_file("crc32", "/luadb/test.bin", 0xFFFFFFFF, 0x04C11DB7, 0xFFFFFFFF)
-- 计算文件的CRC16 MODBUS
local crc = crypto.crc_file("crc16_modbus", "/luadb/test.bin")
-- 计算文件的CRC16 IBM
local crc = crypto.crc_file("IBM", "/luadb/test.bin")
-- 计算文件的CRC8
local crc = crypto.crc_file("crc8", "/luadb/test.bin")
 */
static int l_crypto_crc_file(lua_State *L) {
    const char *mode = luaL_checkstring(L, 1);
    size_t path_size = 0;
    const char *path = luaL_checklstring(L, 2, &path_size);
    if (path_size < 2)
        return 0;

    FILE *fd = luat_fs_fopen(path, "rb");
    if (fd == NULL) {
        LLOGI("no such file %s", path);
        return 0;
    }

    uint8_t buff[512];
    int len = 0;

    if (strcmp(mode, "crc32") == 0 || strcmp(mode, "CRC32") == 0) {
        uint32_t start = (uint32_t)luaL_optinteger(L, 3, 0xffffffff);
        uint32_t poly  = (uint32_t)luaL_optinteger(L, 4, 0x04C11DB7);
        uint32_t end   = (uint32_t)luaL_optinteger(L, 5, 0xffffffff);
        uint32_t crc = start;
        while ((len = (int)luat_fs_fread(buff, 1, sizeof(buff), fd)) > 0) {
            crc = luat_crc32(buff, (uint32_t)len, crc, poly);
        }
        luat_fs_fclose(fd);
        lua_pushinteger(L, (lua_Integer)(crc ^ end));
    } else if (strcmp(mode, "crc8") == 0 || strcmp(mode, "CRC8") == 0) {
        uint8_t start      = (uint8_t)luaL_optinteger(L, 3, 0x00);
        uint8_t poly       = (uint8_t)luaL_optinteger(L, 4, 0x07);
        uint8_t is_reverse = (uint8_t)luaL_optinteger(L, 5, 0);
        uint8_t crc = start;
        while ((len = (int)luat_fs_fread(buff, 1, sizeof(buff), fd)) > 0) {
            crc = luat_crc8(buff, (uint32_t)len, crc, poly, is_reverse);
        }
        luat_fs_fclose(fd);
        lua_pushinteger(L, crc);
    } else {
        // CRC16: "crc16_modbus" maps to MODBUS params, others match crc16method_table
        uint16_t poly_default    = 0x0000;
        uint16_t initial_default = 0x0000;
        uint16_t finally_default = 0x0000;
        uint8_t  in_reverse      = 0;
        uint8_t  out_reverse     = 0;
        // "crc16_modbus" is equivalent to "MODBUS" in the table
        const char *lookup = (strcmp(mode, "crc16_modbus") == 0 || strcmp(mode, "CRC16_MODBUS") == 0) ? "MODBUS" : mode;
        for (int i = 0; i < (int)(sizeof(crc16method_table)/sizeof(crc16method_table[0])); i++) {
            if (strcmp(crc16method_table[i].name, lookup) == 0) {
                poly_default    = crc16method_table[i].crc16_polynomial;
                initial_default = crc16method_table[i].initial_value;
                finally_default = crc16method_table[i].finally_data;
                in_reverse      = crc16method_table[i].input_reverse;
                out_reverse     = crc16method_table[i].output_reverse;
                break;
            }
        }
        uint16_t poly      = (uint16_t)luaL_optnumber(L, 3, poly_default);
        uint16_t initial   = (uint16_t)luaL_optnumber(L, 4, initial_default);
        uint16_t finally   = (uint16_t)luaL_optnumber(L, 5, finally_default);
        uint8_t  inReverse = (uint8_t) luaL_optnumber(L, 6, in_reverse);
        uint8_t  outReverse= (uint8_t) luaL_optnumber(L, 7, out_reverse);
        // Process file in chunks; pass final=0 each iteration, apply XOR at the end
        uint16_t crc = initial;
        while ((len = (int)luat_fs_fread(buff, 1, sizeof(buff), fd)) > 0) {
            crc = luat_crc16(buff, (uint32_t)len, crc, 0x0000, poly, inReverse);
        }
        luat_fs_fclose(fd);
        crc ^= finally;
        if (outReverse) {
            uint16_t out = 0;
            InvertUint16(&out, &crc);
            crc = out;
        }
        lua_pushinteger(L, crc);
    }
    return 1;
}


/**
使用非对称密钥签名 (RSA/EC 等, 自动识别密钥类型)
@api crypto.pk_sign(md_type, hash, privkey, password)
@int    hash算法类型常量, 例如 crypto.MD_SHA256
@string 待签名的hash原始字节(非hex), 长度须与hash算法输出匹配
@string 私钥数据, 支持PEM格式(-----BEGIN...)和DER二进制两种
@string 私钥密码, 可选, 默认为空
@return string 签名结果(原始字节), 失败返回nil
@usage
-- RSA 签名示例
local hash = crypto.sha256("hello world"):fromHex()
local sig = crypto.pk_sign(crypto.MD_SHA256, hash, privkey_pem)
log.info("pk", "sign len", sig and #sig or 0)

-- EC 签名示例 (公钥为 SPKI 格式 "-----BEGIN PUBLIC KEY-----")
local hash = crypto.sha256("hello world"):fromHex()
local sig = crypto.pk_sign(crypto.MD_SHA256, hash, ec_privkey_pem)
log.info("pk", "ec sign len", sig and #sig or 0)
 */
static int l_crypto_pk_sign(lua_State *L) {
    int md_type = luaL_checkinteger(L, 1);
    size_t hash_len, key_len, pwd_len = 0;
    const uint8_t *hash  = (const uint8_t *)luaL_checklstring(L, 2, &hash_len);
    const uint8_t *key   = (const uint8_t *)luaL_checklstring(L, 3, &key_len);
    const char *password = NULL;
    if (lua_type(L, 4) == LUA_TSTRING) {
        password = luaL_checklstring(L, 4, &pwd_len);
    }
    uint8_t *sig = NULL;
    size_t sig_len = 0;
    int ret = luat_crypto_pk_sign(md_type, hash, hash_len,
                                   key, key_len,
                                   password, pwd_len,
                                   &sig, &sig_len);
    if (ret == 0 && sig != NULL) {
        lua_pushlstring(L, (const char *)sig, sig_len);
        luat_heap_free(sig);
        return 1;
    }
    return 0;
}

/**
使用非对称公钥验签 (RSA/EC 等, 自动识别密钥类型)
@api crypto.pk_verify(md_type, hash, pubkey, signature)
@int    hash算法类型常量, 例如 crypto.MD_SHA256
@string 待验证的hash原始字节(非hex)
@string 公钥数据, 支持PEM格式(-----BEGIN...)和DER二进制两种
  RSA: 支持 "-----BEGIN RSA PUBLIC KEY-----" 和 "-----BEGIN PUBLIC KEY-----"
  EC:  使用 "-----BEGIN PUBLIC KEY-----" (SPKI格式)
@string 签名数据(原始字节)
@return boolean 验签成功返回true, 失败返回false
@usage
-- RSA 验签示例
local hash = crypto.sha256("hello world"):fromHex()
local ok = crypto.pk_verify(crypto.MD_SHA256, hash, pubkey_pem, sig)
log.info("pk", "verify", ok)
 */
static int l_crypto_pk_verify(lua_State *L) {
    int md_type = luaL_checkinteger(L, 1);
    size_t hash_len, key_len, sig_len;
    const uint8_t *hash = (const uint8_t *)luaL_checklstring(L, 2, &hash_len);
    const uint8_t *key  = (const uint8_t *)luaL_checklstring(L, 3, &key_len);
    const uint8_t *sig  = (const uint8_t *)luaL_checklstring(L, 4, &sig_len);
    int ret = luat_crypto_pk_verify(md_type, hash, hash_len,
                                     key, key_len,
                                     sig, sig_len);
    lua_pushboolean(L, ret == 0);
    return 1;
}

/**
获取密钥类型字符串
@api crypto.pk_type(key, is_private)
@string 密钥数据, 支持PEM格式和DER二进制格式
@boolean 是否为私钥, true=私钥, false/nil=公钥
@return string 类型字符串("rsa"/"ec"/"ecdsa"/"ec_dh"等), 解析失败返回nil
@usage
local ktype = crypto.pk_type(pubkey_pem)            -- 公钥
local ktype = crypto.pk_type(privkey_pem, true)     -- 私钥
log.info("pk", "key type", ktype)
 */
static int l_crypto_pk_type(lua_State *L) {
    size_t key_len;
    const uint8_t *key  = (const uint8_t *)luaL_checklstring(L, 1, &key_len);
    int is_private = lua_toboolean(L, 2);
    const char *type_str = luat_crypto_pk_type(key, key_len, is_private);
    if (type_str) {
        lua_pushstring(L, type_str);
        return 1;
    }
    return 0;
}

/*
@api crypto.pk_generate(key_type, param)
@string key_type  密钥类型: "rsa" 或 "ec"
@string param     RSA时为位数字符串(如"2048"), EC时为曲线名(如"P-256"/"P-384"/"P-521"), 可省略使用默认值
@return string 私钥PEM字符串(成功时), 失败返回nil
@return string 公钥PEM字符串(成功时), 失败返回nil
@usage
-- 生成 RSA-2048 密钥对
local priv, pub = crypto.pk_generate("rsa", "2048")
-- 生成 EC P-256 密钥对
local priv, pub = crypto.pk_generate("ec", "P-256")
*/
static int l_crypto_pk_generate(lua_State *L) {
    const char *key_type = luaL_checkstring(L, 1);
    const char *param    = luaL_optstring(L, 2, "");
    uint8_t *priv_pem = NULL, *pub_pem = NULL;
    size_t   priv_len = 0,    pub_len  = 0;
    int ret = luat_crypto_pk_generate(key_type, param,
                                      &priv_pem, &priv_len,
                                      &pub_pem,  &pub_len);
    if (ret == 0 && priv_pem && pub_pem) {
        lua_pushlstring(L, (const char *)priv_pem, priv_len);
        lua_pushlstring(L, (const char *)pub_pem,  pub_len);
        luat_heap_free(priv_pem);
        luat_heap_free(pub_pem);
        return 2;
    }
    luat_heap_free(priv_pem);
    luat_heap_free(pub_pem);
    return 0;
}

#ifdef LUAT_USE_UTEST
extern int luat_crypto_utest(lua_State *L, const char *case_name);
static int l_crypto_utest(lua_State *L) {
    const char *case_name = luaL_optstring(L, 1, "sha1_known_vector");
    lua_pushboolean(L, luat_crypto_utest(L, case_name) == 0);
    return 1;
}
#endif

#include "rotable2.h"
static const rotable_Reg_t reg_crypto[] =
{
#ifdef LUAT_USE_CRYPTO_ASYNC
    { "modexp", ROREG_FUNC(luat_crypto_modexp_async)},
    { "pbkdf2_hmac_sha512", ROREG_FUNC(luat_crypto_pbkdf2_async)},
#endif
    { "md5" ,           ROREG_FUNC(l_crypto_md5            )},
    { "sha1" ,          ROREG_FUNC(l_crypto_sha1           )},
    { "sha256" ,        ROREG_FUNC(l_crypto_sha256         )},
    { "sha512" ,        ROREG_FUNC(l_crypto_sha512         )},
    { "hmac_md5" ,      ROREG_FUNC(l_crypto_hmac_md5       )},
    { "hmac_sha1" ,     ROREG_FUNC(l_crypto_hmac_sha1      )},
    { "hmac_sha256" ,   ROREG_FUNC(l_crypto_hmac_sha256    )},
    { "hmac_sha512" ,   ROREG_FUNC(l_crypto_hmac_sha512    )},
    { "cipher" ,        ROREG_FUNC(l_crypto_cipher_encrypt )},
    { "cipher_encrypt" ,ROREG_FUNC(l_crypto_cipher_encrypt )},
    { "cipher_decrypt" ,ROREG_FUNC(l_crypto_cipher_decrypt )},
    { "cipher_list" ,   ROREG_FUNC(l_crypto_cipher_list     )},
    { "cipher_suites",  ROREG_FUNC(l_crypto_cipher_suites)},
    { "crc16",          ROREG_FUNC(l_crypto_crc16          )},
    { "crc16_modbus",   ROREG_FUNC(l_crypto_crc16_modbus   )},
    { "crc32",          ROREG_FUNC(l_crypto_crc32          )},
    { "crc8",           ROREG_FUNC(l_crypto_crc8           )},
    { "crc7",           ROREG_FUNC(l_crypto_crc7           )},
    { "trng",           ROREG_FUNC(l_crypto_trng           )},
    { "totp",           ROREG_FUNC(l_crypto_totp           )},
    { "base64_encode",  ROREG_FUNC(l_str_toBase64)},
    { "base64_decode",  ROREG_FUNC(l_str_fromBase64)},
    { "md_file",        ROREG_FUNC(l_crypto_md_file)},
    { "md",             ROREG_FUNC(l_crypto_md)},
    { "checksum",       ROREG_FUNC(l_crypt_checksum)},
    { "hash_init",      ROREG_FUNC(l_crypt_hash_init)},
    { "hash_update",    ROREG_FUNC(l_crypt_hash_update)},
    { "hash_finish",    ROREG_FUNC(l_crypt_hash_finish)},
    { "crc_file",       ROREG_FUNC(l_crypto_crc_file)},
#ifdef LUAT_USE_UTEST
    { "utest",          ROREG_FUNC(l_crypto_utest)},
#endif
    #if !defined(TYPE_EC718PM) && !defined(LUAT_USE_CRYPTO_LITE)
    { "pk_sign",        ROREG_FUNC(l_crypto_pk_sign)},
    { "pk_verify",      ROREG_FUNC(l_crypto_pk_verify)},
    { "pk_type",        ROREG_FUNC(l_crypto_pk_type)},
    { "pk_generate",    ROREG_FUNC(l_crypto_pk_generate)},

    //@const MD_MD5 int MD5哈希类型常量,用于pk_sign/pk_verify
    { "MD_MD5",         ROREG_INT(LUAT_CRYPTO_MD_MD5)},
    //@const MD_SHA1 int SHA1哈希类型常量,用于pk_sign/pk_verify
    { "MD_SHA1",        ROREG_INT(LUAT_CRYPTO_MD_SHA1)},
    //@const MD_SHA224 int SHA224哈希类型常量,用于pk_sign/pk_verify
    { "MD_SHA224",      ROREG_INT(LUAT_CRYPTO_MD_SHA224)},
    //@const MD_SHA256 int SHA256哈希类型常量,用于pk_sign/pk_verify
    { "MD_SHA256",      ROREG_INT(LUAT_CRYPTO_MD_SHA256)},
    //@const MD_SHA384 int SHA384哈希类型常量,用于pk_sign/pk_verify
    { "MD_SHA384",      ROREG_INT(LUAT_CRYPTO_MD_SHA384)},
    //@const MD_SHA512 int SHA512哈希类型常量,用于pk_sign/pk_verify
    { "MD_SHA512",      ROREG_INT(LUAT_CRYPTO_MD_SHA512)},
    #endif

	{ NULL,             ROREG_INT(0) }
};

LUAMOD_API int luaopen_crypto( lua_State *L ) {
    luat_newlib2(L, reg_crypto);
    luaL_newmetatable(L, LUAT_CRYPTO_TYPE);
    lua_pop(L, 1);
    return 1;
}
