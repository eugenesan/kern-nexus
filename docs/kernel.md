# Kernel, configuration and memory wipe

## 1. Kernel trees

`kern-nexus` builds three LG Nexus 5 (`hammerhead`) kernels from the
single shared `../linux` tree (`KERNEL_TREE`):

| kernel | branch | builder |
|---|---|---|
| **7.3** (default) | `qcom-msm8974-7.3.y-wipe` | `scripts/build-kernel-modern.sh` |
| 6.16 | `qcom-msm8974-6.16.y-wipe` | `scripts/build-kernel-modern.sh` |
| 3.4 | `airgap-cam-wipe` (on `origin/lineage-23.2`) | `scripts/build-kernel.sh` |

`scripts/kernel-common.sh` ensures the shared checkout is at the selected
branch tip with no tracked modifications.  There is no in-tree `linux/`
submodule.  The shared tree (`/home/user/Develop/src/linux`) is a single
git working tree used by both kern-nexus and krux-nexus.

### Sources

Current `../linux` remotes:

| remote | URL / role |
|---|---|
| `origin` | `git://git.kernel.org/pub/scm/linux/kernel/git/stable/linux-stable.git` — upstream stable base |
| `msm8974-mainline` | `https://github.com/msm8974-mainline/linux.git` — upstream MSM8974 mainline work (base for the 6.16/7.3 ports) |
| `eugenesan` | `git@github.com:eugenesan/linux-msm8974.git` — our 6.16/7.3 wipe branches (`qcom-msm8974-<ver>.y-wipe`) |
| `android-eugenesan` | `git@github.com:eugenesan/android_kernel_lge_hammerhead.git` — 3.4 `airgap-cam-wipe` branch |
| `android-acroreiser` | `git@github.com:acroreiser/android_kernel_lge_hammerhead.git` — 3.4 LineageOS base (`lineage-23.2`) |

Branch tips at the time of writing: 7.3 `qcom-msm8974-7.3.y-wipe`
(`050ac80d3436`, default checkout), 6.16 `qcom-msm8974-6.16.y-wipe`
(`929b0d9c3eec`), 3.4 `airgap-cam-wipe` (`39a848f5d8d2`).  Imported early
porting history (feasibility, progress logs, diagnostics patches) is
archived under `docs/archive/android-nexus/`; the live design summary is
this document plus `docs/design.md` §9–§10.

Each build variant has one minimal config file in
`components/linux/configs/`, generated with `make savedefconfig` (the
single diff from Kconfig defaults to the desired config):

| file | variant |
|---|---|
| `7.3.config` | 7.3 bare dev + release |
| `6.16.config` | 6.16 bare dev + release |
| `3.4.config` | 3.4 bare release (wipe, QSEECOM stripped) |
| `3.4-dev.config` | 3.4 bare dev (no wipe, QSEECOM retained) |
| `3.4-recovery-dev.config` | deprecated TWRP recovery dev image |

Builders copy the selected file to `$OUT/.config`, run `olddefconfig`
and build.  There is no profile/keep-list stripping and no config check
inside the build scripts; the config files themselves are the source of
truth.  The configuration guideline and per-kernel quirks are in
[`components/nexus5/README.md`](../components/nexus5/README.md).

## 2. 3.4 kernel configuration and wipe

`airgap-cam-wipe` is the hammerhead 3.4 CAF fork (five topic commits on
`origin/lineage-23.2`: camera/CPP, wipe, USB, board, config).  It builds
with `zImage-dtb` (plain `zImage` has no appended DTB and the bootloader
refuses it).

The 3.4 power-off wipe is kernel-only and RAM-only:

1. `sys_reboot(LINUX_REBOOT_CMD_POWER_OFF)` is intercepted
   (`kernel/sys.c`) unless this boot is already the wipe boot.
2. `kern_wipe_reboot()` writes the marker at `0x100F0000` and calls
   `kernel_restart("recovery")`.
3. `msm_restart_prepare("recovery")` writes IMEM `0x77665502`; the
   bootloader boots the recovery partition.
4. At `mem_init()` (`arch/arm/mm/init.c` → `wipe_main()`), the marker is
   valid → `WIPE_MODE_ALL`, `wipe_from_marker = 1`.
5. The engine zeros free lowmem pages and unreserved highmem pages,
   then flushes caches.
6. `kernel_init()` calls `wipe_poweroff()`; it clears the marker and
   zeroes the bootloader control block (first 2048 bytes of `misc`) so
   a stale `boot-recovery` BCB cannot re-enter recovery, prints
   `wipe: powering off` and powers off through the normal PMIC path
   (direct PS_HOLD write is only a fallback).
7. The marker is cleared only at that final power-off, so a crash
   during the boot re-wipes.

Userspace arms the marker via `/sys/kernel/wipe/arm` only when kern
actually starts (after the Vol+ gate in bare boots, or at kern start in
TWRP context); a gate timeout never arms.  Any reset after kern starts
that bypasses `POWER_OFF` (panic, watchdog, physical power button)
leaves the marker set and the next kern boot wipes at `mem_init()`.
Do not arm on every kernel boot: that caused spurious wipes after
gate-timeout and a wipe/reboot loop.

The wipe covers free pages only; reserved memory (framebuffer, ION /
camera carveouts) is not wiped by the kernel.  The BSP scrubs the
framebuffer separately (`bsp_display_scrub_buffers()` / `bare_fb_clear()`).
The 3.4 dev kernel variants omit `MEMORY_WIPE`/`MEMORY_WIPE_ON_POWEROFF`
so reboot-heavy test loops do not take the wipe power-off path.

## 3. 6.16 / 7.3 early-boot RAM wipe

The mainline kernels use `CONFIG_QCOM_RAM_WIPE` from
`arch/arm/mach-qcom/wipe.c`.  `qcom_wipe_on_poweroff()` writes the same
kind of marker at `0x100F0000` (reserved in the hammerhead DTS) and
requests a warm restart into recovery.  On the next boot,
`qcom_wipe_early()` sees the marker (or a `wipe=` early parameter) and
zeros all free memblock ranges plus every CMA area before userspace
exists; `kernel_init()` then powers off from `qcom_wipe_poweroff()`
before init runs.

### Where the early wipe runs

On both 6.16 and 7.3 the call is in `init/main.c::start_kernel()`
immediately before `setup_log_buf(0)`, after `setup_arch()`,
`mm_core_init_early()` (on 7.3), `setup_per_cpu_areas()` and
`print_unknown_bootoptions()`.  The old call inside
`mm_core_init()` (just before `memblock_free_all()`) was removed.

Why not earlier, right after `setup_arch()`?

- On 7.3 ARM32 with `FLATMEM` + `HIGHMEM`, `mem_map` and the struct
  pages are not allocated/initialized until `mm_core_init_early()`
  (`free_area_init()` / `memmap_init()`).  `qcom_wipe_early()` uses
  `pfn_to_page()`, `clear_highpage()` and `kmap_local_page()`, so it
  would crash or corrupt memory before that.
- `setup_per_cpu_areas()` and `print_unknown_bootoptions()` make
  temporary `memblock_alloc()` allocations and then free them
  (`memblock_free()`) back into free ranges.  A wipe before those frees
  would leave those dirty pages unwiped when `memblock_free_all()`
  later hands them to the buddy allocator.
- 6.16 builds `sparse`/`free_area`/`mem_map` inside
  `setup_arch()`→`paging_init()`, so the 7.3 mem_map blocker does not
  apply there; it still has the temporary memblock frees above.

`pr_crit`/`pr_info` work before `setup_log_buf()` via the static early
printk ring; `setup_log_buf()` later copies early records into the
dynamic ring.  `wipe=` is parsed by `parse_early_param()` inside
`setup_arch()`.  CMA areas are registered by `dma_contiguous_reserve()`
/ DT reserved-memory scanning during `setup_arch()`; `cma_for_each_area()`
does not need the activation bitmap.  Moving the call earlier than the
site above would require re-auditing those dependencies and any new
`memblock_free()` between the call and `memblock_free_all()`.

### Early assembly wipe?

There is a CPU-and-memory-only stage in `arch/arm/boot/compressed/` and
`arch/arm/kernel/head.S` (MMU/caches off, no allocator).  A raw assembly
wipe there is not practical: the memory map is not parsed yet, no-map
carveouts (TZ, modem, ADSP, WCNSS, Venus, SMEM, RFSA, RMTFS) and the
running kernel/DTB/initrd/early page tables/stack/persistent marker must
be preserved at hardcoded addresses, handles highmem/physical addressing,
and uncached writes of ~2 GiB would be very slow.  The early C call in
`start_kernel()` is the safer earliest point.

### Memory layout and reserved accounting (`wipe=info`)

`memblock_phys_mem_size()` reports 2048 MB and `memblock_reserved_size()`
reports ~300 MB at the wipe point.  That 300 MB accounts for:

| item | MiB | note |
|---|---:|---|
| default CMA area | **256** | `CONFIG_DMA_CMA=y`, `CONFIG_CMA_SIZE_MBYTES=256`; reserved by `dma_contiguous_reserve()` |
| FLATMEM `mem_map` | **18** | 2 GiB / 4 KiB = 524,288 pages × 36 bytes (`sizeof(struct page)`); allocated in `mm_core_init_early()` before the wipe |
| kernel image | **~22–23** | `_text`/`_stext`..`_end` reserved in `arm_memblock_init()` |
| boot ramdisk/initrd | **~3.8** | boot image ramdisk (4,009,195 bytes) |
| DT/page tables/metadata | **<1** | FDT, unflattened DT, early page tables, cmdline |

The ~256 MiB CMA pool is the dominant item and is explicitly wiped via
`cma_for_each_area()`.  Separately, the DTS `no-map` carveouts total
127 MiB (`mpss` 81, `adsp` 25, `wcnss` 10, `venus` 5, `smem` 2,
`rmtfs` 1.5, `tz` 1.375, `mba` 1, `rfsa` 0.125) and are marked
`MEMBLOCK_NOMAP`: they are not in the free ranges and not in the 300 MB
reserved figure.  They are hardware/firmware-protected regions that
kern never uses or writes; the wipe must not touch them.  The
persistent marker page is one reserved page.

What is cleared elsewhere:

- framebuffer/display memory: scrubbed by the BSP before power-off/reboot
  (`bsp_display_scrub_buffers()`, `bare_fb_clear()`);
- CMA: wiped via `cma_for_each_area()`;
- free RAM (including all pages owned by the previous kernel/userspace
  after warm reset): wiped by `qcom_wipe_early()`;
- the old kernel's own image/DTB/page tables are overwritten or
  reinitialized by the new kernel; the new kernel text/data is loaded
  fresh from the recovery partition.

## 4. Userspace allocations, `INIT_ON_FREE` and the PID 1 supervisor

Kern's own live allocations are not freed by the current direct
`reboot(POWER_OFF)` path, so `CONFIG_INIT_ON_FREE_DEFAULT_ON` alone would
not zero them.  Bare 7.3/6.16 kernels therefore run kern as a child of a
minimal PID 1 supervisor (`components/nexus5/bare_init.c`):

- After `bare_init_setup()` (mounts, BCB, `/data`, gate) and before any
  PIN/wallet/secret is loaded, PID 1 forks kern.  The parent stays a
  tiny secret-free supervisor `waitpid()`ing the kern child; the child
  has its own address space (COW from the fork point) and runs the UI.
- On poweroff (`bsp_pmic_power_off()`), the child scrubs/quiesces the UI,
  framebuffer and camera, syncs and calls `_exit(0)`.  On crash it
  terminates the same way.  The supervisor kills/reaps remaining
  children (camd, dev shell, firmware servant), waits briefly, syncs
  and requests `reboot(POWER_OFF)` → marker/recovery wipe.

### `waitpid()` and `INIT_ON_FREE`

- `INIT_ON_FREE` zeroing is synchronous when pages are freed:
  `free_pages_prepare()` clears pages when `want_init_on_free()` is set,
  and SLUB zeros freed objects in `slab_free_hook()`.
- In `do_exit()`, `exit_mm()` (which calls `mmput()`→`__mmput()`→
  `exit_mmap()` and frees kern's user pages) runs **before**
  `exit_notify()` wakes the parent.  Therefore, by the time the
  supervisor's `waitpid()` returns, kern's user heap/data/stack pages
  are already freed and zeroed, regardless of the 500 ms sleep.  A busy
  camd can slow exit scheduling but `waitpid()` waits for completion.
- What is deferred is not the zeroing but the *freeing* of some kernel
  objects: `task_struct` via `call_rcu()` (`put_task_struct_rcu_user`),
  VMAP kernel stacks via `thread_stack_delayed_free()`→`call_rcu()`→
  `vfree()` (which may schedule `system_wq` work), and some file/table
  frees.  `INIT_ON_FREE` also skips caches marked `SLAB_TYPESAFE_BY_RCU`
  or with constructors (e.g. `struct file`), and cached VMAP stacks are
  cleared on reuse rather than on free.
- The supervisor's 500 ms grace window is a heuristic after all
  children are killed/reaped (so camd is not running during it).  It is
  usually enough on an idle 4-core PREEMPT_RCU system, but it is not a
  hard guarantee under load.

Planned deterministic improvement (`/sys/kernel/wipe/drain`): a write-only
attribute under the existing `/sys/kernel/wipe` sysfs group that calls
`rcu_barrier()`, flushes the deferred-free workqueue(s) (`system_wq`),
then `rcu_barrier()` again; the supervisor writes it after reaping and
falls back to the 500 ms sleep only if the attribute is absent
(3.4/older kernels).  This makes the wait deterministic instead of
time-based.

## 5. Build commands and verification

```sh
bash scripts/build-kernel-modern.sh --kernel 7.3
bash scripts/build-kernel-modern.sh --kernel 6.16
bash scripts/build-kernel.sh                  # 3.4 wipe/release config
bash scripts/build-kernel.sh --no-wipe        # 3.4 dev config
```

Outputs: `$KERN_NEXUS_BUILD/ko-7.3/`, `ko-6.16/`, `ko/` with
`arch/arm/boot/zImage-dtb` and `.config`; logs `*.config.log`/`*.build.log`.

Verification on device:

- boot a dev image and check `/proc/1` is the supervisor (1 thread,
  waiting in `do_wait`) and `/proc/<n>` is the kern child on the UI
  poll loop with its own maps; check `dmesg` for
  `mem auto-init: heap alloc:on, heap free:on` and
  `supervisor: kern forked`;
- `wipe=info` boot reports `memory 2048 MB, reserved 300 MB` and the
  early-wipe messages appear before `entering mm_core_init`;
- real wipe verification: poweroff from a wipe kernel should produce the
  recovery reboot, `wipe: ... MB wiped`, marker/BCB clear, and power-off;
  next power-on should not re-wipe.
