# Safe points and rollback (2026-11-17)

This records the known-good state **before** the in-process camd
integration and the current Stage 1 state.  Nothing in this document is
flashed; all device images are `fastboot boot`ed from `/tmp`.

After the 2026-12-04 rebase, `master` is the fork's work squashed onto
the old fork point `c3ee20eb` (six topic commits), and the integration
with upstream lives on `master-20261112-rework`; see section 5.  The
original `master` is kept as `master-20261112`; see
[STAGE1-CAMERA-IN-PROCESS.md](STAGE1-CAMERA-IN-PROCESS.md) for the Stage 1
commit IDs, build flags and verification evidence.  The pre-integration
snapshot (`stable-pre-camd-integration` /
`pre-camd-integration-2026-11-17`, `1292199`) is still the fallback if
Stage 1 has to be abandoned.

## 1. Kernel — in-tree branch (no build-time patches)

| item | value |
|---|---|
| `linux/` submodule branch | `airgap/cam-xz-wipe` (shared with krux-nexus) |
| submodule commit | `d10a28ee249` ("camera: make quiesce teardown paths idempotent"), preceded by `1d2a76cd835` (CPP timeout NULL guard) |
| parent | `airgap/cam-xz-wipe` (`cc17c59739b`, the camera/wipe branch) |
| outer commit pinning it | `b59c19d` (the old `airgap/cam-xz-wipe-kern` branch is retired) |

The branch already contains the full `tools/kernel/patches/kern-nexus-kernel.patch`
series (inherited from `airgap/cam-xz-wipe`) **and** the CPP timeout NULL
guard from `tools/kernel/patches/cpp-timeout-null-guard.patch`, committed
in-tree.  The patch files are retained for reference/bootstrapping only;
`scripts/build-kernel.sh` applies any patch that is not yet present and
skips the rest, so building from this branch is idempotent.

To return to this kernel state:

```sh
cd /home/user/Develop/src/kern-nexus/linux
git checkout airgap/cam-xz-wipe
git reset --hard d10a28ee249
cd ..
# the outer tree at b59c19d already pins this exact commit
```

## 2. Outer tree snapshot before integration

| item | value |
|---|---|
| branch | `stable-pre-camd-integration` |
| tag | `pre-camd-integration-2026-11-17` |
| commit | `1292199` |
| parent commits | `3fcbd64` (Stage 0 seam), `b2e2795` (CPP patch), `a3bee97` (camd idle CPU) |

Everything up to and including the verified teardown/restart work is in
this snapshot.  To roll back the whole outer tree:

```sh
cd /home/user/Develop/src/kern-nexus
git checkout stable-pre-camd-integration      # or: git checkout pre-camd-integration-2026-11-17
git submodule update --init linux            # pins d10a28ee249
bash scripts/test.sh
bash scripts/build-all.sh
```

## 3. What was verified at the safe point

* Host suites: `scripts/test.sh` passes (sighash, SeedKeeper, cUR, QR, 12/12 k_quirc).
* Kernel: CPP guard patch applied, no `[REI]` instrumentation in the
  pinned branch (the instrumented kernel lives only on the separate
  worktree `camera-re-instr` at `/tmp/opencode/linux-instr`).
* Teardown/restart (experimental branch, not the shipped image):
  5/5 cycles served fresh frames; AF sweep moved focus; 10-min idle with
  camd stopped gave 40→32 C and ~3.6 mA, then a fresh frame on restart;
  no watchdog, write-master, ping-pong or panic events.
* The device was restored to the project audit image with the committed
  camd `md5 8900181b7c6198d146829c5daa380ca5` and is healthy.

## 4. Experimental branches (not safe points)

* `camera-stream-exp` — camd teardown/restart + bridge respawn experiments.
* `camera-re-instr` (in the `linux/` submodule) — kernel with `[REI]` printks
  used for the RE; do not build firmware from it.

## 5. 2026-12-04 upstream rebase

The `kern/` fork was squashed onto its old fork point and then rebased
onto `odudex/Kern` master:

| item | value |
|---|---|
| upstream base | `odudex/master` `89b2051` (2026-12-04) |
| squashed fork point | `c3ee20eb` ("bump libwally to 1.6.1") |
| squashed branch | `master` — six topic commits: build, psbt, camera, entropy, seedkeeper, settings |
| integration branch | `master-20261112-rework` — upstream master + the six topics + the port commits |
| pre-rebase backup | `master-20261112` (old tip `71cb395`, outer `fb9015b`) |
| outer integration tip | `714a3e4` (pins the rework kernel and the two port fixes) |
| libwally pin | `9ef3f1b` (odudex `tapscript-pr-v20`, has the MuSig/miniscript flags) |
| cUR pin | `94665e6` |

The rework branch also carries:

* `psbt: port unified signing to the split core` — unified sighash moved
  into `psbt_audit.c`/`psbt_sign.c`, tests included.
* `camera: port the Y8 scanner path to the split engine` — gray decode,
  crop maps, tap-focus/exposure controls in `scanner_engine.c` and
  `qr_scanner.c`.
* `camera: port the Y8 entropy page to the pipeline rewrite` — L8
  preview, 256-bin entropy, flip and controls.
* `nexus5: run Secure Boot through the simulator stub` — the only new
  ESP-only source upstream added.
* `nexus5: reset the panel page before LVGL maps the framebuffer` —
  prevents a stale recovery page when the panel opens on page 1.

Device verification on the rework image: boot, QR scan and parse, Y8
entropy capture to a digest, SeedKeeper menu, clean dmesg.  Host suites
pass with the pinned mbedTLS.

To return to the pre-rebase state:

```sh
cd /home/user/Develop/src/kern-nexus
git checkout master-20261112
git submodule update --init kern
git -C kern checkout master-20261112
```

## 6. Rules that still apply

* Never flash `boot`; development is `fastboot boot` only.
* Delivered image goes to `recovery` (`mmcblk0p20`).
* Build products stay under `/tmp/kern-nexus` or
  `/tmp/opencode/camera-stream-exp-build`, never in the checkout.
* Any in-process camd work is behind `KERN_CAMERA_IN_PROCESS` (default OFF)
  until it passes the full device verification.
