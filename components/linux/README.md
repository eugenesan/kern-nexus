# components/linux/

Kernel build assets for the `linux/` submodule: the hammerhead 3.4 CAF
tree on branch `airgap-cam-wipe` (five topic commits on
`origin/lineage-23.2` at `59eb6b5`: camera, airgap wipe, usb, board,
config).  The submodule branch is canonical — there is no patch series
to maintain (see "Former patches/" below).  The single entry point is
`scripts/build-kernel.sh` (preamble: tree check, wipe selection; then
the air-gap builder body: toolchain detection, defconfig+profile
application, compile).  Shipped kernels build into
`$KERN_NEXUS_BUILD/ko` (dev shipped kernels into `ko-dev`, bare kernels
into `ko-bare`) via `KERNEL_OUT`
from `scripts/build-image-bare.sh`.  If `linux/` is missing the script
stops with the `git submodule update --init linux` hint.

## Mainline kernel profile

For the mainline bare dev/release images (`scripts/build-image-bare.sh
--dev|--release --kernel mainline`) the kernel source is the external
mainline tree
(default `../android-nexus/linux-7.3`, branch `hammerhead/7.3`; if that
worktree is absent it falls back to `../android-nexus/linux`, branch
`hammerhead/6.16`; override `KERNEL_MAINLINE_TREE`).
`scripts/build-kernel-mainline.sh` builds it with the full config
snapshot `profiles/hammerhead-mainline.config` (currently the Linux
7.3 config; source of truth, refresh via
`scripts/build-kernel-mainline.sh save-config`) and writes
`zImage+DTB = zImage-dtb`.  The profile includes the early-boot RAM wipe
(`QCOM_RAM_WIPE`, `QCOM_RAM_WIPE_ON_POWEROFF`, `SYSCON_REBOOT_MODE`) so
both mainline variants carry the wipe; release strips the shell in the
ramdisk instead.  The 6.16 snapshot is kept at
`profiles/hammerhead-mainline-6.16.config`; to rebuild 6.16 use it with
`KERNEL_MAINLINE_TREE=../android-nexus/linux
KERNEL_MAINLINE_CONFIG=components/linux/profiles/hammerhead-mainline-6.16.config`.
The 3.4 defconfig/profile mechanism below is unchanged.

## Layout

```
profiles/hammerhead.list        strip profile (force-OFF list, below)
profiles/hammerhead-keep.list   shipped keep-list (force on/off)
profiles/hammerhead-dev-nowipe.list
                                force the power-off wipe off (dev builds)
profiles/hammerhead-mainline.config
                                full mainline .config snapshot (7.3)
profiles/hammerhead-mainline-6.16.config
                                archived 6.16 mainline .config snapshot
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
standalone CPP timeout guard patch. Both were dropped: the submodule
branch already contains everything (the guard landed in the camera
commit), and fresh clones get the tree via the submodule. If a
bootstrap patch is ever needed again, regenerate it with:

```sh
git -C linux diff --binary origin/lineage-23.2..airgap-cam-wipe > /tmp/kern-nexus-kernel.patch
```
