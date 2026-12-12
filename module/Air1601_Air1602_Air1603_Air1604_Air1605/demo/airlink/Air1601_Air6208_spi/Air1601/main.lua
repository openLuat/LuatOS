--[[
@module  main
@summary LuatOS用户应用脚本文件入口，总体调度应用逻辑
@version 1.0
@date    2026.12.11
@usage
本demo演示的核心功能为：
1. 通过 AirLink over SPI（HSPI）初始化 Air6208 外挂 WiFi 网络连接。
2. Air1601 与 Air6208 进行数据交互（sdata / ping / statistics）。
3. 通过 HTTP GET 请求测试网络连接情况。

Air6208 侧使用官方 AirLink 从机固件（no-VM），无需烧录任何脚本。
]]
--[[
必须定义PROJECT和VERSION变量，Luatools工具会用到这两个变量，远程升级功能也会用到这两个变量
PROJECT：项目名，ascii string类型
        可以随便定义，只要不使用,就行
VERSION：项目版本号，ascii string类型，按 "XXX.YYY.ZZZ" 三段格式定义
]]
PROJECT = "Air1601_Air6208_airlink_spi"
VERSION = "001.999.000"

-- 在日志中打印项目名和项目版本号
log.info("main", PROJECT, VERSION)

-- 如果内核固件支持wdt看门狗功能，此处对看门狗进行初始化和定时喂狗处理
-- 如果脚本程序死循环卡死，就会无法及时喂狗，最终会自动重启
if wdt then
    -- 配置喂狗超时时间为9秒钟
    wdt.init(9000)
    -- 启动一个循环定时器，每隔3秒钟喂一次狗
    sys.timerLoopStart(wdt.feed, 3000)
end

-- 加载功能模块
require "network_airlink"

-- 用户代码已结束---------------------------------------------
-- 结尾总是这一句
sys.run()
-- sys.run()之后不要加任何语句!!!!!因为添加的任何语句都不会被执行
