# MSM8974 camera stack: mainline Linux porting recommendations

**Target:** MSM8974, rear IMX179 camera, custom `kern-nexus` / `camd` workflow  
**Reference implementation:** `airgap-cam-wipe`, commit `9f0e20f` on `origin/lineage-23.2` (`59eb6b5`)  
**Goal:** Preserve reliable QR scanning, entropy capture, and SeedKeeper camera functionality on a modern Linux kernel, without requiring the Android Camera HAL.

## Executive recommendation

**Port the smallest proven capture path, not the entire legacy Qualcomm `camera_v2` stack.** Keep the existing working kernel as a behavioral reference. Reuse modern MSM8974 infrastructure where available (notably CCI); adapt sensor configuration and the missing CSI/VFE hardware support; preserve only the `camd` ABI actually needed. Treat CPP as a separate, conditional milestone rather than an automatic dependency.

The current implementation bypasses the vendor Android Camera HAL, **but is not kernel-only**: `camd` drives CPP and uses legacy V4L2/ioctl interfaces. Avoiding the Android HAL simplifies the migration; it does not remove CSIPHY, CSID, ISPIF, VFE, DMA, or buffer-ownership work.

## What is already known to work

- Rear-camera pipeline passes QR scan/decode, entropy capture, and SeedKeeper menu smoke tests (2026-12-04/06).
- No watchdog, write-master, or stall events were observed in those tests.
- The legacy driver has been patched for ISP-to-CPP buffer ownership, `y_only` completion behavior, CPP timeouts, firmware fallback, and idempotent teardown.
- Front MT9M114B camera is **not validated**: one attempt watchdog-rebooted the device. Keep it outside initial scope.

These are reported project observations, not independent validation on a new kernel.

## Recommended scope and architecture

| Layer | Recommendation | Main concern |
|---|---|---|
| IMX179 | Reuse CAF sensor register tables, timing and power sequence; adapt to current I2C, clocks, regulators, GPIO APIs | Correct MIPI lane, clock and mode configuration |
| CCI | Prefer existing mainline MSM8974 CCI support | Device-tree integration and probe order |
| CSIPHY / CSID / ISPIF | Port the required MSM8974 hardware setup and IRQ behavior, using CAF register logic as reference | SoC-specific register layout, clocks and routing |
| VFE 4.0 | Port only the raw/luma capture and write-master/DMA paths needed by `camd` | Interrupt masks, frame completion, DMA/IOMMU, teardown |
| CPP | **Defer pending proof it is essential** for consumed frames | Firmware, buffer identity, timeouts, extra DMA path |
| Buffer manager | Replace implicit frame-count retention with explicit per-buffer ownership | Reuse while CPP or userspace still reads |
| Userspace ABI | Initially preserve the minimal working `camd` ioctl contract, or implement a narrow compatibility shim | Avoid simultaneous kernel and userspace rewrites |
| Android Camera HAL | Do not port | Not required by this application |

A modern CAMSS/V4L2 implementation may be useful as a reference or eventual upstream architecture, but full integration is **not a prerequisite** for a project-specific capture interface. Conversely, retaining the legacy ioctl contract can be the quickest bring-up route.

## Critical design changes

### 1. Make buffer identity and lifetime explicit

Current fixes:
- `msm_isp_last_divert_{idx,session,stream}` selects the last ISP-diverted buffer for CPP.
- `MSM_ISP_HOLD_FRAMES=2` delays return to the ISP pool.

These are effective in the tested workload but fragile: the globals are accessed across IRQ and ioctl contexts without locking, and a two-frame delay is not proof that CPP or `camd` has finished. The documented userspace copy/demosaic/downscale latency exceeds 100 ms.

For the new driver:
- Assign each captured frame an identity and its actual DMA buffer.
- Track ownership or references through **ISP writing → ready → CPP (if used) → userspace consumption → returned to ISP**.
- Use appropriate locking and DMA synchronization; do not infer the current buffer from a global last-divert index.
- Return buffers only after explicit consumer completion, not after a fixed number of frames.
- Test with deliberately delayed consumers, frame drops, and stream restarts.

If preserving the old driver initially, keep the proven two-frame hold until the replacement protocol is verified. Do not silently remove it during bring-up.

### 2. Preserve the `y_only` hardware fixes

The project uses an NV12-configured stream but consumes luma. Its working kernel:
- Completes on the Y write master alone.
- Restricts relevant plane loops to plane 0.
- Clears stale per-write-master IRQ enables.
- Reapplies the composite mask and clears CAMIF error IRQ bit 0 after vendor register uploads.
- Skips stats IRQ processing when stats operations are absent.

Treat these as **required behavioral constraints** when reproducing the VFE path. Verify the new interrupt masks against the actual configured capture mode rather than copying register values blindly.

### 3. Determine whether CPP is truly necessary

Before porting CPP, trace the actual `camd` data flow:
- Which buffers does `camd` read: VFE output, CPP output, or both?
- What CPP operations are programmed: scaling, cropping, format conversion, rotation, or other processing?
- Can the required luma/raw image be obtained directly from VFE?

If direct VFE output satisfies QR/entropy requirements, omit CPP and its firmware, timer, DMA and buffer-management dependencies. If CPP is required, migrate it **after** stable VFE capture and preserve the known timeout policy: drop the timed-out frame rather than attempting the vendor firmware reload/resend path that panicked the device.

### 4. Modernize firmware loading, do not transplant the old workaround by default

The Linux 3.4 bare-boot firmware servant exists because `request_firmware()` waited roughly 60 seconds for an unserved userspace request, exceeding `camd`'s stream-on deadline. On a new kernel, first test standard direct firmware loading with the blob staged in the initramfs or expected firmware search path. Handle missing firmware cleanly. Keep a custom servant only if measurements show it is still necessary.

### 5. Preserve teardown idempotence and error behavior

`camd` quiesce and node close can overlap. Keep double-close/release paths safe for ISP, vb2, CCI and actuator operations. Also retain:
- `-ENODATA` for an empty CPP event queue if CPP remains.
- Safe handling of missing `processed_frame` and failed firmware requests.
- Failure-only, rate-limited pool/queue diagnostics.
- No unconditional kernel-context writes to `/data/local/tmp`.

## Practical migration sequence and acceptance gates

1. **Freeze a known-good reference.** Archive source revisions, device tree, firmware blobs, camera mode tables, `camd` ioctl sequence and working test logs. Capture initialization/stream-on/stream-off register traces for CSIPHY, CSID, ISPIF and VFE, plus IRQ and buffer transitions. Keep traces bounded and avoid logging sensitive captured image content.
2. **Bring up sensor control.** Validate regulators, reset, master clock, CCI/I2C, IMX179 identification and mode programming. **Gate:** repeatable probe and clean power cycling.
3. **Bring up CSI and VFE capture.** Implement the minimal receiver, routing, write-master, interrupt and DMA path. Start with a single frame and then a sustained raw/luma stream. **Gate:** correct frame dimensions/stride, no write-master or CAMIF errors, no DMA faults.
4. **Implement explicit buffer ownership.** Validate producer/consumer sequencing, delayed consumers, dropped frames, pool exhaustion and stream restart. **Gate:** no stale/half-written frames or permanent pool drain under stress.
5. **Connect `camd` through a minimal interface.** Retain only necessary legacy ioctls or provide a narrow new interface; keep the known-good application processing behavior. **Gate:** QR decode and entropy capture operate reliably.
6. **Add CPP only if demonstrated necessary.** Stage firmware, preserve timeout-drop semantics and test recovery from missing firmware and paused streams. **Gate:** no kernel panic, wrong-buffer submission or indefinite stall.
7. **Harden teardown and repeatability.** Exercise rapid start/stop, interrupted capture, failed probe, missing firmware and repeated release. **Gate:** clean recovery without watchdog reboot, resource leak or double-free.
8. **Defer front camera.** Investigate MT9M114B watchdog behavior only after the rear pipeline is stable.

## Risks to prioritize

1. **VFE 4.0 hardware integration:** largest likely block; the sensor driver alone cannot deliver captured frames.
2. **DMA/IOMMU correctness:** address mapping, cache coherency, buffer lifetime and teardown differ from legacy Qualcomm infrastructure.
3. **Hidden `camd` ABI dependencies:** vendor register uploads and custom ioctls may encode hardware assumptions not evident from the sensor driver.
4. **`y_only` IRQ behavior:** dropping the custom mask/completion changes can recreate tasklet floods and stalls.
5. **CPP necessity:** porting it unnecessarily adds firmware and synchronization complexity; removing it prematurely may change image semantics.
6. **Single-stream assumptions:** current global buffer identity is only documented for one diverting stream; do not generalize it without redesign.

## Immediate investigation checklist

- [ ] Trace `camd` calls and identify exactly which VFE and CPP buffers it consumes.
- [ ] Record CPP command/configuration payloads to determine whether its output is required.
- [ ] Capture a reproducible working rear-camera register and IRQ trace on the existing kernel.
- [ ] Inventory `camera_v2` dependencies on MSM-specific memory, IOMMU, clock, IRQ and vb2 helpers.
- [ ] Compare MSM8974 CSIPHY/CSID/ISPIF/VFE hardware against supported mainline CAMSS variants; do **not** assume register compatibility.
- [ ] Define an explicit frame/buffer ownership protocol before replacing the hold ring.
- [ ] Define success using the actual QR/entropy workflow, not merely sensor probe or frame interrupts.

## Bottom line

**This is a feasible staged hardware-porting investigation, not a simple IMX179 driver recompile.** The project has already removed the vendor Android HAL dependency and proved a narrow rear-camera workload. The best path is to reproduce the working sensor-to-VFE capture path on the modern kernel, make buffer ownership correct by construction, keep `camd` compatibility narrow, and port CPP only if its output is demonstrably required.

*Basis: user-provided `airgap-cam-wipe` documentation and the preceding technical discussion. Hardware compatibility and exact effort remain to be validated against the target modern kernel and source trees.*
