PROJECT = "Air8902"
VERSION = "000.999.000"

sys = require("sys")

assert(fskv.init(), "Air8902 fskv init failed")
assert(pm.power(pm.WORK_MODE, 0), "Air8902 normal power mode failed")

log.info("main", PROJECT, VERSION, "进入工牌业务模式")
require("gallery")

sys.run()
