# Kernel camera changes (`airgap-cam-wipe`)

This documents the camera commit on the `airgap-cam-wipe` kernel branch:

```
9f0e20f camera: VFE/CPP buffer ownership, diagnostics and teardown
```

It is a squash of the MSM8974 `camera_v2` work developed on the retired
`airgap/cam-xz-wipe` branch.  Everything below is on top of
`origin/lineage-23.2` (`59eb6b5`); no other kernel files are touched by
this commit.

## 1. The problem

The stock `camera_v2` stack assumes the vendor HAL owns the whole frame
flow.  kern-nexus drives the CPP from `camd` (userspace), and three
properties of the stock stack break under that ownership:

1. **Buffer ownership is split.**  The ISP writes into buffers from the
   ISP buffer manager; the CPP reads them through its own manager.
   Nothing in this stack ever returns a diverted ISP buffer to the ISP
   pool, so the pool drains after a few frames and the stream stalls.
2. **Userspace guesses the CPP input buffer.**  ISP and CPP take buffers
   from the same pool in different orders, so the index userspace passes
   to the CPP is regularly the wrong buffer — the blank/stale frame that
   blinks through the preview.
3. **Teardown races.**  camd's quiesce releases the stream before the
   V4L2 nodes are closed, so closes and CCI releases arrive twice.

## 2. Buffer ownership (the core change)

`msm_isp_axi_util.c`:

- `msm_isp_last_divert_{idx,session,stream}` record, for every diverted
  frame, which buffer the ISP actually wrote.  They are exported so
  `msm_cpp.c` can read them.
- `msm_isp_hold_buf()` keeps a written buffer out of the pool for
  `MSM_ISP_HOLD_FRAMES` (2) frames, then returns it with `put_buf()`.
  Two frames is the tuned value: userspace copies, demosaics and
  downscales for over 100 ms, so a one-frame hold returned the buffer
  while the CPP was still reading it.
- `msm_isp_release_held_buf()` returns everything still held when a
  stream goes away.
- The same hold-and-release is applied on the `buf_done()` failure path:
  if the shared-buffer accounting refuses the done, the buffer is held
  and returned by the ring instead of being lost.

`msm_cpp.c` (`msm_cpp_cfg`):

- Before fetching buffer info, the requested input index is replaced
  with `msm_isp_last_divert_idx` when session/stream match the frame's
  identity.  This is the fix for failure mode 2 above.

> The `msm_isp_last_divert_*` globals assume one diverting stream at a
> time (true for kern-nexus).  They are not locked; the ISP IRQ writes
> them and the CPP ioctl reads them.

## 3. Luma-only (`y_only`) stream

camd streams NV12 but only consumes luma.  Two stock behaviours flood the
ISP tasklet queue on such a stream, so both are masked for `y_only`
streams only:

- Composite completion is taken on the Y write master alone
  (`msm_isp_axi_reserve_comp_mask`, `msm_isp_get_done_buf` plane loops
  stop at plane 0; `msm_isp40.c` clears stale per-WM IRQ enables).
- After every vendor register upload, `msm_isp_proc_cmd` re-applies the
  composite mask and clears the CAMIF error bit (`irq_mask1` bit 0),
  because the vendor program re-enables them.
- `msm_isp_process_stats_irq` returns early when the stats ops are not
  configured (the CAMIF_RAW path never requests stats streams).

`y_only` is a new field on `msm_vfe_axi_stream_request_cmd`
(`include/media/msmb_isp.h`) copied into `msm_vfe_axi_stream`.

## 4. CPP robustness

- **Timeouts drop the frame.**  The vendor reload-and-resend path writes
  CPP registers from a workqueue; on this device that aborts and panics
  the kernel.  `msm_cpp_do_timeout_work` now logs and returns without
  touching hardware or re-arming the timer.  It also captures
  `expired_dev` before the timer-index juggling (the old code reloaded
  firmware into whichever device the *other* slot named) and returns
  quietly when `processed_frame` is NULL (a timer left armed by a stream
  pause) instead of dereferencing it.
- **Empty event queue is `-ENODATA`, not a fault**
  (`msm_cpp_subdev_ioctl`).
- **Firmware:** `cpp_load_fw` no longer dereferences a failed
  `request_firmware()` (that was a NULL `fw->size` oops).  On failure it
  reads the blob itself from `/lib/firmware` (`cpp_read_fw_file`),
  because recovery's ueventd only serves the device-tree firmware
  region.  `camd` also stages the blob; the kernel copy is the fallback
  that makes the second copy unnecessary but harmless.
- **DMI-64 layout:** the camera2 HAL sends the low half after the high
  half; `VFE_READ_DMI_64BIT` validation now accepts either order
  (the table it sends is all zeros).

## 5. Teardown idempotence

A quiesce releases the stream, then V4L2 closes the nodes.  These paths
are now quiet no-ops instead of errors:

| site | before | after |
|---|---|---|
| `msm_isp_close_node` | `pr_err` + `-ENODEV` on double close | debug log, return 0 |
| `msm_vb2_buf_cleanup` | `pr_err` on NULL stream | `pr_debug`, return |
| `msm_cci_release` | `pr_err_ratelimited` + `-EINVAL` | `CDBG`, return 0 |
| actuator release failure on close | error | treated as already released |

## 6. Diagnostics: kept, gated, removed

| diagnostic | state |
|---|---|
| actuator `act_log` → `/data/local/tmp/actuator_seq.log`, `actuator_dump_set_info` → `actuator_info.bin` | **removed** (2026-12-06): unconditional file writes from kernel context in a delivered kernel |
| CPP frame dump (`cpp_dump_frames`) | **default 0** since 2026-12-06 (was 64); still available as a module parameter for bench work |
| vb2 pool trace (`msm_vb2_dump_pool`) | kept: failure path only, rate-limited to 1/s |
| ISP bufq dump (`msm_isp_dump_bufq`) | kept: failure path only (`get_buf` finds nothing) |
| per-50-frame `pr_info` in ISP done / CPP notify | kept: cheap, rate-limited by construction |
| `[REI] cpp timeout` log tag | kept name; the guard it labels is production code now, the tag is a leftover worth renaming |

**Firmware serving in bare boots.**  With no ueventd, the kernel's
`request_firmware` for the CPP blob waits out its full 60 s uevent
timeout before the fallback direct read — past camd's stream-on ACK
deadline, so the camera child died before publishing a frame.  Kern
as PID 1 therefore serves firmware itself: a small servant process
listens for kernel uevents (`FIRMWARE=` env maps the request to its
sysfs entry — 3.4 names entries by device, not file) and streams
blobs from the initramfs `/lib/firmware`, aborting unserved requests
after 2 s so the kernel's direct-read fallback can proceed at once.

## 7. Files

| file | change |
|---|---|
| `isp/msm_isp_axi_util.c` | last-divert globals, hold-and-release ring, `y_only` completion |
| `isp/msm_isp_util.c` | DMI-64 order, post-upload IRQ re-mask, idempotent close |
| `isp/msm_isp40.c` | clear stale per-WM IRQs for composite streams |
| `isp/msm_isp_stats_util.c` | NULL/ops guard in stats IRQ |
| `isp/msm_buf_mgr.c` | bufq dump on `get_buf` failure (diagnostic) |
| `isp/msm_isp.h`, `include/media/msmb_isp.h` | `y_only` fields |
| `msm_vb2/msm_vb2.c` | pool trace counters/dump, NULL-stream cleanup downgrade |
| `pproc/cpp/msm_cpp.c` | last-divert input selection, timeout drop + NULL guard, direct firmware read, `-ENODATA`, gated frame dump |
| `sensor/cci/msm_cci.c` | repeated release is a no-op |
| `sensor/actuator/msm_actuator.c` | (dumps removed, see §6) |

## 8. Verification

- Device: QR scan/decode, entropy capture and SeedKeeper menu work on
  this kernel (2026-12-04/06 smoke tests); no watchdog, write-master or
  stall events in dmesg.
- Front camera (MT9M114B): the one live attempt (2026-12-06, camd `front`
  argv) watchdog-rebooted the device; the kernel `mt9m114b` driver was not
  isolated as the cause.  See `hardware.md` §5.5 before retrying — the
  y-only/CPP work above is exercised only by the rear path.
- `MSM_ISP_HOLD_FRAMES` is tuned to camd's userspace copy latency.  If
  camd's pacing changes materially (in-process camd, different frame
  delay), re-check for the half-written-frame blink before changing it.
