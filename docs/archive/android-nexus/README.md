# android-nexus — Nexus 5 (hammerhead) on mainline Linux + latest Android

Assessment project: can the LG Nexus 5 be moved from its frozen
Linux 3.4 vendor kernel to a current mainline kernel, following the
pattern proven by the Galaxy Tab A 10.1 Wi-Fi (SM-T580, `gtaxlwifi`)
LineageOS 24.0 port?

**Verdict (2026-12): feasible.** A Wi-Fi-first Android (Go) build —
display, touch, GPU, Wi-Fi, Bluetooth, sensors, charging — on
mainline Linux 7.3.y is a realistic target with high confidence.

Recorded scope (2026-12-14): target LineageOS 24 / Android 17;
wanted hardware also includes Camera/NFC/GPS (NFC ports from the
`kern-nexus` precedent; camera needs a CAMSS port — kern's camd is
bound to the 3.4 VFE/CPP stack; GPS sits behind the MPSS modem,
the hardest item). **Current phase: kernel feasibility only** —
building Android itself is a later phase. **postmarketOS is an
acceptable vehicle before/instead of Android** for the kernel
work (maintained armv7 device package + lk2nd already exist;
see Phase 0 step 0 in the assessment). **Owner pivot
(2026-12-14): kern-first** — replace the kernel under
`kern-nexus` (bare variant) before attempting Android parity;
K1 (camera-less mainline kern) then K2 (camera) agreed.
Smallest surface, with camera (CAMSS) as the one hard blocker
shared by both paths. See Option G (§13.2), the K1 gap analysis
vs pmos 6.11.4 (§15), CLI/TWRP verdict (§16), and the
dual-kernel project structure that keeps the 3.4 build intact
(§17) in the assessment.

Architecture note: the SM-T580 in `../gtaxlwifi` is **64-bit**
(`TARGET_ARCH=arm64`, Exynos 7870); the SM-T560 precedent is a
different, **32-bit-only** device (SC7730SE Cortex-A7,
`TARGET_ARCH=arm`) — not in `../gtaxlwifi`. Details in §3 of the
assessment.

Start with [docs/feasibility.md](docs/feasibility.md). It covers:

- what the current Android 16 / Linux 3.4 build actually is
  (including whether the vendor blobs are used — they are);
- the two reference ports and what transfers to hammerhead
  (`gtaxlwifi`: arm64 Exynos + mainline 7.3; `gtelwifi` SM-T560:
  armv7 + mainline 7.3 + LineageOS 24 — the closest precedent);
- a per-subsystem table: working in the 3.4 build vs. mainline today;
- boot chain and partition consequences (stock LG aboot / lk2nd,
  22 MiB boot partition, `super` on the existing SYSTEM partition);
- kernel strategy (upstream 7.3.y stable + a small patch series,
  cherry-picking `msm8974-mainline/linux`);
- a phased plan with effort estimates, starting with a kernel-only
  spike that needs no partition writes;
- the immediate blocker that is not technical: this build host
  (15 GiB RAM, 43 GiB free) cannot do a full LineageOS build —
  that needs roughly 32 GiB RAM and 300 GiB disk.

## Kernel tree (K1)

The mainline kernel tree lives **here** (`linux/`), not in
`kern-nexus/linux/` (that submodule stays pinned to 3.4
`airgap-cam-wipe`):

| Item | Value |
|---|---|
| Local clone | `/home/user/Develop/src/android-nexus/linux/` |
| Your fork (remote `eugenesan`) | https://github.com/eugenesan/linux-msm8974 |
| Upstream (remote `msm8974-mainline`) | https://github.com/msm8974-mainline/linux |
| kernel.org stable (remote `origin`) | `git://git.kernel.org/pub/scm/linux/kernel/git/stable/linux-stable.git` |
| Checked out | branch `hammerhead/6.16` @ `888dd1973524` (6.16.12-msm8974), from `qcom-msm8974-6.16.y` — upstream's default branch (supersedes the earlier 6.11.4 idea: maintained branch, closer to 7.3) |
| Later parity branch | `hammerhead/7.3` from stable `v7.3.<y>` |
| Reference config | postmarketOS 6.11 config (symbol reference) + in-tree `arch/arm/configs/msm8974_defconfig` |

First push of the work branch to your fork:

```sh
git -C linux push -u eugenesan hammerhead/6.16
```

**K1 status:** mainline 6.16 boots hammerhead to a rescue shell
over UART (display/fb0, touch controller, keys, battery/charger,
backlight, eMMC all live); see [docs/k1-progress.md](docs/k1-progress.md)
for boot-by-boot results, the console-race root cause, verified
subsystems, and pending physical-presence tests (touch/visual).

Build it through kern-nexus (which keeps its own 3.4 default):

```sh
KERNEL_TREE=$PWD/linux bash ../kern-nexus/scripts/build-kernel.sh --no-wipe
```

Adjacent local projects are unaffected: `krux-nexus` and
`kern-nexus` keep the phone's recovery partition on their 3.4
kernel. This project would use the (currently untouched) `boot`
partition. See "Coordination rules" in the assessment before
flashing anything.
