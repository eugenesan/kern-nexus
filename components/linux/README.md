# components/linux/

Kernel build assets for the shared `../linux` tree (`KERNEL_TREE`;
there is no in-tree `linux/` submodule).  Three hammerhead kernels
live there, selected by `--kernel 3.4|6.16|7.3` (or branch name,
default 7.3 — the main working kernel):

| kernel | branch | builder |
|---|---|---|
| 7.3 | `qcom-msm8974-7.3.y-wipe` | `scripts/build-kernel-modern.sh` |
| 6.16 | `qcom-msm8974-6.16.y-wipe` | `scripts/build-kernel-modern.sh` |
| 3.4 | `airgap-cam-wipe` | `scripts/build-kernel.sh` |

`scripts/kernel-common.sh` resolves/validates the tree: its `HEAD`
must be the tip of the selected kernel's branch with no tracked
modifications (`git -C ../linux switch <branch>` to change; the
builder prints the fix command).  Past snapshots of these branches
(`hammerhead/6.16`, `hammerhead/7.3` in older checkouts) are historic
records under `docs/android-nexus/`.

## 3.4 kernel (airgap-cam-wipe)

The hammerhead 3.4 CAF tree (five topic commits on
`origin/lineage-23.2` at `59eb6b5`: camera, airgap wipe, usb, board,
config).  The branch is canonical — there is no patch series to
maintain (see "Former patches/" below).  The entry point is
`scripts/build-kernel.sh` (preamble: tree check, wipe selection; then
the air-gap builder body: toolchain detection, defconfig+profile
application, compile).  Shipped kernels build into
`$KERN_NEXUS_BUILD/ko` (dev shipped kernels into `ko-dev`, bare kernels
into `ko-bare-3.4`) via `KERNEL_OUT`
from `scripts/build-image-bare.sh`.

## 6.16 / 7.3 kernel profiles

For the 6.16/7.3 bare dev/release images (`scripts/build-image-bare.sh
--dev|--release --kernel 6.16|7.3`) `scripts/build-kernel-modern.sh`
builds the shared `../linux` tree with the tracked full-config
snapshot (`profiles/msm8974-kern-7.3.config` resp.
`profiles/msm8974-kern-6.16.config`; refresh via
`build-kernel-modern.sh save-config`, snapshot selected with
`KERNEL_CONFIG`) and writes `zImage+DTB = zImage-dtb`.  The 7.3
snapshot is byte-identical to its `../android-nexus` import; the 6.16
snapshot is the earlier kern-nexus one (the android-nexus 6.16 copy
lacks the wipe symbols).  As a guard the builder forces the
early-boot RAM wipe on top of the snapshot copy
(`QCOM_RAM_WIPE=y`, `QCOM_RAM_WIPE_ON_POWEROFF=y`,
`SYSCON_REBOOT_MODE=y` — both kernels default the wipe symbols off in
Kconfig), so both variants carry the wipe; release strips the shell
in the ramdisk instead.  The 3.4 defconfig/profile mechanism below
is unchanged.

## Layout

```
profiles/hammerhead.list        strip profile (force-OFF list, below)
profiles/hammerhead-keep.list   shipped keep-list (force on/off)
profiles/hammerhead-dev-nowipe.list
                                force the power-off wipe off (dev builds)
profiles/msm8974-kern-7.3.config
                                full 7.3 .config snapshot
profiles/msm8974-kern-6.16.config
                                full 6.16 .config snapshot (wipe-enabled)
apply-defconfig.py              the profile applier (below)
```

There is no config/ directory anymore: the baseline defconfig is the
tree's own `arch/arm/configs/lineageos_hammerhead_defconfig` (the
builder's default preference), and every kern-nexus delta over it
lives in `hammerhead-keep.list`.  Deltas vs the tree defconfig:

| symbol | here | tree |
|---|---|---|
| `CONFIG_RT_GROUP_SCHED` | `y` | not set |
| `CONFIG_HIGHPTE` | not set | `y` |
| `CONFIG_GPIO_QPNP_PIN_DEBUG` | `y` | not set |
| `CONFIG_ANDROID_LOW_MEMORY_KILLER_STUB` | `n` | `y` |
| `CONFIG_PM_SYNC_BEFORE_SUSPEND` | `y` | not set |

The old defconfig copy also carried `CONFIG_ANDROID_LOW_MEMORY_KILLER`
and `..._AUTODETECT_OOM_ADJ_VALUES=y`; neither symbol exists in this
tree's Kconfig (only the STUB does), so `oldconfig` always dropped
them.  Only the effective `STUB=n` delta is carried over.

## Profiles: strip list vs keep lists

Two mechanisms, applied in this order by the builder:

1. **Strip profile** (`hammerhead.list`, passed as `PROFILE`): every
   symbol listed is forced OFF (`# CONFIG_X is not set`). Afterwards
   the builder *verifies* none of them came back through Kconfig
   `select` chains — that verification is the air-gap gate.
2. **Keep lists** (`KEEPLISTS`, space-separated files): applied after
   stripping as `--enable`/`--disable`. Syntax: `CONFIG_X=y` or a bare
   `CONFIG_X` forces on, `CONFIG_X=n` forces off. A symbol that is both
   stripped and force-enabled is a hard error, by design.

Shipped builds use `hammerhead-keep.list` (+ `hammerhead-dev-nowipe.list`
for `--no-wipe`).  Bare builds use a generated copy of the keep-list
with the `CONFIG_DEVTMPFS=n` line flipped to `=y` (the tracked file
stays `=n` for shipped kernels, where TWRP's ueventd provides `/dev`;
bare PID 1 mounts devtmpfs itself — see `docs/kernel.md`).

### apply-defconfig.py

The profile applier the builder drives. Standalone usage:

```sh
python3 apply-defconfig.py <config> <profile> \
    [--keep-list FILE ...] [--enable SYM ...] [--disable SYM ...] \
    [--allow SYM ...] [-i] [--check] [--kernel-root DIR]
```

Without `-i` it prints the resolved config to stdout. `-i` writes in
place; `--check` (with `-i`) verifies no stripped symbol leaked back
through a `select`. The builder always runs it as
`apply-defconfig.py $OUT/.config $PROFILE <--keep-list args from
KEEPLISTS> -i --check --kernel-root <tree>` (keep-list parsing itself
lives in the applier, not in builder shell). It stays a separate tool
(it is this component's profile engine — profiles in, resolved
`.config` out); the builder is its only caller.

## Build options that matter

* `CONFIG_KERNEL_GZIP=y` — gzip kernel (the hammerhead bootloader
  cannot take XZ); `CONFIG_RD_GZIP=y`;
* `CONFIG_MEMORY_WIPE=y` + `CONFIG_MEMORY_WIPE_ON_POWEROFF=y`
  (release default; dev builds turn both off via the nowipe keep-list);
* `CONFIG_NFC_BCM2079X=y`;
* `CONFIG_DEVTMPFS=n` (shipped; bare override above);
* output is `zImage-dtb`, not `zImage`.

See [../../docs/kernel.md](../../docs/kernel.md) for the wipe design
and its limits.

## Former patches/ (removed 2026-12-07)

This directory used to hold the squashed bootstrap patch
(`kern-nexus-kernel.patch`, lineage-23.2 → airgap-cam-wipe) and a
standalone CPP timeout guard patch. Both were dropped: the
`airgap-cam-wipe` branch in the shared `../linux` tree already
contains everything (the guard landed in the camera commit). If a
bootstrap patch is ever needed again, regenerate it with:

```sh
git -C ../linux diff --binary origin/lineage-23.2..airgap-cam-wipe > /tmp/kern-nexus-kernel.patch
```
