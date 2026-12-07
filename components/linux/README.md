# components/linux/

Kernel build assets for the `linux/` submodule: the hammerhead 3.4 CAF
tree on branch `airgap-cam-wipe` (five topic commits on
`origin/lineage-23.2` at `59eb6b5`: camera, airgap wipe, usb, board,
config).  The submodule branch is canonical — there is no separate
patch series to maintain.  The single entry point is
`scripts/build-kernel.sh` (preamble: tree check, defconfig install,
wipe selection; then the air-gap builder body: toolchain detection,
defconfig+profile application, compile).  It builds into
`$KERN_NEXUS_BUILD/ko` (shipped) or `ko-bare` (bare, via `KERNEL_OUT`
from `scripts/build-image-bare.sh`).  If `linux/` is missing the
script stops with the `git submodule update --init linux` hint.

## Layout

```
config/lineageos_hammerhead_defconfig
    The effective defconfig. The builder copies it into the tree as
    kern_nexus_hammerhead_defconfig for the build and removes it
    afterwards (trap), so the submodule stays clean. It is NOT a plain
    copy of the tree's defconfig — kern-nexus tweaks relative to
    linux/arch/arm/configs/lineageos_hammerhead_defconfig:

      symbol                              here        tree
      CONFIG_RT_GROUP_SCHED               y           not set
      CONFIG_HIGHPTE                      not set     y
      CONFIG_PM_SYNC_BEFORE_SUSPEND       (absent)    not set
      CONFIG_GPIO_QPNP_PIN_DEBUG          y           not set
      CONFIG_ANDROID_LOW_MEMORY_KILLER    y (+AUTODETECT_OOM_ADJ_VALUES=y)
                                          STUB=y

profiles/
    hammerhead.list           the strip profile (see below)
    hammerhead-keep.list      force-on/off keep-list (shipped)
    hammerhead-camera.list    force-on camera/CPP/ISP options (shipped)
    hammerhead-dev-nowipe.list  force the power-off wipe off (dev builds)
    hammerhead-exp-bare.list  force CONFIG_DEVTMPFS=y (bare builds only)

apply-defconfig.py            the profile applier (below)
```

### Profiles: strip list vs keep lists

Two different mechanisms, applied in this order by the builder:

1. **Strip profile** (`PROFILE`, default `hammerhead.list`): every
   symbol listed is forced OFF (`# CONFIG_X is not set`). After
   stripping, the builder verifies none of them came back through
   Kconfig `select` chains — that verification is the air-gap gate.
2. **Keep lists** (`KEEPLISTS`, space-separated files): applied after
   stripping as `--enable`/`--disable`. Syntax: `CONFIG_X=y` or a bare
   `CONFIG_X` forces on, `CONFIG_X=n` forces off. A symbol that is both
   stripped and force-enabled is a hard error.

Shipped builds use keep+camera (+dev-nowipe for `--no-wipe`). Bare
builds add `hammerhead-exp-bare.list` via a *filtered copy* of the
keep-list (DEVTMPFS line removed) generated in the build dir — the
tracked profiles always keep `CONFIG_DEVTMPFS=n` for shipped kernels
(TWRP's ueventd creates `/dev` there; bare PID1 mounts devtmpfs
itself). See `docs/kernel.md`.

### apply-defconfig.py

Driven by `scripts/build-kernel.sh`; standalone usage:

```sh
python3 apply-defconfig.py <config> <profile> \
    [--enable SYM ...] [--disable SYM ...] [--allow SYM ...] \
    [-i] [--check] [--kernel-root DIR]
```

Without `-i` it prints the resolved config to stdout. `-i` writes in
place; `--check` then verifies no stripped symbol was re-enabled
through a `select` (the builder always passes `-i --check
--kernel-root <tree>`). It lives here rather than in `scripts/`
because it is part of the kernel component's machinery (profiles in,
resolved .config out); the builder is its only caller.

## Build options that matter

* `CONFIG_KERNEL_GZIP=y` — gzip kernel (the hammerhead bootloader
  cannot take XZ); `CONFIG_RD_GZIP=y`;
* `CONFIG_MEMORY_WIPE=y` + `CONFIG_MEMORY_WIPE_ON_POWEROFF=y`
  (release default; dev builds turn both off — see the keep-list note
  above);
* `CONFIG_NFC_BCM2079X=y`;
* `CONFIG_DEVTMPFS=n` (shipped; bare override above);
* output is `zImage-dtb`, not `zImage`.

See [../../docs/kernel.md](../../docs/kernel.md) for the wipe design
and its limits.

## Former patches/ (removed 2026-12-07)

`patches/` used to hold the squashed bootstrap patch
(`kern-nexus-kernel.patch`, lineage-23.2 → airgap-cam-wipe) and a
standalone CPP timeout guard patch. Both were dropped: the submodule
branch already contains everything (the guard landed in the camera
commit), and fresh clones get the tree via the submodule. If a
bootstrap patch is ever needed again, regenerate it with:

```sh
git -C linux diff --binary origin/lineage-23.2..airgap-cam-wipe > /tmp/kern-nexus-kernel.patch
```
