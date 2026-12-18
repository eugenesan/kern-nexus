# components/linux/

Kernel build assets for the shared `../linux` tree (`KERNEL_TREE`; there
is no in-tree `linux/` submodule).  Three hammerhead kernels live there;
select with `--kernel 3.4|6.16|7.3` (or branch name; default 7.3).

| kernel | branch | builder |
|---|---|---|
| 7.3 | `qcom-msm8974-7.3.y-wipe` | `scripts/build-kernel-modern.sh` |
| 6.16 | `qcom-msm8974-6.16.y-wipe` | `scripts/build-kernel-modern.sh` |
| 3.4 | `airgap-cam-wipe` | `scripts/build-kernel.sh` |

`scripts/kernel-common.sh` validates that the shared tree is on the
selected branch tip with no tracked modifications.

## Config files

`configs/` holds one minimal kernel config per build variant, produced
with `make savedefconfig` (the single diff from Kconfig defaults to the
desired config):

| file | use |
|---|---|
| `configs/7.3.config` | 7.3 bare dev + release |
| `configs/6.16.config` | 6.16 bare dev + release |
| `configs/3.4.config` | 3.4 bare release (power-off wipe, QSEECOM stripped) |
| `configs/3.4-dev.config` | 3.4 bare dev (no wipe, QSEECOM retained) |
| `configs/3.4-recovery-dev.config` | deprecated TWRP recovery dev image |

Builders copy the selected file to `$OUT/.config` and run `olddefconfig`
before building.  There is no profile/strip/keep-list layer and no
post-config check: review the config files directly, and refresh one
with `build-kernel-modern.sh save-config` (or `make savedefconfig`).

## Configuration guideline

The signer kernel is an air-gapped Bitcoin device.  Keep each config
aligned with these rules:

- **No wireless or cellular stack except NFC transport.**  No WLAN /
  cfg80211 / mac80211, no Bluetooth, no USB networking/tethering or
  bridge/netfilter/tunnel stacks, no QRTR/Q6V5/MSS/PIL modem drivers,
  no network filesystems (NFS/CIFS), no radio tuners/DVB modules.
  Keep `CONFIG_NFC_BCM2079X=y` (framed `/dev/bcm2079x` transport only;
  the generic `CONFIG_NFC` core stays off).
- **No loadable modules.**  `CONFIG_MODULES` must stay off; everything
  needed is built in, so no module can be loaded from storage to read
  memory around the wipe.  No KernelSU, no kexec.
- **Boot and image constraints.**  `CONFIG_KERNEL_GZIP=y` and
  `CONFIG_RD_GZIP=y` (the hammerhead bootloader cannot take XZ),
  `CONFIG_KEXEC` off.  Bare images require `CONFIG_DEVTMPFS=y`.
- **Required hardware.**  Camera (CAMSS + IMX179 + DW9714 + AT24),
  BCM2079x NFC, USB configfs ACM gadget, display/touch/PMIC as needed
  by the port.
- **Memory wipe hardening.**  7.3/6.16 enable `INIT_ON_FREE_DEFAULT_ON`
  and `INIT_ON_ALLOC_DEFAULT_ON` plus `QCOM_RAM_WIPE`,
  `QCOM_RAM_WIPE_ON_POWEROFF` and `SYSCON_REBOOT_MODE`; 3.4 release keeps
  `MEMORY_WIPE` + `MEMORY_WIPE_ON_POWEROFF` (dev configs omit the wipe).
- **Bare release keeps `/data` and debugfs minimal.**  Release does not
  mount debugfs and ships no shell; keep release kernels free of module
  loading and unnecessary attack surface.  `CONFIG_DEVMEM` is currently
  on for bench/dev (`devmem` marker handling); review before release
  hardening decisions.

Rationale and memory-wipe design (what is wiped, what is reserved and
why, `INIT_ON_FREE`/`waitpid`, early wipe placement): see
[../../docs/kernel.md](../../docs/kernel.md).

## Per-kernel quirks

- **3.4 (CAF):** legacy MSM camera (`MSMB_CAMERA`, CPP/ISP drivers,
  CPP firmware served from the ramdisk); bare images strip the LPASS and
  Venus PIL drivers and the release config also strips `QSEECOM` (dev
  retains it for TEE bench experiments); bare devtmpfs is enabled while
  the recovery-dev variant keeps it off for TWRP's ueventd.  Uses the
  kernel's `MEMORY_WIPE` marker/recovery mechanism.
- **6.16 (mainline):** CAMSS/V4L2 camera (IMX179, DW9714, AT24 EEPROM),
  BCM2079x transport, configfs ACM gadget, no CPP firmware; early-boot
  `QCOM_RAM_WIPE` with marker at `0x100f0000`; `INIT_ON_FREE` and
  `INIT_ON_ALLOC` enabled.
- **7.3 (mainline, default):** same driver/wipe model as 6.16 with its
  own tracked config; `savedefconfig` is generated from the 7.3 branch
  (no in-tree ARM msm8974 defconfig).
