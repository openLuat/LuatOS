set_project("luac")
set_xmakever("3.0.4")

set_version("1.0.3", {build = "%Y%m%d%H%M"})
add_rules("mode.debug", "mode.release")

local unpack = table.unpack or unpack
local luatos = "../../"
-- Resolve path to luatos-ext-components with this priority:
--   1. LUATOS_EXT_ROOT env var — explicit override; recommended for git worktrees and CI.
--      e.g.  $env:LUATOS_EXT_ROOT = "D:/github/luatos-ext-components"
--   2. Relative ../../../luatos-ext-components — standard side-by-side checkout layout.
--   3. Worktree safety net: if <repo_root>/.git is a file (worktree indicator), walk up
--      one extra level relative to the main repo root.  This is a best-effort heuristic
--      and is NOT the primary resolution path.
local function find_ext_root()
    local env_val = os.getenv("LUATOS_EXT_ROOT")
    if env_val and env_val ~= "" then
        return path.absolute(env_val)
    end
    local candidate = path.absolute(path.join(os.scriptdir(), "../../../luatos-ext-components"))
    if os.isdir(candidate) then return candidate end
    -- Worktree safety net: .git is a file (not a directory) inside a worktree.
    local repo_root = path.absolute(path.join(os.scriptdir(), "../.."))
    if os.isfile(path.join(repo_root, ".git")) then
        local alt = path.absolute(path.join(repo_root, "../../../luatos-ext-components"))
        if os.isdir(alt) then return alt end
    end
    return candidate  -- xmake will emit a clear missing-file error if path is still wrong
end
local luatos_ext_root = find_ext_root()
-- 2表示mbedtls 2.18.x，3表示mbedtls 3.x，4表示mbedtls 4.x
local mbedtls_version = 3

-- Secure VoIP is enabled by default; allow SDES-only and plaintext-only builds.
local use_srtp = os.getenv("LUAT_USE_SRTP") ~= "n"
local use_dtls_srtp = use_srtp and os.getenv("LUAT_USE_DTLS_SRTP") ~= "n"
if use_srtp then add_defines("LUAT_USE_SRTP=1") end
if use_dtls_srtp then add_defines("LUAT_USE_DTLS_SRTP=1") end

local function env_enabled(name)
    return os.getenv(name) == "y"
end

-- POSIX pthreads（Windows 通过 pthreads4w 提供）
if is_host("windows") then
    add_requires("pthreads4w")
end

-- audio_v2 默认使用 SDL2 音频设备；GUI 构建同时复用该依赖。
add_requires("libsdl2")
add_packages("libsdl2")

local function thirdparty_file_options()
    if is_host("windows") then
        return {cflags = {"/W0"}, cxflags = {"/W0"}}
    end
    return {cflags = {"-w"}, cxflags = {"-w"}}
end

local function add_thirdparty_files(...)
    local options = thirdparty_file_options()
    for _, pattern in ipairs({...}) do
        add_files(pattern, options)
    end
end

-- gmssl 是裁剪过的 GmSSL 分支(缺 oid/x509/sha/base64/aes 等实现), ARM 固件靠
-- -ffunction-sections + --gc-sections 丢弃未引用代码; MSVC 没有等价能力(未引用函数里的
-- 未定义符号依然会 LNK2019), 所以这里只编译 Lua 绑定真正用到的 TU, 其余未引用函数引用的
-- 上游符号由 bsp/pc/port/gmssl/luat_gmssl_pc_stubs.c 兜底(PC 专用, 不影响固件)。
-- 强制先包含 stdlib.h: gmssl/mem.h 在 __LUATOS__ 下把 malloc/free 宏替换成 luat_heap_*,
-- 若 stdlib.h 在那之后才被包含, MSVC 会报 corecrt_malloc.h 里的 C2375 重定义错误。
local function gmssl_file_options()
    if is_host("windows") then
        return {cflags = {"/W0", "/FIstdlib.h"}, cxflags = {"/W0", "/FIstdlib.h"}}
    end
    return {cflags = {"-w", "-include", "stdlib.h"}, cxflags = {"-w", "-include", "stdlib.h"}}
end

-- Lua 绑定(gmssl.sm2*/sm3*/sm4*)用到的 gmssl 源码 + 它们的本地依赖
local gmssl_sources = {
    "sm2_alg.c", "sm2_key.c", "sm2_lib.c",                       -- SM2
    "sm3.c", "sm3_hmac.c",                                       -- SM3
    "sm4_common.c", "sm4_enc.c", "sm4_modes.c", "sm4_setkey.c",  -- SM4
    "gcm.c", "gf128.c", "block_cipher.c",                        -- sm4_modes 的 GCM 依赖
    "asn1.c", "hex.c", "rand.c",                                 -- 依赖
}

local function add_define_from_env(name)
    local value = os.getenv(name)
    if value and value ~= "" then
        add_defines(name .. "=" .. value)
    end
end

-- set_policy("build.optimization.lto", true)
-- set_warnings("all")
set_optimize("fastest")
-- set language: c11 and c++17
set_languages("gnu11", "cxx17")

-- 核心宏定义
add_defines("__LUATOS__", "__XMAKE_BUILD__")
-- mbedtls使用本地自定义配置
if mbedtls_version == 2 then
    add_defines("MBEDTLS_CONFIG_FILE=\"mbedtls_config_pc_mbedtls218.h\"")
elseif mbedtls_version == 4 then
    add_defines("MBEDTLS_CONFIG_FILE=\"mbedtls_config_pc_mbedtls4.h\"")
else
    add_defines("MBEDTLS_CONFIG_FILE=\"mbedtls_config_pc_mbedtls3.h\"")
end
-- coremark配置迭代数量
add_defines("ITERATIONS=300000")

if os.getenv("VM_64bit") == "1" then
    add_defines("LUAT_CONF_VM_64bit")
end

local use_gui = env_enabled("LUAT_USE_GUI")
local use_utest = env_enabled("LUAT_USE_UTEST")
if env_enabled("LUAT_USE_CRYPTO_ASYNC") then
    add_defines("LUAT_USE_CRYPTO_ASYNC=1")
end
if env_enabled("LUAT_USE_MOBILE_APDU_ASYNC") then
    add_defines("LUAT_USE_MOBILE_APDU_ASYNC=1")
end
local use_mgba = env_enabled("LUAT_USE_MGBA")

if use_gui then
    add_defines("LUAT_USE_GUI=1")
end
if use_utest then
    add_defines("LUAT_USE_UTEST=1")
end

if is_host("windows") then
    add_defines("LUAT_USE_WINDOWS")
    add_defines("_CRT_SECURE_NO_WARNINGS")
    add_cxflags("/utf-8")
    -- Enable C11 <stdatomic.h> for components that use atomic_int etc.
    -- (e.g. components/ndk/src/luat_ndk.c). MSVC requires this experimental flag
    -- because C11 atomics were opt-in until VS 2019 16.8 / MSVC 19.28.
    add_cflags("/experimental:c11atomics", {force = true})
    add_cxflags("/experimental:c11atomics", {force = true})
    add_includedirs("win32/include")
    add_files("win32/src/**.c")
elseif is_host("linux") then
    add_defines("LUA_USE_LINUX")
    add_defines("LUAT_CONF_USE_LIBSYS_SOURCE")
    add_cflags("-ffunction-sections -fdata-sections")
    add_cflags("-Wno-unused-parameter -Wno-unused-function -Wno-unused-variable")
    -- GCC 14+ 与 Clang 16+ 把下列诊断从警告提升为错误, 导致本仓库中大量既有代码
    -- 在较新的 Linux 工具链上无法编译(该组合不在上游 CI 覆盖范围内 —— CI 走 Windows/MSVC)。
    -- 这里降级回警告, 以恢复 Linux 下的可构建性。
    --
    -- 注意: 这是兜底而非修复。这些警告中确实夹杂真实缺陷, 例如
    --   components/multimedia/luat_lib_multimedia_audio.c 曾把函数指针的地址
    --   当作函数指针存储; components/camera 存在未声明函数调用。
    -- 建议后续逐项清理后再移除本兜底。
    add_cflags("-Wno-error=incompatible-pointer-types")
    add_cflags("-Wno-error=int-conversion")
    add_cflags("-Wno-error=implicit-function-declaration")
    add_ldflags("-Wl,--gc-sections")
elseif is_host("macos") then
    add_defines("LUA_USE_MACOSX")
end

add_includedirs("include",{public = true})
add_includedirs(luatos.."lua/include",{public = true})
add_includedirs(luatos.."luat/include",{public = true})
add_includedirs("port/posix",{public = true})


target("luatos-lua")

    -- 默认关闭；显式启用才装配 zenoh-pico 及 zenohpico 内建库。
    -- 1.9.0 核心源码已随 components/zenoh_pico/zenoh-pico 一起入库(只含嵌入式所需文件),
    -- ZENOH_PICO_ROOT 仅在需要用另一份 1.9.0 源码树做对照时才设置.
    if env_enabled("LUAT_USE_ZENOH_PICO") then
        local zp_component = path.absolute(path.join(os.scriptdir(), "../../components/zenoh_pico"))
        on_load(function(target)
            local root = os.getenv("ZENOH_PICO_ROOT")
            if root and root ~= "" then
                root = path.absolute(root)
                print("zenoh-pico: 使用外部源码树 " .. root)
            else
                root = path.join(zp_component, "zenoh-pico")
            end
            -- 源码可来自归档或仓库；构建不访问Git元数据或网络, 版本由 version.txt 核对.
            local version = io.readfile(path.join(root, "version.txt"))
            assert(version and version:gsub("%s+", "") == "1.9.0", "zenoh-pico must be 1.9.0 at " .. root)
            for _, name in ipairs({"include/zenoh-pico/api/primitives.h", "include/zenoh-pico/system/platform.h", "include/zenoh-pico/utils/auth.h", "src/utils/auth.c", "src/utils/auth_sha3.c"}) do
                assert(os.isfile(path.join(root, name)), "zenoh-pico source missing: " .. path.join(root, name))
            end
            for _, name in ipairs({"include/zenoh-pico.h", "include/zenoh-pico/config.h", "include/zenoh_generic_config.h", "include/zenoh_generic_platform.h", "include/zenoh_luatos_platform.h", "include/luat_zenoh_pico.h", "src/luat_lib_zenoh_pico.c", "src/luat_zenoh_pico.c", "src/zenoh_luatos_system.c", "src/zenoh_luatos_tcp.c"}) do
                assert(os.isfile(path.join(zp_component, name)), "zenoh-pico component missing: " .. path.join(zp_component, name))
            end
            local patch_header = io.readfile(path.join(root, "include/zenoh-pico/utils/auth.h"))
            assert(patch_header and patch_header:find("#define ZP_LUATOS_PATCH_ABI 20261116", 1, true), "matching LuatOS patched SDK required")
            target:add("defines", "LUAT_USE_ZENOH_PICO=1", "ZENOH_GENERIC", "ZENOH_C_STANDARD=11")
            target:add("includedirs", path.join(zp_component, "include"), path.join(root, "include"))
            local areas = {"api", "collections", "link", "net", "protocol", "runtime", "session", "transport", "utils", "system/common"}
            local sources = {}
            for _, area in ipairs(areas) do
                -- 限定原通用目录；不递归纳入system/unix等其它平台实现(PC对端源码在 bsp/pc/zenoh_pico/unix_backend)。
                local files = os.files(path.join(root, "src", area, "**.c"))
                assert(#files > 0, "zenoh-pico source area missing or empty: " .. path.join(root, "src", area))
                for _, name in ipairs(files) do table.insert(sources, name) end
            end
            table.sort(sources)
            for _, name in ipairs(sources) do target:add("files", name) end
            target:add("files", path.join(zp_component, "src", "*.c"))
        end)
        on_config(function(target)
            local _, toolkind = target:tool("cc")
            if toolkind == "clang" then target:add("defines", "ZENOH_COMPILER_CLANG")
            elseif toolkind == "cl" then target:add("defines", "ZENOH_COMPILER_MSVC")
            else target:add("defines", "ZENOH_COMPILER_GCC") end
        end)
    end

    -- 始终生成调试符号，让崩溃时的 StackWalk64 能解析函数名和文件行号
    if is_host("windows") then
        set_symbols("debug")
        add_cflags("/Zi", {force = true})
        add_cxflags("/Zi", {force = true})
        add_ldflags("/DEBUG", {force = true})
    end

    -- set kind
    set_kind("binary")
    set_targetdir("$(builddir)/out")

    add_defines("LUAT_BSP_PC")
    -- fatfs 在 luat_conf_bsp.h 里已经 #define LUAT_USE_FATFS / LUAT_USE_FS_VFS,
    -- 不需要在 xmake 重复 add_defines(还会触发 MSVC C4005 重定义 warning)。
    add_files("src/*.c|luat_luadb_mod.c",{public = true})
    if is_host("windows") then
        add_files("src/luat_luadb_mod.c")
    end
    if mbedtls_version == 2 then
        remove_files("src/luat_pc_dtls_utest.c")
        remove_files("src/luat_pc_http_utest.c")
    end
    add_files("port/**.c")

    add_thirdparty_files(luatos.."lua/src/*.c")
    -- printf
    add_includedirs(luatos.."components/printf",{public = true})
    add_files(luatos.."components/printf/*.c")
    
    -- add_files(luatos.."luat/modules/*.c")

    if is_plat("linux", "macosx") then
        add_linkdirs("/opt/homebrew/lib", "/usr/local/lib")
        add_links("pthread", "m", "dl")
    end

    if is_host("windows") then
        add_packages("pthreads4w")
        add_links("ws2_32", "iphlpapi", "bcrypt")
    end

    -- i2c-tools
    add_includedirs(luatos.."components/i2c-tools")
    add_files(luatos.."components/i2c-tools/*.c")
    
    add_files(luatos.."luat/modules/luat_base.c"
            ,luatos.."luat/modules/luat_lib_fs.c"
            ,luatos.."luat/modules/luat_lib_rtos.c"
            ,luatos.."luat/modules/luat_lib_timer.c"
            ,luatos.."luat/modules/luat_lib_log.c"
            ,luatos.."luat/modules/luat_lib_zbuff.c"
            ,luatos.."luat/modules/luat_lib_pack.c"
            ,luatos.."luat/modules/luat_lib_crypto.c"
            ,luatos.."luat/modules/luat_lib_mcu.c"
            ,luatos.."luat/modules/luat_lib_bit64.c"
            ,luatos.."luat/modules/luat_lib_uart.c"
            ,luatos.."luat/modules/luat_lib_rtc.c"
            ,luatos.."luat/modules/luat_lib_gpio.c"
            ,luatos.."luat/modules/luat_lib_spi.c"
            -- ,luatos.."luat/modules/luat_lib_softspi.c"
            ,luatos.."luat/modules/luat_lib_i2c.c"
            -- ,luatos.."luat/modules/luat_lib_softi2c.c"
            ,luatos.."luat/modules/luat_lib_i2s.c"
            ,luatos.."luat/modules/luat_lib_wdt.c"
            ,luatos.."luat/modules/luat_lib_pm.c"
            ,luatos.."luat/modules/luat_lib_adc.c"
            ,luatos.."luat/modules/luat_lib_pwm.c"
            ,luatos.."luat/modules/luat_irq.c"
            ,luatos.."luat/modules/luat_lib_can.c"
            ,luatos.."luat/modules/luat_lib_otp.c"
            ,luatos.."luat/modules/luat_main.c"
            )

    add_files(luatos.."luat/vfs/*.c")
    -- remove_files(luatos .. "luat/vfs/luat_fs_lfs2.c")
    -- remove_files(luatos .. "luat/vfs/luat_fs_luadb.c")
    -- remove_files(luatos .. "luat/vfs/luat_fs_fatfs.c")
    remove_files(luatos .. "luat/vfs/luat_fs_onefile.c")
    -- lfs
    add_includedirs(luatos.."components/lfs")

    add_thirdparty_files(luatos.."components/lfs/*.c")

    -- romfs (只读镜像文件系统, /romfs 指针模式 /romfs2 read回调模式)
    add_includedirs(luatos.."components/romfs", {public = true})
    add_files(luatos.."components/romfs/*.c")

    -- add_files(luatos.."components/sfd/*.c")
    -- lua-cjson
    add_includedirs(luatos.."components/lua-cjson")
    add_thirdparty_files(luatos.."components/lua-cjson/*.c")
    -- cjson
    add_includedirs(luatos.."components/cjson")
    add_thirdparty_files(luatos.."components/cjson/*.c")
    -- ndk core
    add_includedirs(luatos.."components/ndk/include",{public = true})
    add_files(luatos.."components/ndk/src/*.c")
    add_files(luatos.."components/ndk/binding/*.c")
    -- fft core
    add_includedirs(luatos.."components/fft/inc", {public = true})
    add_files(luatos.."components/fft/src/*.c")
    add_files(luatos.."components/fft/binding/*.c")
    -- mbedtls
    if mbedtls_version == 2 then
        add_thirdparty_files(luatos.."components/mbedtls/library/*.c")
        add_includedirs(luatos.."components/mbedtls/include")
    elseif mbedtls_version == 4 then
        local mbedtls4_path = luatos.."components/mbedtls4/"
        add_defines("MBEDTLS_ALLOW_PRIVATE_ACCESS")
        add_includedirs(mbedtls4_path.."include", mbedtls4_path.."library")
        add_thirdparty_files(mbedtls4_path.."library/*.c")
    else
        add_thirdparty_files(luatos.."components/mbedtls3/library/*.c")
        add_includedirs(luatos.."components/mbedtls3/include")
    end

    -- iotauth
    add_includedirs(luatos.."components/iotauth")
    add_files(luatos.."components/iotauth/*.c")
    -- crypto
    add_files(luatos.."components/crypto/**.c")
    -- protobuf
    add_includedirs(luatos.."components/serialization/protobuf")
    add_files(luatos.."components/serialization/protobuf/*.c")
    -- libgnss
    add_includedirs(luatos.."components/minmea")
    add_files(luatos.."components/minmea/*.c")
    -- rsa
    add_files(luatos.."components/rsa/**.c")

    -- gmssl: 直接编译 LuatOS 自带的 components/gmssl(与固件同源), 不再使用 xmake 的 gmssl 包。
    -- 详见文件顶部 gmssl_file_options() 的说明。
    add_includedirs(luatos.."components/gmssl/include")
    for _, f in ipairs(gmssl_sources) do
        add_files(luatos.."components/gmssl/src/"..f, gmssl_file_options())
    end
    add_files(luatos.."components/gmssl/bind/*.c", gmssl_file_options())

    -- iconv
    add_includedirs(luatos.."components/iconv")
    add_files(luatos.."components/iconv/*.c")

    -- miniz
    add_thirdparty_files(luatos .. "components/miniz/*.c")
    add_includedirs(luatos .. "components/miniz")

    -- fskv
    add_includedirs(luatos.."components/fskv")
    add_files(luatos.."components/fskv/luat_lib_fskv.c")

    -- ymodem
    add_includedirs(luatos.."components/ymodem",{public = true})
    add_files(luatos.."components/ymodem/*.c")

    -- profiler (内存分析, LUAT_USE_PROFILER)
    -- add_includedirs(luatos.."components/mempool/profiler/include",{public = true})
    -- add_files(luatos.."components/mempool/profiler/**.c")

    -- prof (cycle profiler, 调优专用; 源内守卫, 默认空编译)
    -- 开启: $env:LUAT_USE_PROF = "y" 后重编
    add_includedirs(luatos.."components/prof/include",{public = true})
    add_files(luatos.."components/prof/src/*.c", luatos.."components/prof/bind/*.c")
    if env_enabled("LUAT_USE_PROF") then
        add_defines("LUAT_USE_PROF=1")
    end

    -- fastlz
    add_includedirs(luatos.."components/fastlz",{public = true})
    add_files(luatos.."components/fastlz/*.c")

    -- c_common
    add_includedirs(luatos.."components/common",{public = true})
    add_files(luatos.."components/common/*.c")

    if use_utest then
        if os.isdir(luatos.."components/utest/include") then
            add_includedirs(luatos.."components/utest/include", {public = true})
        end
        -- crypto/p256 utest 需要 luat_p256.h
        add_includedirs(luatos.."components/crypto/p256", {public = true})
        add_files(luatos.."components/utest/**.c")
        add_files("stubs/uart_dll_utest/luat_uart_dll_utest.c")
    end

    -- coremark
    add_includedirs(luatos.."components/coremark",{public = true})
    add_files(luatos.."components/coremark/*.c")

    -- memprof: Lua memory profiler
    add_includedirs(luatos.."components/memprof/include",{public = true})
    add_files(luatos.."components/memprof/src/*.c")
    add_files(luatos.."components/memprof/binding/*.c")

    -- sqlite3
    add_includedirs(luatos.."components/sqlite3/include",{public = true})
    add_files(luatos.."components/sqlite3/src/*.c")
    add_files(luatos.."components/sqlite3/binding/*.c")
    
    --mobile
    add_includedirs(luatos.."components/mobile")
    add_files(luatos.."components/mobile/*.c")

    -- sms
    add_includedirs(luatos.."components/sms/include",{public = true})
    add_files(luatos.."components/sms/**.c")

    -- audio
    add_includedirs(luatos.."/components/multimedia/",
                    luatos.."/components/multimedia/audio/include",
                    luatos.."/components/multimedia/mp3_decode",
                    luatos.."/components/multimedia/amr_decode/amr_common/dec/include",
                    luatos.."/components/multimedia/amr_decode/amr_nb/common/include",
                    luatos.."/components/multimedia/amr_decode/amr_nb/dec/include",
                    luatos.."/components/multimedia/amr_decode/amr_wb/dec/include",
                    luatos.."/components/multimedia/amr_decode/amr_wb/enc/include",
                    luatos.."/components/multimedia/amr_decode/amr_wb/enc/common/include",
                    luatos.."/components/multimedia/amr_decode/opencore-amrnb",
                    luatos.."/components/multimedia/amr_decode/opencore-amrwb",
                    luatos.."/components/multimedia/amr_decode/oscl",
                    luatos.."/components/multimedia/amr_decode/amr_nb/enc/src",
                    luatos.."/components/multimedia/dtmf_codec",
                    luatos.."/components/multimedia/vtool/include")
        add_files(luatos.."/components/multimedia/*.c|luat_multimedia_audio.c|luat_audio_tm8211.c|luat_audio_es8311.c")
        add_thirdparty_files(luatos.."/components/multimedia/amr_decode/**.c",
            luatos.."/components/multimedia/g711_codec/**.c",
            luatos.."/components/multimedia/dtmf_codec/**.c",
            luatos.."/components/multimedia/vtool/**.c")

        add_includedirs(luatos.."/components/common_api/include", {public = true})
        add_files(luatos.."/components/common_api/src/luat_common_api.c")
        add_files(luatos.."/components/multimedia/audio/src/*.c")
        add_files(luatos.."/components/multimedia/audio/binding/luat_lib_audio.c")
        add_files(luatos.."/components/multimedia/audio/codec_adapter/luat_audio_codec_port_no_op.c")
        add_files(luatos.."/components/multimedia/audio/codec_adapter/luat_audio_codec_port_raw.c")
        add_files(luatos.."/components/multimedia/audio/codec_adapter/luat_audio_codec_port_wav.c")
        add_files(luatos.."/components/multimedia/audio/codec_adapter/luat_audio_codec_port_mp3.c")
        add_files(luatos.."/components/multimedia/audio/codec_adapter/luat_audio_codec_port_amr_nb.c")
        add_files(luatos.."/components/multimedia/audio/codec_adapter/luat_audio_codec_port_amr_wb.c")
        add_files(luatos.."/components/multimedia/audio/codec_adapter/luat_audio_codec_port_g729.c")
        add_files(luatos.."/components/multimedia/audio/codec_adapter/luat_audio_codec_port_g722.c")

    -- speex codec
    if os.getenv("LUAT_SUPPORT_SPEEX") ~= "n" then
        add_defines("LUAT_SUPPORT_SPEEX=1")
        add_includedirs(luatos.."components/speex/include")
        add_thirdparty_files(luatos.."components/speex/libspeex/*.c")
        add_files(luatos.."components/multimedia/audio/codec_adapter/luat_audio_codec_port_speex.c")
    end

    -- g729（可选外部组件）：源码位于 luatos-ext-components/g729。
    -- 依赖是可选的：LUAT_USE_CODEC_G729=y 强制启用（缺失时报错）/ =n 强制禁用；
    -- 未设置时按 luatos-ext-components/g729 目录是否存在自动检测。
    -- 禁用时 LUAT_SUPPORT_G729 不定义，g729 胶水层（legacy codec 模块端口与
    -- audio_v2 适配器）整文件宏保护编译为空，Lua 侧无 codec.G729。
    local g729_src = luatos_ext_root .. "/g729"
    local env_g729 = os.getenv("LUAT_USE_CODEC_G729")
    local use_g729 = os.isdir(g729_src) and env_g729 ~= "n"
    if env_g729 == "y" and not os.isdir(g729_src) then
        raise("LUAT_USE_CODEC_G729=y 但未找到 " .. g729_src)
    end
    if use_g729 then
        add_defines("LUAT_SUPPORT_G729=1")
        g729_src = g729_src:gsub("\\", "/"):gsub("/$", "")
        add_includedirs(g729_src, g729_src .. "/interface")
        add_thirdparty_files(g729_src .. "/*.c")
    end

    -- g722（可选外部组件）：源码位于 luatos-ext-components/libg722。
    -- 依赖是可选的：LUAT_USE_CODEC_G722=y 强制启用（缺失时报错）/ =n 强制禁用；
    -- 未设置时按 luatos-ext-components/libg722 目录是否存在自动检测。
    -- 禁用时 LUAT_SUPPORT_G722 不定义，g722 胶水层（legacy codec 模块端口与
    -- audio_v2 适配器）整文件宏保护编译为空，Lua 侧无 codec.G722。
    local g722_src = luatos_ext_root .. "/libg722"
    local env_g722 = os.getenv("LUAT_USE_CODEC_G722")
    local use_g722 = os.isdir(g722_src) and env_g722 ~= "n"
    if env_g722 == "y" and not os.isdir(g722_src) then
        raise("LUAT_USE_CODEC_G722=y 但未找到 " .. g722_src)
    end
    if use_g722 then
        add_defines("LUAT_SUPPORT_G722=1")
        g722_src = g722_src:gsub("\\", "/"):gsub("/$", "")
        add_includedirs(g722_src)
        add_thirdparty_files(g722_src .. "/*.c")
    end

    -- audio_dsp（SpeexDSP 适配层，可选外部组件）
    -- 源码位于 luatos-ext-components/audio_dsp，与 mp4player 类似按需集成。
    -- 环境变量 LUAT_USE_AUDIO_DSP=y 强制启用，=n 强制禁用；未设置时按目录存在性自动检测。
    local use_audio_dsp = false
    local audio_dsp_src = luatos_ext_root .. "/audio_dsp"
    if os.isdir(audio_dsp_src) then
        local env_audio_dsp = os.getenv("LUAT_USE_AUDIO_DSP")
        if env_audio_dsp ~= "n" then
            use_audio_dsp = true
        end
    elseif os.getenv("LUAT_USE_AUDIO_DSP") == "y" then
        print("Warning: LUAT_USE_AUDIO_DSP=y but audio_dsp not found at: " .. audio_dsp_src)
    end

    if use_audio_dsp then
        add_defines("LUAT_USE_AUDIO_DSP=1")
        add_defines("FIXED_POINT")
        audio_dsp_src = audio_dsp_src:gsub("\\", "/")
        audio_dsp_src = audio_dsp_src:gsub("/$", "")

        add_includedirs(audio_dsp_src .. "/include")
        add_includedirs(audio_dsp_src .. "/speexdsp/include")
        add_files(audio_dsp_src .. "/port/*.c")
        add_thirdparty_files(audio_dsp_src .. "/speexdsp/src/*.c")
    end

    -- camera（PC 模拟器摄像头支持；Windows 下走 Media Foundation，其他平台空实现）
    add_includedirs(luatos.."components/camera")
    add_includedirs(luatos.."components/lcd")   -- luat_camera.h 需要 luat_lcd_conf_t
    add_files(luatos.."components/camera/luat_camera.c")
    add_files(luatos.."components/camera/luat_lib_camera.c")
    if is_host("windows") then
        add_links("Mf", "mfplat", "mfreadwrite", "mfuuid", "windowscodecs", "ole32", "oleaut32")
    end

    -- camera 扫码（Windows）：ZXing-C++ v3.1.1 软解码，源码位于
    -- luatos-ext-components/zxing（与 luatos-sdk-ccm42xx-gcc 所用版本一致）。
    -- 头文件 Version.h 为 cmake 生成物，PC 侧用 stubs/zxing/Version.h 代替，不改动上游。
    -- 依赖是可选的：环境变量 LUAT_USE_CAMERA_SCAN=y 强制启用 / =n 强制禁用，
    -- 未设置时按 luatos-ext-components/zxing 目录是否存在自动检测。
    if is_host("windows") then
        local zxing_src = luatos_ext_root .. "/zxing"
        local env_scan = os.getenv("LUAT_USE_CAMERA_SCAN")
        local use_camera_scan = os.isdir(zxing_src) and env_scan ~= "n"
        if env_scan == "y" and not os.isdir(zxing_src) then
            raise("LUAT_USE_CAMERA_SCAN=y 但未找到 " .. zxing_src)
        end
        if use_camera_scan then
            add_defines("LUAT_USE_CAMERA_SCAN=1")
            -- ZXing-C++ 3.x 需要 C++20（std::ranges），按文件设置标准，不动全局 cxx17；
            -- ZXING_INTERNAL 对应上游 cmake 的 ZXING_PRIVATE_FLAGS（内部头 Quadrilateral.h 依赖它
            -- 才暴露 ZXAlgorithms/Rectangle）；上游代码按第三方处理，关闭自身警告。
            -- 上游 glob 不递归，这里用 ** 递归匹配，再按 core/CMakeLists.txt 的 ZXING_READERS 清单
            -- 排除 writer 组（本场景只解码）；zueci 是 TextDecoder 依赖的 ECI 库，随源码树自带。
            local zxing_writer_srcs = {
                "ZXingC.cpp",                 -- C API，未启用 ZXING_C_API
                "MultiFormatWriter.cpp", "TextEncoder.cpp",
                "aztec/AZEncoder.cpp", "aztec/AZHighLevelEncoder.cpp", "aztec/AZToken.cpp", "aztec/AZWriter.cpp",
                "datamatrix/DMECEncoder.cpp", "datamatrix/DMHighLevelEncoder.cpp",
                "datamatrix/DMSymbolInfo.cpp", "datamatrix/DMWriter.cpp",
                "oned/ODCodabarWriter.cpp", "oned/ODCode128Writer.cpp", "oned/ODCode39Writer.cpp",
                "oned/ODCode93Writer.cpp", "oned/ODEAN13Writer.cpp", "oned/ODEAN8Writer.cpp",
                "oned/ODITFWriter.cpp", "oned/ODUPCAWriter.cpp", "oned/ODUPCEWriter.cpp",
                "oned/ODWriterHelper.cpp",
                "pdf417/PDFEncoder.cpp", "pdf417/PDFHighLevelEncoder.cpp", "pdf417/PDFWriter.cpp",
                "qrcode/QREncoder.cpp", "qrcode/QRMaskUtil.cpp", "qrcode/QRMatrixUtil.cpp", "qrcode/QRWriter.cpp",
            }
            local zxing_opts = {cxflags = {"/std:c++20", "/W0", "/DZXING_INTERNAL"}}
            add_files("port/driver/luat_zxing_pc.cpp", {cxflags = {"/std:c++20"}})
            add_files(zxing_src .. "/core/src/**.cpp|" .. table.concat(zxing_writer_srcs, "|"), zxing_opts)
            add_files(zxing_src .. "/core/src/libzueci/*.c", {cxflags = {"/W0"}})
            add_includedirs(zxing_src .. "/core/src", "stubs/zxing")
        else
            print("[pc-build] camera scan disabled: " .. zxing_src .. " not found (set LUAT_USE_CAMERA_SCAN=y to force)")
        end
    end

    -- voip
    add_includedirs(luatos.."components/voip/include")
    add_files(luatos.."components/voip/src/*.c")
    add_files(luatos.."components/voip/binding/*.c")

    if use_srtp then
        local srtp_root = luatos.."components/libsrtp/"
        add_includedirs(srtp_root.."include")
        -- Keep generic config.h / cipher.h / alloc.h private to libsrtp.
        local srtp_options = {
            forceincludes = {"luat_srtp_config.h"},
            includedirs = {srtp_root.."port", srtp_root.."crypto/include"}
        }
        local srtp_sources = {
            "srtp/srtp.c", "port/luat_srtp_alloc.c",
            "crypto/cipher/cipher.c", "crypto/cipher/cipher_test_cases.c",
            "crypto/cipher/null_cipher.c", "crypto/cipher/aes_icm_mbedtls.c",
            "crypto/hash/auth.c", "crypto/hash/auth_test_cases.c",
            "crypto/hash/null_auth.c", "crypto/hash/hmac_mbedtls.c",
            "crypto/kernel/crypto_kernel.c", "crypto/kernel/err.c", "crypto/kernel/key.c",
            "crypto/math/datatypes.c", "crypto/replay/rdb.c", "crypto/replay/rdbx.c"
        }
        for _, source in ipairs(srtp_sources) do
            add_files(srtp_root..source, srtp_options)
        end
    end

    -- opus（可选外部组件）：源码位于 luatos-ext-components/opus（见该目录 README.md）。
    -- 只暴露 opus 根目录和公共 API 目录，避免 celt/silk/src 等内部短文件名头文件全局冲突。
    -- 依赖是可选的：LUAT_OPUS_MODE=off 强制禁用；默认 full 或 decode 时按
    -- luatos-ext-components/opus 目录是否存在自动检测，目录缺失只告警不报错
    -- （CI 没有 ext 仓库检出时必须还能构建）。启用时注入 LUAT_SUPPORT_OPUS=1，
    -- opus 胶水层（components/multimedia/opus_port.c 与 legacy codec 模块注册）随之生效，
    -- Lua 侧才有 codec.OPUS / codec.OGG_OPUS。
    -- 三档配置，环境变量 LUAT_OPUS_MODE 控制，默认 full（编码+解码）：
    --   off    : 不编译 opus，LUAT_SUPPORT_OPUS 不定义，胶水层整文件编译为空
    --   decode : 仅解码，体积最小（相对 full 去除全部编码链）
    --   full   : 编码+解码
    -- 实测体积（MSVC x86 代理口径，.text+.rdata，度量见 bsp/pc/measure_opus_size.ps1）：
    --   裁剪前基线 327.9KB → full /O1 约 206KB → decode /O1 约 119KB（另可选
    --   LUAT_OPUS_SMALL_FOOTPRINT=y 再省约 6KB，以算法换静态表，有音质/CPU 代价）。
    --   ARM 真机 -Os + gc-sections 下 decode 档预计 90-105KB，达到 100KB 级目标（待真机 map 验证）。
    -- 两档均永久剔除：multistream/projection/mapping_matrix（端口层未使用）、
    --   analysis/mlp/mlp_data（DISABLE_FLOAT_API 后为死代码）、mini_kfft（仅被已排除的
    --   qext_compare.c 引用）、各 *_demo/*_compare 测试程序（已在 ext 仓库中删除）。
    -- Air1601 真机启用时（luatos-sdk-ccm42xx-gcc csdk/project/luatos/xmake.lua）请复用本清单，
    --   另需内部 includedirs：opus/src、celt、celt/arm、silk、silk/arm、silk/fixed。
    local opus_mode = os.getenv("LUAT_OPUS_MODE") or "full"
    local opus_dir = luatos_ext_root .. "/opus"
    local use_opus = opus_mode ~= "off" and os.isdir(opus_dir)
    if opus_mode ~= "off" and not os.isdir(opus_dir) then
        print("Warning: opus 未编入，未找到 " .. opus_dir
            .. "（设置 LUATOS_EXT_ROOT，或用 LUAT_OPUS_MODE=off 静默禁用）")
    end
    if use_opus then
        opus_dir = opus_dir:gsub("\\", "/"):gsub("/$", "")
        add_defines("LUAT_SUPPORT_OPUS=1")
        -- FIXED_POINT=1    定点实现（silk/float 不编译）
        -- DISABLE_FLOAT_API 不暴露 float PCM API；端口层只用 int16 API，定义后
        --                   opus_encoder 的 analysis/mlp 音调分析链成为死代码，可移出文件清单
        -- SMALL_FOOTPRINT  不默认启用：以算法换静态表（cwrs/modes/celt_lpc/PLC），有音质/CPU
        --                   代价；设环境变量 LUAT_OPUS_SMALL_FOOTPRINT=y 可 A/B 对比体积
        -- OPUS_ARM_ASM     x86 PC 上无意义，已移除（真机 ARM 由 SDK 仓库自行配置）
        add_defines("USE_ALLOCA","FIXED_POINT=1","OPUS_BUILD=1","DISABLE_FLOAT_API=1")
        if os.getenv("LUAT_OPUS_SMALL_FOOTPRINT") == "y" then
            add_defines("SMALL_FOOTPRINT=1")
        end
        if opus_mode == "decode" then
            -- 编码链未参与编译，同步裁掉端口层编码实现（见 opus_port.c 的宏守卫）
            add_defines("LUAT_OPUS_NO_ENCODER=1")
        end
        add_includedirs(opus_dir, opus_dir .. "/include")

        -- ---------- src ----------
        -- 解码必需：opus_decoder 无条件依赖 extensions.c（opus_extension_iterator_*）
        local opus_src_common = {
            opus_dir.."/src/opus.c",
            opus_dir.."/src/opus_decoder.c",
            opus_dir.."/src/extensions.c",
        }
        -- 编码追加：repacketizer.c 被 opus_encoder.c 内部调用，编码档必留
        local opus_src_enc = {
            opus_dir.."/src/opus_encoder.c",
            opus_dir.."/src/repacketizer.c",
        }

        -- ---------- celt ----------
        -- 排除项：celt_encoder.c（仅编码）、mini_kfft.c（仅被已排除的 qext_compare.c 引用）
        -- 注意：entenc.c 为解码共享（bands/quant_bands/rate/cwrs/laplace/code_signs/shell_coder
        --       的编码分支引用 ec_enc_*），不可裁剪
        local opus_celt_common = {
            opus_dir.."/celt/bands.c",
            opus_dir.."/celt/celt.c",
            opus_dir.."/celt/celt_decoder.c",
            opus_dir.."/celt/celt_lpc.c",
            opus_dir.."/celt/cwrs.c",
            opus_dir.."/celt/entcode.c",
            opus_dir.."/celt/entdec.c",
            opus_dir.."/celt/entenc.c",
            opus_dir.."/celt/kiss_fft.c",
            opus_dir.."/celt/laplace.c",
            opus_dir.."/celt/mathops.c",
            opus_dir.."/celt/mdct.c",
            opus_dir.."/celt/modes.c",
            opus_dir.."/celt/pitch.c",
            opus_dir.."/celt/quant_bands.c",
            opus_dir.."/celt/rate.c",
            opus_dir.."/celt/vq.c",
        }
        local opus_celt_enc = {
            opus_dir.."/celt/celt_encoder.c",
        }

        -- ---------- silk ----------
        -- 解码必需清单（共享文件如 stereo_find_predictor/code_signs 保守归入解码档）
        local opus_silk_common = {
            opus_dir.."/silk/CNG.c",
            opus_dir.."/silk/PLC.c",
            opus_dir.."/silk/LP_variable_cutoff.c",
            opus_dir.."/silk/LPC_analysis_filter.c",
            opus_dir.."/silk/LPC_fit.c",
            opus_dir.."/silk/LPC_inv_pred_gain.c",
            opus_dir.."/silk/NLSF2A.c",
            opus_dir.."/silk/NLSF_decode.c",
            opus_dir.."/silk/NLSF_stabilize.c",
            opus_dir.."/silk/NLSF_unpack.c",
            opus_dir.."/silk/NLSF_VQ.c",
            opus_dir.."/silk/biquad_alt.c",
            opus_dir.."/silk/bwexpander.c",
            opus_dir.."/silk/bwexpander_32.c",
            opus_dir.."/silk/code_signs.c",
            opus_dir.."/silk/control_SNR.c",
            opus_dir.."/silk/control_audio_bandwidth.c",
            opus_dir.."/silk/control_codec.c",
            opus_dir.."/silk/dec_API.c",
            opus_dir.."/silk/decode_core.c",
            opus_dir.."/silk/decode_frame.c",
            opus_dir.."/silk/decode_indices.c",
            opus_dir.."/silk/decode_parameters.c",
            opus_dir.."/silk/decode_pitch.c",
            opus_dir.."/silk/decode_pulses.c",
            opus_dir.."/silk/decoder_set_fs.c",
            opus_dir.."/silk/gain_quant.c",
            opus_dir.."/silk/init_decoder.c",
            opus_dir.."/silk/interpolate.c",
            opus_dir.."/silk/inner_prod_aligned.c",
            opus_dir.."/silk/lin2log.c",
            opus_dir.."/silk/log2lin.c",
            opus_dir.."/silk/pitch_est_tables.c",
            opus_dir.."/silk/resampler.c",
            opus_dir.."/silk/resampler_down2.c",
            opus_dir.."/silk/resampler_down2_3.c",
            opus_dir.."/silk/resampler_private_AR2.c",
            opus_dir.."/silk/resampler_private_IIR_FIR.c",
            opus_dir.."/silk/resampler_private_down_FIR.c",
            opus_dir.."/silk/resampler_private_up2_HQ.c",
            opus_dir.."/silk/resampler_rom.c",
            opus_dir.."/silk/shell_coder.c",
            opus_dir.."/silk/sigm_Q15.c",
            opus_dir.."/silk/sort.c",
            opus_dir.."/silk/stereo_MS_to_LR.c",
            opus_dir.."/silk/stereo_decode_pred.c",
            opus_dir.."/silk/stereo_find_predictor.c",
            opus_dir.."/silk/sum_sqr_shift.c",
            opus_dir.."/silk/table_LSF_cos.c",
            opus_dir.."/silk/tables_LTP.c",
            opus_dir.."/silk/tables_NLSF_CB_NB_MB.c",
            opus_dir.."/silk/tables_NLSF_CB_WB.c",
            opus_dir.."/silk/tables_gain.c",
            opus_dir.."/silk/tables_other.c",
            opus_dir.."/silk/tables_pitch_lag.c",
            opus_dir.."/silk/tables_pulses_per_block.c",
        }
        local opus_silk_enc = {
            opus_dir.."/silk/A2NLSF.c",
            opus_dir.."/silk/HP_variable_cutoff.c",
            opus_dir.."/silk/NSQ.c",
            opus_dir.."/silk/NSQ_del_dec.c",
            opus_dir.."/silk/NLSF_del_dec_quant.c",
            opus_dir.."/silk/NLSF_encode.c",
            opus_dir.."/silk/NLSF_VQ_weights_laroia.c",
            opus_dir.."/silk/VAD.c",
            opus_dir.."/silk/VQ_WMat_EC.c",
            opus_dir.."/silk/ana_filt_bank_1.c",
            opus_dir.."/silk/check_control_input.c",
            opus_dir.."/silk/enc_API.c",
            opus_dir.."/silk/encode_indices.c",
            opus_dir.."/silk/encode_pulses.c",
            opus_dir.."/silk/init_encoder.c",
            opus_dir.."/silk/process_NLSFs.c",
            opus_dir.."/silk/quant_LTP_gains.c",
            opus_dir.."/silk/stereo_LR_to_MS.c",
            opus_dir.."/silk/stereo_encode_pred.c",
            opus_dir.."/silk/stereo_quant_pred.c",
        }

        -- ---------- silk/fixed ----------
        -- 解码档仅 vector_ops_FIX.c（silk_int16_array_maxabs 等被 decode_core 等使用）
        local opus_silk_fixed_common = {
            opus_dir.."/silk/fixed/vector_ops_FIX.c",
        }
        local opus_silk_fixed_enc = {
            opus_dir.."/silk/fixed/LTP_analysis_filter_FIX.c",
            opus_dir.."/silk/fixed/LTP_scale_ctrl_FIX.c",
            opus_dir.."/silk/fixed/apply_sine_window_FIX.c",
            opus_dir.."/silk/fixed/autocorr_FIX.c",
            opus_dir.."/silk/fixed/burg_modified_FIX.c",
            opus_dir.."/silk/fixed/corrMatrix_FIX.c",
            opus_dir.."/silk/fixed/encode_frame_FIX.c",
            opus_dir.."/silk/fixed/find_LPC_FIX.c",
            opus_dir.."/silk/fixed/find_LTP_FIX.c",
            opus_dir.."/silk/fixed/find_pitch_lags_FIX.c",
            opus_dir.."/silk/fixed/find_pred_coefs_FIX.c",
            opus_dir.."/silk/fixed/k2a_FIX.c",
            opus_dir.."/silk/fixed/k2a_Q16_FIX.c",
            opus_dir.."/silk/fixed/noise_shape_analysis_FIX.c",
            opus_dir.."/silk/fixed/pitch_analysis_core_FIX.c",
            opus_dir.."/silk/fixed/process_gains_FIX.c",
            opus_dir.."/silk/fixed/regularize_correlations_FIX.c",
            opus_dir.."/silk/fixed/residual_energy16_FIX.c",
            opus_dir.."/silk/fixed/residual_energy_FIX.c",
            opus_dir.."/silk/fixed/schur64_FIX.c",
            opus_dir.."/silk/fixed/schur_FIX.c",
            opus_dir.."/silk/fixed/warped_autocorrelation_FIX.c",
        }

        -- ---------- 组装文件清单 ----------
        local opus_files = {}
        for _, f in ipairs(opus_src_common) do table.insert(opus_files, f) end
        for _, f in ipairs(opus_celt_common) do table.insert(opus_files, f) end
        for _, f in ipairs(opus_silk_common) do table.insert(opus_files, f) end
        for _, f in ipairs(opus_silk_fixed_common) do table.insert(opus_files, f) end
        if opus_mode == "full" then
            for _, f in ipairs(opus_src_enc) do table.insert(opus_files, f) end
            for _, f in ipairs(opus_celt_enc) do table.insert(opus_files, f) end
            for _, f in ipairs(opus_silk_enc) do table.insert(opus_files, f) end
            for _, f in ipairs(opus_silk_fixed_enc) do table.insert(opus_files, f) end
        end
        -- 体积优先编译：全局 set_optimize("fastest")(/O2) 的内联/展开会显著膨胀 opus 代码，
        -- opus 语音帧处理实时性要求不高，单独降到 size 优先（MSVC /O1，GCC -Os），
        -- 真机侧建议同步叠加 -ffunction-sections -fdata-sections -Wl,--gc-sections
        local opus_opts = thirdparty_file_options()
        if is_mode("release") then
            local size_flag = is_host("windows") and "/O1" or "-Os"
            table.insert(opus_opts.cflags, size_flag)
            table.insert(opus_opts.cxflags, size_flag)
        end
        for _, f in ipairs(opus_files) do
            add_files(f, opus_opts)
        end
    end

    ----------------------------------------------------------------------
    -- 网络相关

    
    add_includedirs(luatos .. "components/common", {public = true})
    add_includedirs(luatos .. "components/network/adapter", {public = true})
    add_includedirs(luatos .. "components/ethernet/common", {public = true})
    add_files(luatos .. "components/network/adapter/*.c")

    -- rtp
    add_includedirs(luatos.."components/network/rtp",{public = true})
    add_files(luatos.."components/network/rtp/*.c")

    -- 网络上层协议
    -- http_parser
    add_includedirs(luatos.."components/network/http_parser",{public = true})
    add_files(luatos.."components/network/http_parser/*.c")
    
    -- http
    add_includedirs(luatos.."components/network/libhttp",{public = true})
    add_files(luatos.."components/network/libhttp/*.c")

    -- libftp
    -- add_includedirs(luatos.."components/network/libftp",{public = true})
    -- add_files(luatos.."components/network/libftp/*.c")
    
    -- websocket
    add_includedirs(luatos.."components/network/websocket",{public = true})
    add_files(luatos.."components/network/websocket/*.c")

    -- rtmp
    add_defines("LUAT_USE_RTMP=1")
    add_includedirs(luatos.."components/rtmp/include",{public = true})
    add_files(luatos.."components/rtmp/src/*.c")
    add_files(luatos.."components/rtmp/binding/*.c")

    -- sntp
    add_includedirs(luatos.."components/network/libsntp",{public = true})
    add_files(luatos.."components/network/libsntp/*.c")

    -- mqtt
    add_includedirs(luatos.."components/network/libemqtt",{public = true})
    add_files(luatos.."components/network/libemqtt/*.c")
    
    -- errdump
    add_includedirs(luatos.."components/network/errdump",{public = true})
    add_files(luatos.."components/network/errdump/*.c")

    -- wireguard
    add_includedirs(luatos.."components/network/wireguard/include",{public = true})
    add_files(luatos.."components/network/wireguard/src/*.c")

    -- httpsrv
    -- HTTP 协议层(请求解析/静态文件路由/响应拼装/Lua 派发)两平台共用,
    -- 传输后端二选一: PC 用宿主 socket(winsock/BSD), 真机用 lwIP raw API.
    -- PC 上的 lwIP 没有任何 netif, 走 lwIP 只会"监听成功但收不到连接".
    -- LUAT_HTTPSRV_POSIX_BACKEND 必须与下面的文件选择保持同一条件,
    -- 否则 luat_lib_httpsrv.c 会引用到一个根本没被编译进去的符号.
    add_includedirs(luatos.."components/network/httpsrv/inc",{public = true})
    add_files(luatos.."components/network/httpsrv/src/luat_httpsrv_http.c")
    if is_host("windows") or is_host("linux") or is_host("macos") then
        add_defines("LUAT_HTTPSRV_POSIX_BACKEND=1")
        add_files(luatos.."components/network/httpsrv/src/luat_httpsrv_posix.c")
    else
        add_files(luatos.."components/network/httpsrv/src/luat_httpsrv_lwip.c")
    end
    add_files(luatos.."components/network/httpsrv/src/luat_lib_httpsrv.c")

    -- ercoap
    -- add_includedirs(luatos.."components/network/ercoap/include",{public = true})
    -- add_files(luatos.."components/network/ercoap/src/*.c")
    -- add_files(luatos.."components/network/ercoap/binding/*.c")

    -- ws2812
    -- add_includedirs(luatos.."components/ws2812/include",{public = true})
    -- add_files(luatos.."components/ws2812/src/*.c")
    -- add_files(luatos.."components/ws2812/binding/*.c")

    -- onewire
    -- add_includedirs(luatos.."components/onewire/include",{public = true})
    -- add_files(luatos.."components/onewire/src/*.c")
    -- add_files(luatos.."components/onewire/binding/*.c")

    
    -- xxtea
    add_includedirs(luatos.."components/xxtea/include",{public = true})
    add_files(luatos.."components/xxtea/src/*.c")
    add_files(luatos.."components/xxtea/binding/*.c")

    -- fatfs
    add_includedirs(luatos.."components/fatfs")
    add_thirdparty_files(luatos.."components/fatfs/**.c")

    -- vtool
    add_includedirs(luatos.."components/multimedia/vtool/include")
    add_files(luatos.."components/multimedia/vtool/**.c")
    
    add_includedirs(luatos .. "components/hmeta")
    add_files(luatos .. "components/hmeta/**.c")

    -- sfud
    add_includedirs(luatos.."components/sfud",{public = true})
    add_files(luatos.."components/sfud/**.c")

    -- little_flash
    add_includedirs(luatos.."components/little_flash/inc",{public = true})
    add_includedirs(luatos.."components/little_flash/port",{public = true})
    add_files(luatos.."components/little_flash/**.c")
    add_includedirs(luatos.."components/pgfs",{public = true})
    add_files(luatos.."components/pgfs/**.c")
    add_defines("LUAT_USE_PGFS_COMPONENT=1")

    -- tfs (Tiny File System)
    add_includedirs(luatos.."components/tfs/inc",{public = true})
    add_files(luatos.."components/tfs/src/**.c")
    add_files(luatos.."components/tfs/vfs/**.c")

    -- 添加mreport
    -- add_includedirs(luatos.."components/mreport/include",{public = true})
    add_files(luatos.."components/mreport/src/*.c")

    -- 添加videoplayer
    add_includedirs(luatos.."components/hzv/include")
    add_files(luatos.."components/hzv/src/*.c")
    add_includedirs(luatos.."components/videoplayer/include")
    add_includedirs(luatos.."components/tjpgd")
    add_includedirs(luatos.."components/lcd")
    add_includedirs(luatos.."components/u8g2")
    add_files(luatos.."components/tjpgd/*.c")
    add_files(luatos.."components/videoplayer/src/*.c")
    add_files(luatos.."components/videoplayer/binding/*.c")

    -- 添加 libwebp (仅解码器, 无SIMD, 无线程)
    add_defines("LUAT_USE_WEBP=1")
    add_includedirs(luatos.."components/libwebp")
    add_includedirs(luatos.."components/libwebp/include")
    add_thirdparty_files(luatos.."components/libwebp/src/dec/*.c")
    add_thirdparty_files(luatos.."components/libwebp/src/dsp/*.c")
    add_thirdparty_files(luatos.."components/libwebp/src/utils/*.c")

    -- nanopb
    add_includedirs(luatos.."components/nanopb/include",{public = true})
    add_files(luatos.."components/nanopb/src/*.c")
    -- add_files(luatos.."components/nanopb/binding/*.c")

    if true then
        -- lwip & zlink
        local lwip_path = luatos .. "components/network/lwip22/"
        add_includedirs(lwip_path .. "include")
        add_thirdparty_files(lwip_path .. "/api/**.c")
        add_thirdparty_files(lwip_path .. "/core/**.c")
        add_thirdparty_files(lwip_path .. "/netif/**.c")
        -- L2TP: lwip22 自带的 PPP 源码改由 components/network/l2tp/src/ppp 下的 vendor 副本编译
        -- (l2tp/src/ppp/ppp.c 已将 ppp_pcb 分配改为 mem_malloc/mem_free,
        --  因为本仓库 lwip22 的 memp_std.h 裁剪掉了 PPP/PPPOL2TP 内存池)
        remove_files(lwip_path .. "netif/ppp/**.c")
        
        add_files(luatos .. "components/network/adapter_lwip2/*.c")
        add_includedirs(luatos .. "components/network/adapter_lwip2/")
        add_files(luatos .. "components/ethernet/common/*.c")

        -- 继续添加netdrv核心代码 (VPN 子模块已拆出为独立目录)
        add_includedirs(luatos .. "components/network/netdrv/include")
        add_files(luatos .. "components/network/netdrv/**.c")

        -- 公共局域网服务：编译协议引擎与 lwIP 后端。
        -- PC 主机流量仍走独立的操作系统适配器；主机协议回归测试位于
        -- testcase/tools/network_servers。
        add_defines("LUAT_USE_DNS_SERVER=1", "LUAT_USE_DHCP_SERVER=1")
        add_includedirs(luatos .. "components/network/dns_server/include")
        add_files(luatos .. "components/network/dns_server/src/*.c")
        add_includedirs(luatos .. "components/network/dhcp_server/include")
        add_files(luatos .. "components/network/dhcp_server/src/*.c")

        -- L2TPv2 客户端子模块 (components/network/l2tp) + vendored lwip22 PPP 实现
        -- 注意: bsp/pc/include/lwipopts.h 写死 PPP_SUPPORT=0 且会重定义,
        -- 所以这里通过 LUAT_L2TP_PPP_BUILD + luat_ppp_opts_override.h 在
        -- ppp_opts.h 之后强制覆盖 PPP 特性集, 仅对该批文件附加编译宏.
        add_includedirs(luatos .. "components/network/l2tp/include")
        add_includedirs(luatos .. "components/network/l2tp/src/ppp")
        add_files(luatos .. "components/network/l2tp/src/ppp/*.c",
                  {defines = {"LUAT_L2TP_PPP_BUILD=1"}})
        add_files(luatos .. "components/network/l2tp/src/l2tp_client.c",
                  luatos .. "components/network/l2tp/src/l2tp_ctrl.c",
                  luatos .. "components/network/l2tp/src/l2tp_ppp.c",
                  {defines = {"LUAT_L2TP_PPP_BUILD=1"}})
        add_files(luatos .. "components/network/l2tp/src/luat_netdrv_l2tp.c")

        -- IKEv2/IPsec 客户端子模块 (components/network/ipsec)
        add_includedirs(luatos .. "components/network/ipsec/include")
        add_files(luatos .. "components/network/ipsec/src/*.c")

        -- OpenVPN 客户端子模块 (components/network/openvpn)
        add_includedirs(luatos .. "components/network/openvpn/include")
        add_files(luatos .. "components/network/openvpn/src/*.c")

        -- ICMP (用于 netdrv.ping 联调 LWIP 层拦截的测试, 需要 netdrv + icmp)
        add_includedirs(luatos .. "components/network/icmp/include")
        add_files(luatos .. "components/network/icmp/**.c")

        -- 添加airlink
        add_includedirs(luatos .. "components/airlink/include")
        add_files(luatos .. "components/airlink/**.c")

        -- 添加iperf
        add_includedirs(luatos .. "components/network/iperf/include")
        add_files(luatos .. "components/network/iperf/**.c")

        -- remove_files(luatos .. "components/airlink/src/driver/*.c")
        -- remove_files(luatos .. "components/airlink/src/exec/luat_airlink_cmd_exec_wlan.c")
        -- remove_files(luatos .. "components/airlink/src/exec/luat_airlink_cmd_exec_gpio.c")
        -- remove_files(luatos .. "components/airlink/src/exec/luat_airlink_cmd_exec_uart.c")
        remove_files(luatos .. "components/airlink/src/exec/luat_airlink_cmd_exec_bluetooth.c")
        
        remove_files(luatos .. "components/airlink/src/task/luat_airlink_spi_slave_task.c")
        
        -- 添加wlan
        add_includedirs(luatos .. "components/wlan")
        add_files(luatos .. "components/wlan/luat_lib_wlan.c")
        add_files("port/driver/luat_wlan_pc.c")
        add_files("port/driver/luat_audio_compat.c")
        if os.getenv("LUAT_USE_WLAN_NATIVE") == "y" then
            add_defines("LUAT_USE_WLAN_NATIVE")
            if is_plat("windows") then
                add_links("wlanapi", "ole32")
            end
        end

        -- 添加蓝牙
        add_includedirs(luatos .. "components/bluetooth/include")
        add_files(luatos .. "components/bluetooth/drv/luat_drv_ble_gatt.c")
    else
        add_includedirs(luatos .. "components/network/lwip/include")
        add_includedirs("lwip/include")    
    end

    -- nes
    add_includedirs(luatos.."components/nes/inc")
    add_includedirs(luatos.."components/nes/port")
    add_files(luatos.."components/nes/**.c")

    -- gbc
    add_includedirs(luatos.."components/gbc/inc")
    add_includedirs(luatos.."components/gbc/port")
    add_files(luatos.."components/gbc/src/**.c")
    add_files(luatos.."components/gbc/port/gbc_luatos_port.c")
    add_files(luatos.."components/gbc/port/gbc_airui_video.c")
    add_files(luatos.."components/gbc/luat_lib_gbc.c")

    -- 关联编译lora2库
    add_includedirs(luatos.."components/lora2")
    add_files(luatos.."components/lora2/**.c")

    -- luat_image: shared by GUI and tiny_epd JPEG drawing.
    add_includedirs(luatos.."components/luat_image/include")
    add_files(luatos.."components/luat_image/src/*.c")

    -- tiny_epd: C core + panel drivers (1.54-inch series, JD7601 3.7" E6) + LuatOS Lua binding.
    add_includedirs(luatos.."components/tiny_epd/include")
    add_includedirs(luatos.."components/tiny_epd/port")
    add_files(luatos.."components/tiny_epd/src/tiny_epd_core.c")
    add_files(luatos.."components/tiny_epd/src/tiny_epd_gfx.c")
    add_files(luatos.."components/tiny_epd/src/tiny_epd_bitmap.c")
    add_files(luatos.."components/tiny_epd/src/tiny_epd_qrcode.c")
    add_files(luatos.."components/tiny_epd/src/tiny_epd_hzfont.c")
    add_files(luatos.."components/tiny_epd/src/tiny_epd_custom.c")
    add_files(luatos.."components/tiny_epd/drivers/tiny_epd_1in54.c")
    add_files(luatos.."components/tiny_epd/drivers/tiny_epd_jd7601.c")
    add_files(luatos.."components/tiny_epd/port/tiny_epd_port_luatos.c")
    add_files(luatos.."components/tiny_epd/binding/luat_lib_tiny_epd.c")

    if use_gui then
        add_packages("libsdl2")
        add_files("ui/*.c")
        -- 非 GUI 构建用的 u8g2 no-op stub;GUI 构建里 luat_u8g2_sdl2.c 才是强定义,会与之冲突
        remove_files("ui/luat_u8g2_pc.c")
        add_defines("U8G2_USE_LARGE_FONTS=1")

        -- sdl2
        add_includedirs(luatos.."components/ui/sdl2")
        add_files(luatos.."components/ui/sdl2/*.c")
        -- u8g2
        add_includedirs(luatos.."components/u8g2")
        add_files(luatos.."components/u8g2/*.c")
        -- u8g2 SDL2 模拟器(覆盖 LUAT_WEAK luat_u8g2_setup,i2c_id==21 / spi_id==21 时启用)
        add_files("ui/luat_u8g2_sdl2.c")
        -- lcd
        add_includedirs(luatos.."components/lcd")
        add_files(luatos.."components/lcd/*.c")
        -- display
        add_includedirs(luatos.."components/display/inc")
        add_includedirs(luatos.."components/display/src/interface")
        add_includedirs(luatos.."components/display/src/panel")
        add_files(luatos.."components/display/src/**.c")
        add_files(luatos.."components/display/binding/*.c")

        -- LVGL 9.4 + AIRUI - 最基础组件编译
        -- 头文件添加：lvgl9 
        add_includedirs(luatos.."components/airui")
        add_includedirs(luatos.."components/airui/lvgl9")
        add_includedirs(luatos.."components/airui/lvgl9/src")
        
        -- 先添加所有源文件
        add_thirdparty_files(luatos.."components/airui/lvgl9/src/**.c")

         -- ThorVG 内部库使用 C++ 编译,单独添加
         add_thirdparty_files(luatos.."components/airui/lvgl9/src/libs/**/*.cpp")
        -- 排除不需要的组件（按优先级排序）
        -- 1. 硬件驱动（PC 模拟器不需要）
        remove_files(luatos.."components/airui/lvgl9/src/drivers/**/*.c")
        remove_files(luatos.."components/airui/lvgl9/src/drivers/**/*.cpp")
        
        -- 2. 硬件加速绘制引擎（只保留软件渲染 SW）
        remove_files(luatos.."components/airui/lvgl9/src/draw/dma2d/**.c")
        remove_files(luatos.."components/airui/lvgl9/src/draw/eve/**.c")
        remove_files(luatos.."components/airui/lvgl9/src/draw/nema_gfx/**.c")
        remove_files(luatos.."components/airui/lvgl9/src/draw/nxp/**.c")
        remove_files(luatos.."components/airui/lvgl9/src/draw/opengles/**.c")
        remove_files(luatos.."components/airui/lvgl9/src/draw/renesas/**.c")
        remove_files(luatos.."components/airui/lvgl9/src/draw/vg_lite/**.c")
        remove_files(luatos.."components/airui/lvgl9/src/draw/sdl/**.c")
        remove_files(luatos.."components/airui/lvgl9/src/draw/espressif/**.c")
        
        -- 3. 库：排除不需要的库（可选功能）
        -- remove_files(luatos.."components/airui/lvgl9/src/libs/**.cpp")
        
        -- AIRUI 架构配置
        -- 1. 公共头文件
        add_includedirs(luatos.."components/airui/inc")
        
        -- 2. 包含 src 目录下的所有文件（递归）
        add_includedirs(luatos.."components/airui/src")
        add_files(luatos.."components/airui/src/**/*.c")
        
        -- 3. Lua 绑定层（binding，不在 src 目录下，需单独处理）
        add_includedirs(luatos.."components/airui/binding")
        add_files(luatos.."components/airui/binding/*.c")

        -- plcui
        add_includedirs(luatos.."components/plcui/inc")
        add_files(luatos.."components/plcui/src/**.c")
        add_files(luatos.."components/plcui/binding/*.c")

        -- qrcode 和 tjpgd (tjpgd已在videoplayer处添加)
        add_includedirs(luatos.."components/qrcode")
        add_files(luatos.."components/qrcode/*.c")

        -- add_includedirs(luatos.."components/luatfonts")
        -- add_files(luatos.."components/luatfonts/**.c")

        -- gtfont PC simulator core
        -- add_includedirs(luatos.."components/gtfont")
        -- add_files(luatos.."components/gtfont/*.c")

        -- eink + epaper (mono e-paper stack) also available in GUI build
        add_includedirs(luatos.."components/eink")
        add_files(luatos.."components/eink/*.c")
        add_includedirs(luatos.."components/epaper")
        add_files(luatos.."components/epaper/*.c")

        -- hzfont component
        add_includedirs(luatos.."components/hzfont/inc")
        add_files(luatos.."components/hzfont/src/*.c")
        add_files(luatos.."components/hzfont/binding/*.c")

        -- pinyin component
        add_includedirs(luatos.."components/pinyin/inc")
        add_files(luatos.."components/pinyin/src/*.c")
        add_files(luatos.."components/pinyin/binding/*.c")



        -- tp (touch) core only; exclude hardware drivers on PC
        add_includedirs(luatos.."components/tp")
        add_files(luatos.."components/tp/luat_lib_tp.c")
        add_files(luatos.."components/tp/luat_tp.c")

    end

    -- 非 GUI 构建补齐最小单色显示栈：u8g2 + eink/epaper + qrcode。
    -- GUI 构建沿用原有范围，避免意外扩大 EINK 支持面。
    if not use_gui then
        add_includedirs(luatos.."components/qrcode")
        add_files(luatos.."components/qrcode/*.c")
        add_files(luatos.."components/u8g2/*.c")
        add_files("ui/luat_u8g2_pc.c")  -- provides luat_u8g2_setup (no SDL2 deps)
        add_includedirs(luatos.."components/eink")
        add_files(luatos.."components/eink/*.c")
        add_includedirs(luatos.."components/epaper")
        add_files(luatos.."components/epaper/*.c")

    end
    if use_mgba then
        add_defines("LUAT_USE_MGBA=1")
        add_defines("MGBA_CONFIG_FILE=\"mgba_config_luatos.h\"")
        
        -- mGBA 核心配置宏 - 只定义启用的功能
        add_defines("PLATFORM_LUATOS=1")
        add_defines("M_CORE_GBA=1")
        add_defines("M_CORE_GB=1")
        add_defines("LIBMGBA_ONLY=1")
        add_defines("BUILD_STATIC=1")
        add_defines("DISABLE_FRONTENDS=1")
        add_defines("USE_ZLIB=1")
        -- 使用 16 位颜色格式 (GBA 原生 RGB565)
        -- add_defines("COLOR_16_BIT=1")
        
        -- Windows 平台特定配置
        -- Windows CRT 已提供 strdup (作为 _strdup)，避免与 mGBA 自定义实现冲突
        if is_host("windows") then
            add_defines("HAVE_STRDUP")
        end
        
        -- 启用 GBA 和 GB 核心支持
        add_defines("M_CORE_GBA", "M_CORE_GB")
        
        -- 启用 VFS 支持 (不需要 ENABLE_DIRECTORIES)
        add_defines("ENABLE_VFS", "ENABLE_VFS_FILE")
        
        -- 注意: 禁用的功能不定义宏，mGBA 使用 #ifdef 检查
        
        -- mGBA 头文件
        add_includedirs(luatos.."components/mgba/include")
        add_includedirs(luatos.."components/mgba/src")
        add_includedirs(luatos.."components/mgba/src/include")
        add_includedirs(luatos.."components/mgba/src/src")  -- 用于相对路径包含 (如 "gba/cheats/gameshark.h")
        
        -- mGBA 核心源文件 (src/src 是 mGBA 项目结构)
        add_files(
            luatos.."components/mgba/src/src/core/*.c",
            luatos.."components/mgba/src/src/gba/*.c",
            luatos.."components/mgba/src/src/gb/*.c",
            luatos.."components/mgba/src/src/util/*.c",
            luatos.."components/mgba/src/src/arm/*.c",
            luatos.."components/mgba/src/src/sm83/*.c"
        )
        
        -- VFS 子模块 (文件和内存支持)
        add_files(
            luatos.."components/mgba/src/src/util/vfs/vfs-file.c",
            luatos.."components/mgba/src/src/util/vfs/vfs-mem.c"
        )
        
        -- GBA 子目录 (排除 debugger、test 和 video logger)
        add_files(
            luatos.."components/mgba/src/src/gba/cart/*.c",
            luatos.."components/mgba/src/src/gba/cheats/*.c",
            luatos.."components/mgba/src/src/gba/renderers/*.c",
            luatos.."components/mgba/src/src/gba/sio/*.c"
        )
        
        -- GB 子目录 (排除 debugger、test 和 extra)
        add_files(
            luatos.."components/mgba/src/src/gb/mbc/*.c",
            luatos.."components/mgba/src/src/gb/renderers/*.c",
            luatos.."components/mgba/src/src/gb/sio/*.c"
        )
        
        -- 排除不需要的平台相关文件
        remove_files(
            luatos.."components/mgba/src/src/platform/**/*.c",
            luatos.."components/mgba/src/src/debugger/**/*.c",
            luatos.."components/mgba/src/src/feature/**/*.c",
            luatos.."components/mgba/src/src/script/**/*.c",
            luatos.."components/mgba/src/src/tools/**/*.c",
            luatos.."components/mgba/src/src/third-party/**/*.c",
            luatos.."components/mgba/src/src/gba/test/**/*.c",
            luatos.."components/mgba/src/src/gb/test/**/*.c",
            luatos.."components/mgba/src/src/util/test/**/*.c",
            luatos.."components/mgba/src/src/arm/debugger/**/*.c",
            luatos.."components/mgba/src/src/sm83/debugger/**/*.c",
            -- 禁用脚本支持，排除 scripting.c
            luatos.."components/mgba/src/src/core/scripting.c",
            -- 禁用配置文件解析 (需要 inih 库)
            luatos.."components/mgba/src/src/util/configuration.c",
            -- 禁用 GUI 工具
            luatos.."components/mgba/src/src/util/gui.c",
            -- 禁用 ELF 支持
            luatos.."components/mgba/src/src/util/elf-read.c",
            -- 禁用 OpenGL 渲染
            luatos.."components/mgba/src/src/gba/renderers/gl.c"
        )
        
        -- 添加 Windows 平台内存管理函数 (anonymousMemoryMap 等)
        add_files(luatos.."components/mgba/src/src/platform/windows/memory.c")
        
        -- 添加自定义 version.c (因为 .c.in 需要 CMake 生成)
        add_files(luatos.."components/mgba/adapter/version.c")
        
        -- 添加桩函数实现
        add_files(luatos.."components/mgba/adapter/luat_mgba_stubs.c")
        
        -- 添加 mGBA 核心桥接层 (隔离 mGBA 头文件，避免 Table 冲突)
        add_files(luatos.."components/mgba/adapter/luat_mgba_core.c")
        
        -- 添加 Lua 绑定层
        add_files(luatos.."components/mgba/binding/luat_lib_gba.c")
        
        -- 添加 LuatOS 适配器
        add_files(luatos.."components/mgba/adapter/luat_mgba_adapter.c")
        -- VFS 适配器暂时禁用，避免 Table 冲突
        -- add_files(luatos.."components/mgba/adapter/luat_mgba_vfs.c")
        add_files(luatos.."components/mgba/adapter/luat_mgba_input.c")
        
        -- 视频和音频输出适配器 (需要 GUI 支持)
        if use_gui then
            add_files(luatos.."components/mgba/adapter/luat_mgba_video.c")
            add_files(luatos.."components/mgba/adapter/luat_mgba_audio.c")
            -- AirUI视频适配器 (需要 AirUI 支持)
            add_files(luatos.."components/mgba/adapter/luat_mgba_airui_video.c")
        end
        
        -- 添加 Windows 库
        add_links("shlwapi")
    end

    -- =========================================================
    -- gb28181（GB/T 28181-2016 设备侧协议组件，外部仓 luatos-ext-components）
    -- 默认【关闭】，只有显式 LUAT_USE_GB28181=y 才启用。
    --
    -- 不再是"目录存在就自动开启": gb28181 的源码用了 GCC 的 __atomic_* 内建
    -- (luat_gb28181_media.c)，而 PC 构建走的是 MSVC —— 自动开启会让任何拉全了
    -- luatos-ext-components 的人在 Windows 上直接撞 26 个 C2065，等于默认构建是坏的。
    -- 口径对齐同表的 mp4player("PC 集成未完成前默认关")：集成补齐(把 __atomic_* 换成
    -- InterlockedXxx 或 C11 atomic)之后再改回自动检测。
    -- =========================================================
    local use_gb28181 = false
    local gb28181_src = luatos_ext_root .. "/gb28181"
    if os.getenv("LUAT_USE_GB28181") == "y" then
        if os.isdir(gb28181_src) then
            use_gb28181 = true
        else
            print("Warning: LUAT_USE_GB28181=y but gb28181 not found at: " .. gb28181_src)
        end
    end

    if use_gb28181 then
        add_defines("LUAT_USE_GB28181=1")
        add_includedirs(gb28181_src .. "/include", {public = true})
        -- 收发实现在运行期注入（见其 include/luat_gb28181_transport.h）：
        -- src/ 只声明函数表、不引用实现；实现放 binding/，故 src/ 不依赖 SDK 头
        add_files(gb28181_src .. "/src/*.c")
        add_files(gb28181_src .. "/binding/luat_lib_gb28181.c")
        add_files(gb28181_src .. "/binding/luat_gb28181_transport_netadapter.c")

        -- 历史回放(record/)：用 mp4player 的 minimp4；未接入时组件自带实现
        add_includedirs(gb28181_src .. "/record")
        add_includedirs(luatos_ext_root .. "/mp4player/video_decode")
        add_files(gb28181_src .. "/record/*.c")
    end

    -- =========================================================
    -- mp4player（MP4/H.264/AAC 解码器）
    -- 源码目录由 luatos_ext_root 指向 luatos-ext-components/mp4player，
    -- PC 侧的硬件 stub 与无头 display sink 在 stubs/mp4player/ 下。
    -- 默认**关闭**：仅当 LUAT_USE_MP4PLAYER=y 且 ext 目录存在时才编译
    --   （xmake remove_files/add_files 与 stub 目录约定见 bsp/pc/AGENTS.md
    --   的 OPTIONAL FEATURES 说明）。
    -- 示例（PowerShell）：
    --   $env:LUAT_USE_MP4PLAYER = "y"  # 显式启用
    --   $env:LUAT_USE_MP4PLAYER = "n"  # 显式禁用（与默认一致）
    --   cmd /c build_windows_32bit_msvc.bat
    -- =========================================================
    -- 显式 opt-in：只有 LUAT_USE_MP4PLAYER=y 才编译 MP4 解码器
    local use_mp4player = false
    local mp4player_src = luatos_ext_root .. "/mp4player"
    if os.getenv("LUAT_USE_MP4PLAYER") == "y" then
        if os.isdir(mp4player_src) then
            use_mp4player = true
        else
            -- 显式要求启用但目录不存在，给出警告（保留，不强制失败）
            print("Warning: LUAT_USE_MP4PLAYER=y but mp4player not found at: " .. mp4player_src)
        end
    end
    
    if use_mp4player then
        add_defines("LUAT_USE_MP4PLAYER=1")
        -- 关闭jpeg解码器
        add_defines("ENABLE_MJPEG_DECODER=0")

        local mp4player_src = luatos_ext_root .. "/mp4player"
        -- 统一为正斜杠，xmake 在 Windows 下两者均支持
        mp4player_src = mp4player_src:gsub("\\", "/")
        -- 确保末尾无斜杠
        mp4player_src = mp4player_src:gsub("/$", "")

        -- ---- 头文件搜索路径 ----
        -- port/ 最先，其 plat_support.h 优先覆盖 platform/ 原始版本
        add_includedirs(mp4player_src .. "/port")
        add_includedirs(mp4player_src .. "/audio_decode")
        add_includedirs(mp4player_src .. "/audio_decode/platform")
        add_includedirs(mp4player_src .. "/video_decode")
        add_includedirs(mp4player_src .. "/video_decode/avcodec")
        add_includedirs(mp4player_src .. "/video_decode/avcodec/h264")
        -- h264bsd_adapter.c 默认启用，头文件与实现在 avcodec/h264b/
        add_includedirs(mp4player_src .. "/video_decode/avcodec/h264b")
        -- mp4_decode.c 的 mplayer 胶水层引用 components/mplayer 的上下文结构体
        add_includedirs(luatos.."components/mplayer/inc")
        add_includedirs(luatos.."components/display/inc")
        add_includedirs("stubs/mp4player")

        -- ---- 音频公共模块 ----
        add_files(mp4player_src .. "/audio_decode/audio_rb.c")
        add_files(mp4player_src .. "/audio_decode/platform/sound_dev_port.c")


        -- ---- H.264 解码器（libavcodec + libavutil，FFmpeg 派生，关闭所有警告）----
        -- atomic_gcc.h 已在 MSVC 下添加 #ifdef _MSC_VER 兼容处理，无需额外 defines。
        local h264_root = mp4player_src .. "/video_decode/avcodec/h264"
        add_includedirs(h264_root .. "/libavcodec")

        -- 解码器适配层（video_decode/avcodec/ 下的 *_adapter.c）
        add_thirdparty_files(mp4player_src .. "/video_decode/avcodec/*.c")
        add_thirdparty_files(mp4player_src .. "/video_decode/avcodec/h264b/*.c")
        -- mjpeg_adapter.c 关闭jpeg解码器
        remove_files(mp4player_src .. "/video_decode/avcodec/mjpeg_adapter.c")

        -- libavutil：
        local avutil_files = {
            "adler32.c", "aes.c", "aes_ctr.c", "audio_fifo.c", "avstring.c", "base64.c",
            "blowfish.c", "bprint.c", "buffer.c", "camellia.c", "cast5.c", "channel_layout.c",
            "color_utils.c", "crc.c", "des.c", "dict.c", "display.c", "downmix_info.c",
            "encryption_info.c", "error.c", "eval.c", "fifo.c", "fixed_dsp.c", "float_dsp.c",
            "frame.c", "hash.c", "hdr_dynamic_metadata.c", "hmac.c", "hwcontext.c",
            "hwcontext_mediacodec.c", "imgutils.c", "integer.c", "intmath.c", "lfg.c", "lls.c",
            "log.c", "log2_tab.c", "lzo.c", "mastering_display_metadata.c", "mathematics.c",
            "md5.c", "mem.c", "murmur3.c", "opt.c", "parseutils.c", "pca.c", "pixdesc.c",
            "pixelutils.c", "random_seed.c", "rational.c", "rc4.c", "reverse.c", "ripemd.c",
            "samplefmt.c", "sha.c", "sha512.c", "slicethread.c", "spherical.c", "stereo3d.c",
            "tea.c", "threadmessage.c", "time.c", "timecode.c", "tree.c", "twofish.c", "tx.c",
            "utils.c", "xga_font_data.c", "xtea.c",
            "arm/float_dsp_init_cortexm.c",
        }

        -- libavcodec：
        local avcodec_files = {
            -- AAC 音频解码族
            "aacdec.c", "aacps_float.c", "aacpsdsp_float.c", "aacsbr.c", "aactab.c",
            "adts_header.c", "cbrt_data.c", "fft_float.c", "kbdwin.c", "mdct15.c",
            "mdct_float.c", "mpeg4audio.c", "sbrdsp.c", "sinewin.c",
            -- H.264 解码族
            "cabac.c", "h2645_parse.c", "h264_cabac.c", "h264_cavlc.c", "h264_direct.c",
            "h264_loopfilter.c", "h264_mb.c", "h264_parse.c", "h264_parser.c",
            "h264_picture.c", "h264_ps.c", "h264_refs.c", "h264_sei.c", "h264_slice.c",
            "h264chroma.c", "h264data.c", "h264dec.c", "h264dsp.c", "h264idct.c",
            "h264pred.c", "h264qpel.c",
            -- MPEG-4 Part2 / Xvid 解码族
            "error_resilience.c", "me_cmp.c", "mpeg4video.c", "mpeg4video_parser.c",
            "mpeg4videodec.c", "xvididct.c",
            -- H.263 解码族
            "h263.c", "h263_parser.c", "h263data.c", "h263dsp.c", "h263dec.c", "ituh263dec.c",
            -- MPEG-1/2 解码族
            "golomb.c", "mpeg12.c", "mpeg12data.c", "mpeg12dec.c", "mpeg12framerate.c",
            "mpeg_er.c", "mpegpicture.c", "mpegutils.c", "mpegvideo.c",
            "mpegvideo_motion.c", "mpegvideo_parser.c", "mpegvideodata.c", "mpegvideodsp.c", "rl.c",
            -- DSP / IDCT / 像素处理
            "blockdsp.c", "fdctdsp.c", "hpeldsp.c", "idctdsp.c", "jfdctfst.c", "jfdctint.c",
            "jrevdct.c", "pixblockdsp.c", "qpeldsp.c", "simple_idct.c", "videodsp.c",
            -- 编解码框架 / 工具
            "allcodecs.c", "avdct.c", "avpacket.c", "avpicture.c", "bitstream.c",
            "bitstream_filter.c", "bitstream_filters.c", "bsf.c", "codec_desc.c",
            "codec_list.c", "decode.c", "encode.c", "imgconvert.c", "mathtables.c",
            "null_bsf.c", "options.c", "parser.c", "parser_list.c", "parsers.c",
            "profiles.c", "raw.c", "startcode.c", "utils.c",
            -- Cortex-M7 汇编支持
            "arm/fft_init_cortexm.c", "arm/hpeldsp_init_cortexm.c",
            "arm/idctdsp_init_cortexm.c", "arm/pixblockdsp_init_cortexm.c",
        }

        local ffmpeg_file_options = thirdparty_file_options()
        for _, f in ipairs(avutil_files) do
            add_files(h264_root .. "/libavutil/" .. f, ffmpeg_file_options)
        end
        for _, f in ipairs(avcodec_files) do
            add_files(h264_root .. "/libavcodec/" .. f, ffmpeg_file_options)
        end

        -- ---- MP4 解复用 + 解码协调层 ----
        add_files(mp4player_src .. "/video_decode/mp4_decode.c",
            {forceincludes = {"msvc_attr_stub.h"}})
        add_files(mp4player_src .. "/video_decode/video_rb.c")
        -- YUV 帧队列（解码与渲染解耦），mp4_decode.c 的 movie_render_thread 依赖
        add_files(mp4player_src .. "/video_decode/yuv_rb.c")
        -- mp4_decode.c 按 codec 分派解码器: video_decoder_find_if / audio_decoder_find_if
        add_files(mp4player_src .. "/video_decode/video_decoder_if.c")
        add_files(mp4player_src .. "/video_decode/audio_decoder_if.c")
        -- audio_decoder_if.c 分派表引用的两个适配器（ENABLE_FFMPEG_AACDEC / ENABLE_MP3_DECODER 默认都开）
        add_files(mp4player_src .. "/video_decode/ffmpeg_aac_adapter.c")
        add_files(mp4player_src .. "/audio_decode/mp3_adapter.c")
        -- ---- platform port（已适配 LuatOS VFS，仅含 luat_mp4player_port.c）----
        add_files(mp4player_src .. "/port/luat_mp4player_port.c")

        -- ---- PC audio stubs（替代 CCM42xx DAC/DMA/I2S 硬件驱动）----
        add_files("stubs/mp4player/dac_sound_pc.c")
        add_files("stubs/mp4player/i2s_sound_pc.c")
        add_files("stubs/mp4player/sys_dac_pc.c")

        add_includedirs(mp4player_src .. "/audio_decode/mp3")
        add_files(mp4player_src .. "/audio_decode/mp3/mp3player.c")

        -- ---- mplayer API 层（components/mplayer）----
        -- 与设备侧同样编 binding + src; 并在 port/luat_base_mini.c 里用
        -- LUAT_USE_MPLAYER 把 {"mplayer", luaopen_mplayer} 注册进 Lua 表。
        -- 注意: 非 GUI 构建的 display 后端由 stubs/mp4player/luat_display_pc.c 提供
        -- 无头 sink(见该文件注释), 故 mplayer.set_rect 可用、逐帧 disp_output 会真的
        -- 跑起来, 只是不上屏; GUI 构建则用真 display 组件, 此时无头 sink 不参与。
        add_defines("LUAT_USE_MPLAYER=1")
        add_includedirs(luatos.."components/mplayer/inc")
        add_files(luatos.."components/mplayer/src/*.c")
        add_files(luatos.."components/mplayer/binding/*.c")
        -- YUV420P -> RGB565: 设备侧由 video_decode/yuv_rgb_565.s(Thumb-2) 提供
        add_files("stubs/mp4player/yuv_rgb_565_pc.c")
        -- luat_display_get_default() 的提供方(二选一, 不可重复定义)
        if not use_gui then
            add_files("stubs/mp4player/luat_display_pc.c")
        end
    end
target_end()
