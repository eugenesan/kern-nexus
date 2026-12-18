#pragma once
#include_next <bsp/esp-bsp.h>

esp_err_t bsp_wifi_coproc_disable(void);

/* Paint a square 8-bit luma frame straight into fb0, rotated 90 deg
 * clockwise into the upright portrait orientation and expanded to
 * XRGB8888.  Scanner preview on Nexus 5: no scaling, no LVGL copy. */
void bsp_display_blit_l8_rot90cw(const unsigned char *src, int src_w,
                                 int src_h, int dst_x, int dst_y);
