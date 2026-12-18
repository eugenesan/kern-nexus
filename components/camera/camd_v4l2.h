/*
 * camd_v4l2.h -- V4L2/media-controller transport for camd on the
 * 6.16/7.3 kernels.
 *
 * Built only with CAMD_V4L2; camd.c's 3.4 (MSM) transport is
 * untouched when the define is absent.  This TU uses the system
 * <linux/videodev2.h> ABI and therefore must not be included from
 * files that use camd's v4l2_caf.h shim (3.4 layouts).
 *
 * Pipeline (hammerhead, mirror of the camtest harness):
 *   imx179 -> msm_csiphy0 -> msm_csid0 -> msm_ispif0 -> msm_vfe0_rdi0
 * Single-path links, SBGGR10 everywhere, video node negotiated to
 * V4L2_PIX_FMT_SBGGR10P, MMAP buffers.  Frames are unpacked from
 * packed MIPI RAW10 to 8-bit Bayer (top bits, stride == width) in a
 * staging buffer -- the exact sample layout camd's CAMIF_RAW
 * processing expects from the 3.4 ISP.
 */
#ifndef CAMD_V4L2_H
#define CAMD_V4L2_H

#include <stdint.h>

/* Full pipeline setup through STREAMON.  Returns 0 on success. */
int camd_v4l2_open(int width, int height);
/* STREAMOFF (idempotent).  Buffers stay mapped. */
void camd_v4l2_close(void);
/* Video fd (for poll), sensor subdev fd (-1 until open), counts. */
int camd_v4l2_fd(void);
int camd_v4l2_sensor_fd(void);
int camd_v4l2_buf_count(void);
void *camd_v4l2_buf_base(int index);

/* DQBUF one filled frame; outputs caf-free values for the caller.
 * *ts_ns (may be NULL) receives the vb2 capture timestamp,
 * CLOCK_MONOTONIC nanoseconds, so the caller can drop frames that
 * sat in the kernel ring while userspace was busy. */
int camd_v4l2_dqbuf(int *index, unsigned *sequence, unsigned *bytesused,
		  uint64_t *ts_ns);
/* Requeue a buffer index. */
int camd_v4l2_qbuf(int index);
/* Unpack buffer `index` (just dequeued) to 8-bit Bayer staging;
 * returns width*height bytes, row stride == width. */
unsigned char *camd_v4l2_unpack8(int index);

/* Sensor exposure/gain via V4L2 ctrls on the sensor subdev.  Values
 * are the IMX179 register values (exposure lines, analogue gain);
 * the 6.16/7.3 driver wraps writes in group hold. */
int camd_v4l2_set_exposure_gain(int exp, int gain);
int camd_v4l2_read_exposure_gain(int *exp, int *gain);

/* DW9714 lens subdev.  Step domain is camd's (0..44, see
 * cam_actuator.h); mapped to raw DAC codes as
 * ACT_INITIAL_CODE + step * ACT_CODE_PER_STEP (the vendor HAL's
 * convention).  Init is lazy: the fd opens on first move, while
 * streaming (the chip is unpowered before that and pre-stream
 * opens cause CCI timeout storms). */
int camd_v4l2_actuator_init(int step);
int camd_v4l2_actuator_move(int step);

#endif /* CAMD_V4L2_H */
