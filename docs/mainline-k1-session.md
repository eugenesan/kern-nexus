# Mainline K1 session notes (2026‑12‑15)

Continuation context for work done on the `mainline-k1` branches
(kern‑nexus + kern submodule) against the mainline 6.16 kernel in
`~/Develop/src/android-nexus/linux` (branch `hammerhead/6.16`).
The long-form log with boot‑by‑boot evidence lives in
`android-nexus/docs/k1-progress.md`; this file is the kern‑nexus
side summary: what changed, where it lives, what can be ported
back to 3.4 `master`, and what state the tree/device are in.

## Branch map (all local, unpushed)

| Repo | Branch | Head | Notes |
|---|---|---|---|
| kern‑nexus | `mainline-k1` | `0b562fb` | mainline work |
| kern‑nexus | `master` | (unchanged) | pins kern @ `e4735f4` |
| kern (submodule) | `mainline-k1` | `a060786` | created 2026‑12‑16 from old `master` |
| kern (submodule) | `master` | `e4735f4` | **restored** to pre‑mainline state |
| linux (android‑nexus) | `hammerhead/6.16` | `8c103c2` | mainline 6.16.12 + hammerhead port |

**⚠️ Working-copy warning:** the `kern` submodule is currently
checked out on **`master` (e4735f4)**. Before building a mainline
image, check out the submodule's mainline branch first:

```
git -C kern checkout mainline-k1     # or: git submodule update
```

Building mainline images against kern `master` silently produces
a bare image with old capture/scanner code (it compiles fine —
there is no version guard). kern‑nexus `mainline-k1` records kern
at `a060786`; on that branch `git submodule update` also works.

bip138 submodule: untouched by this work (same commit `5d3cefb`
on both kern branches; its dirty working tree pre‑dates the
session and was preserved).

## What was done (commit order)

### Top‑line artifact (diagnosed + fixed)
Live camd log text (69 px segment, framebuffer row 0) traced to
PID1's stdout being `/dev/fb0` in bare boots: the exec'd camd
child inherited it and wrote `printf` lines as raw bytes into
the framebuffer. Fix (`d34fbb1`): child redirects stdout/stderr
to `/dev/console` before exec. Speculative BSP zeroing guards
were removed; `unbind_fbcon()` kept (no‑op on mainline kern
config where fbcon is compiled out; useful on 3.4).

### Diagnostic cleanup
`1998d1e` / kern `84de756`: removed the kmsg diagnostic helpers
added during bring‑up (camd/camd_ml/app_video + scanner/capture/
pipeline). Note: during removal the `shm_attach()` call was
briefly deleted with its log line — caught in diff review.

### Busybox spawn death (fixed, `f548555`)
Root cause: the classic `dup2(x, x)` trap. When the serial
transport fd lands on 0 (`open_serial` uses `O_CLOEXEC`, PID1's
stdin slot is free), `dup2(0,0)` is a no‑op that **keeps**
`FD_CLOEXEC`, so `exec` closed stdin and busybox exited on EOF
right after its prompt. Proven with probe binaries shipped as
`/bin/sh`. Fix: clear `FD_CLOEXEC` on fds 0/1/2 after dup2 in
`shell_busybox`, preset a sane termios for the child, restore
the transport termios after wait. Interactive busybox and
`scripts/screen-grab.py` now work end‑to‑end (UART and ACM).
Related: `cecefe4` (setsid + TIOCSCTTY for busybox) landed
earlier the same day and is part of the working recipe.

### Binned preview mode (publish 3.3 → 12.9 fps)
With no ISP/CPP in mainline CAMSS, software processing of the
full 3280×2464 frame capped publish at ~3.3 fps. Switched the
mainline camd path to the 3.4 shipped binned sensor mode
(1640×1232 → published 720×960): publish 12.9 fps, downscale
176→44 ms. Rig QR verified decodable from a binned raw frame
at best focus (camtest `sweepbin`, focus code 512) and
on‑device after the stripe fix below. Capture page crop made
runtime‑sized for 720‑wide frames (kern `a060786`).

### Green‑box striping (QR finder killer, fixed in `0b562fb`)
At 1.71× fractional downscale, some row segments contain no
green site and were skipped → dark stripe rows in the published
luma → quirc finder never located codes (host zxing also
failed). Fall back to all‑channel average for green‑less row
segments only (all‑channel box everywhere would alias worse —
see the existing comment at the generic sampler).

### AE adaptations for the raw domain
The inherited AE law was tuned for ISP‑tonemapped luma at
30 fps. Mainline adaptations (same law structure):
- Soft‑shoulder LUT in camd_ml (exponential asymptote 240,
  calibrated to p95≈190 at defaults) replacing the linear
  ×3 clamp that pegged highlights and limit‑cycled AE.
- `AE_SATURATED` 250→254 (clip branch no longer false‑fires
  on highlights).
- Tolerance 12→20, lock wake ±18→±30, factor clamps
  1.8/0.45 → 1.5/0.65, settle 800→350 ms, side‑count 2→3,
  manual hold 50→15 frames, frame delay 50→10 ms.
- Saturation‑aware walk‑down (×0.85 exposure steps, fine
  gain steps near target): level pegs at the LUT asymptote
  across a wide exposure range (sensor clip), then crashes
  through the deadband; gentle steps land in it instead of
  jumping over. AE now converges and locks at steady
  framing; recovery from full blockage takes ~5–15 s.
- Duplicate published frames are no longer re‑processed by
  the parent (frame_seq dedup) — re‑measuring the same frame
  ~5× had defeated AE's frame‑count hysteresis.

### AF adaptations
- Sharpness metric on native‑res bounce‑buffer greens
  (mainline only) instead of boxed 720p luma, plus
  settle‑window score averaging (3 frames): boxed‑luma
  scores were noise‑flat (±0.2 %) and peaked on noise.
- Range extended 45→72 steps (`cam_actuator.h`): close
  subjects (15–20 cm) focus beyond the vendor macro bound
  (code 565). AF settle 4→2 frames (final 3→2) in `0b562fb`
  predecessor (`a3e6f8f`).
- Scanner refocus gated on AE lock (`app_video_ae_locked()`):
  sweeps hold exposure, so sweeping into unsettled AE
  stalls recovery for the whole sweep. Budget 2→6 sweeps.

### Respawn robustness
- camd_ml STREAMON retry once after timeout; IMX179 driver
  retries timed‑out register writes (linux `8c103c2`). On
  respawn after idle quiesce the first sensor writes could
  hit a CCI timeout and abort the child (black preview
  until manual reopen).

### STREAMON hang / boot stall (investigated, not reproduced)
- STREAMON hard hang: extensive A/B boot loops (current
  kernel 4 boots + 8 cycles, pre‑GDSC kernel 3 boots,
  historical kernel+camtest combo 5 boots incl. delayed
  launches) — all clean. Features that changed since the
  wedges: camss‑video PM resume (`94f3e1d1`), scoped‑PM
  revert (`b3707ed8`), CCI GDSC power domain (`5847ab1f`).
  Exact camss73 mechanism unproven; bootloop harness (was in
  `/tmp/opencode/k1/bootloop.py`, tmpfs — may need recreating
  from `k1-progress.md` description) dumps D‑state stacks if
  it recurs.
- Early‑boot stall: log‑mined ~15 mainline boots; gaps are
  deterministic (fb0 @3.4 s → deferred‑probe retries @12.2 s
  → regulator cleanup @32.05 s). Not reproduced.

### camtest harness (android‑nexus `scripts/camtest.c`)
- `cycle2 DQBUF fail` fixed: requeue all buffers after
  STREAMON2 (vb2 STREAMOFF drops queued state) — camtest‑side
  bug, kernel was innocent.
- New `sweepbin` mode (binned + focus sweep) used for the
  binned decode proof above.

## Port‑back candidates for 3.4 (`master`)

Apply to kern‑nexus `master` (+ kern `master`) when convenient;
none are mainline‑only in mechanism:

| Change | Where | Port back? |
|---|---|---|
| Busybox FD_CLOEXEC clear + termios preset/restore | `bare_init.c shell_busybox` (`f548555`) | **Yes** — generic bug, same code path on 3.4 bare shell |
| setsid + TIOCSCTTY for busybox | `bare_init.c` (`cecefe4`) | Yes, harmless; likely unnecessary on 3.4 (transport already PID1 ctty) |
| camd child stdout → /dev/console | `kern_camera.c` (`d34fbb1`) | **Yes** — 3.4 bare PID1 stdout is also fb0; same leak |
| `unbind_fbcon()` in BSP | `bsp_nexus5.c` (`d34fbb1`) | Yes — stops printk drawing behind UI on 3.4 |
| Capture‑page runtime crop size | kern capture_entropy (`a060786`) | Yes — generic, no behaviour change at 800+ widths |
| Scanner refocus gate on AE lock | kern scanner_engine + `video.h` | Yes — generic improvement |
| Parent skip already‑processed frames | `app_video_camera.c` (`0b562fb`) | Yes — generic, transport‑independent |
| Scanner trigger 15f/5s → 8f/3s | kern scanner_engine (`3348d92`) | Careful — tuned for ~3–13 fps; at 30 fps the elapsed gate dominates, effect is minor either way |
| kmsg diagnostic removal | kern‑nexus `1998d1e`, kern `84de756` | **No** (wholesale) — removes diagnostics 3.4 users may want; cherry‑pick only if a specific line is a problem |
| AE/AF timing constants, LUT, saturation walk, AF raw metric, binned mode | camd/app_video/camd_ml (`a3e6f8f`, `0b562fb`) | **No** — tuned for no‑ISP software pipeline at 3–13 fps; 3.4's ISP‑fed constants are correct there |

## Current state / remaining issues

- Device (last boot): mainline85 (binned + all above) —
  QR decodes at steady framing, AE locks at steady framing,
  publish ~13 fps fresh. AF peak reliability at close range
  still marginal (scores flat even on raw greens at
  expo‑held sweeps); recovery from full blockage ~5–15 s;
  perceived display lag ~2 s despite fresh publish (display
  path contention unmeasured — parent prof counters exist
  behind the temporary diagk in `app_video_camera.c`).
- Temporary diagnostics still in tree (mainline‑k1 only):
  `diagk` in app_video_camera (spawn/connect/keepalive/AE
  decisions), scanner finder/decode logs + periodic
  `/tmp/kern/decodeframe.raw` dump (kern submodule), camd
  socket_thread listen log. Remove or throttle before
  considering mainline‑k1 mergeable to anything.
- Remaining work list (priority order, detail in
  `android-nexus/docs/k1-progress.md` “Remaining work”):
  OIS identification (SOLVED 2026‑12‑16: OnSemi LC898111A,
  EEPROM 0x50 reg 0x0700 = 0x01; OIS chip at 0x24 responds),
  proper `link_freq` (SOLVED 2026‑12‑16: 323.2 MHz computed
  from IMX179 PLL regs, same for binned/full; re-verified
  streaming on mainline101), EEPROM node (SOLVED 2026‑12‑16:
  24c64 8 KiB on CCI0 0x50 via at24 read-only, with a shared
  `camera-power` regulator platform driver so EEPROM reads
  power the module on demand; verified idle and during
  streaming on mainline105).  Remaining cleanup: temporary
  diagnostics still in tree. Parked: front camera (MT9M114B), GPU,
  Android 17 port, RAM‑wipe.  NFC beyond chip level is
  **tested/works** on mainline (user-confirmed 2026‑12‑16).
- `/tmp` is a 7.8 GB tmpfs shared by kernel objects, kern
  builds, images and logs — it filled to 96 % once; prune
  old boot images in `/tmp/opencode/k1` before parallel
  builds (copies remain in `android-nexus/build/`).

## Later session: 1080×1080 binned pipeline (mainline90‑92)

- Persistent `mode` knob now honoured on mainline (0=binned, 1=full).
- Binned mainline publishes centered **1080×1080** sensor-orientation
  frame 1:1 (demosaiced luma; `bc4c93b`).  Decoder reads it directly;
  kern preview uses `bsp_display_blit_l8_rot90cw()` into fb0 at
  y=420..1500 (1080×1920 panel) with single orientation transform,
  no LVGL scaling.  Capture page rotates 90° CW + 800² center crop.
  kern `21601d5`, `3f545d4`.
- AF settle time-based (120 ms + averaged frames) — fixed wobble at
  ~40 fps; scanner refocus cooldown starts at task start.
- Note for future merges: the 1080×1080 path assumes square frame
  geometry (native flag in scanner_engine); non-square full-res
  fallback keeps the old rotate+flip preview path.
- Verified on device: screen UR HD / UR MD animated / BBQr medium
  decode almost immediately; BBQr HD untested (no code available).
