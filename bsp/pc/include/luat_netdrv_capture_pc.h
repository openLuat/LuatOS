#ifndef LUAT_NETDRV_CAPTURE_PC_H
#define LUAT_NETDRV_CAPTURE_PC_H

/* Main/Lua thread only: initialize before network threads, drain on shutdown. */
int luat_netdrv_capture_pc_init(void);
void luat_netdrv_capture_pc_stop(void);

#endif
