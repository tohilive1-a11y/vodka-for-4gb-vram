# vodka-for-4gb-vram

Runner-level VRAM optimizations for [`skuza-oss/vodka`](https://github.com/skuza-oss/vodka) (pinned at `v0.8.1`, commit `da4549a766325faecbd58d7c0b830b1614d2b44b`) targeting **4 GB VRAM laptops** (specifically **i5-11400H / 16 GB DDR4 / RTX 3050 4 GB**) at **1920x1080 DLSS Performance** — without lowering output resolution to 720p.

> **No game files, assets, decrypted executables, caches, or proprietary SDK binaries are included in this repository.** Supply your own copy of the Xbox Series title and upstream runtime DLLs (Agility SDK, DLSS, Streamline, FSR). Derivative work under upstream **GPL-3.0**.

---

## How Unofficial GTA 6 PC Ports Actually Work

Despite being widely called "recompilations," both **LarpCity (`larp`)** and **VODKA** are **dynamic Xbox Series compatibility & translation layers**, not static ahead-of-time (AOT) recompilations:

1. **Direct x86-64 Execution:** The console binary (`game_scarlett_master.exe`) runs directly on the PC CPU — no CPU instruction emulation is needed because Xbox Series X|S uses AMD Zen 2 x86-64.
2. **HLE System & Memory Translation (`larp-hle`, `larp-loader`, `pager.rs`):** Xbox system calls, virtual/physical streaming windows, and `XMem` / `DirectStorage` calls are replaced with Windows hooks and an in-process buddy/warm-page allocator.
3. **On-the-Fly D3D12.X → PC D3D12 & Shader Translation (`larp-gpu`, `larp-shader`):** Console GPU command lists, tiled textures, alias pools, enhanced barriers, and Xbox BVH builder calls (`XboxBvhBuilder.dll`) are translated live onto PC Direct3D 12 + DXR 1.1, with HLSL replacements/translations cached on disk.
4. **Why VRAM spills hurt so badly:** The console uses unified GDDR6 memory with fixed console-side streaming constants (3,977 MiB Series S / 6,236 MiB Series X). On a PC GPU with 4 GB dedicated VRAM, Windows WDDM **does not fail allocations over budget** — it silently migrates VRAM pages over PCIe into DDR4 system RAM. When random-access textures, render targets, or BVHs sit in shared DDR4 (~25–40 GB/s over PCIe Gen3/4 laptop links vs. 192 GB/s GDDR6), frame times collapse into the **15–16 FPS** range (or seconds per frame).

---

## Root Causes Found in `skuza-oss/vodka` v0.8.1

An audit of `crates/larp-gpu/src/` found **zero 4 GB tier anywhere in the runner**: every tight-VRAM check used `< 10 GiB`, treating a 4 GB RTX 3050 laptop the same as an 8 GB RTX 3070:

| Component | Upstream `v0.8.1` (`< 10 GiB`) | Problem on 4 GB (~3.4–3.7 GiB DXGI budget) |
| :--- | :--- | :--- |
| `cardmem.rs` `copy_placement_cap` | `(budget * 0.8 - 512 MiB).max(budget / 2)` | Admits **~1.95–2.21 GiB** of optional shadow copies/mapped windows into VRAM; explicit reserve hard-floored at 50% |
| `cardmem.rs` `demote_due()` / `note_demotion()` | `#[allow(dead_code)]` (never called!) | Once a shadow buffer or window lands in VRAM during loading, it is **never evicted** back to RAM under pressure |
| `shadow.rs` `CARD_MOST` / `WINDOW_MAPPED_MOST` | `1,024 MiB` (+ `"before"` twins = up to 2 GiB) / `4,096 MiB` | Bigger than the entire GPU's VRAM |
| `mips.rs` `kept_limit` | `.clamp(128 MiB, 512 MiB)` | Pins **at least 128 MiB** of dead, unreferenced mip chains even when overflowing VRAM |
| `texheap.rs` / `d3d12ma/shim.cpp` | `BLOCK_COMPACT = 32 MiB`, trigger at 3 blocks | 5 pools × 1 retained block = **~104 MiB slack**; compaction waits for 64–96 MiB of holes |
| `pager.rs` `auto_category_target` | `avail / 2` (~1.7–1.8 GiB) | Ignores that fixed non-streamed overhead (RTs, fed heap, BVH, DLSS, driver) does not scale down with VRAM |
| `rt.rs` `transient_limit` & `rt_pressure` | `16 MiB` × 3 kinds (`48 MiB`); compacts only past target | Hoards up to 48 MiB of idle RT temporaries; doesn't segregate/compact BLASes before spilling |
| `ownedslab.rs` `SLACK` & `Kind::capacity` | `64 MiB` slack, up to 8 slots | Excess unallocated slab padding |
| `host.rs` `SPARE_MOST_TIGHT` / `CARD_CONST_SPARE_MOST` | `32 MiB` + `32 MiB` (`64 MiB` idle `Pool::Bind`) | Idle scratch & constant buffers pinned in VRAM |
| `list.rs` `idle_indirect_cap` | `16 MiB` | Idle indirect argument buffers pinned in VRAM |

---

## What `patches/0001-4gb-vram-runner-profile.patch` Changes

All changes are gated behind `cardmem::four_gb_mode()` (auto-enabled when DXGI local budget `< 4,800 MiB`, leaving 6 GB and 8 GB+ GPUs unchanged; override anytime with `LARP_4GB_MODE=1` or `0`, registered as runtime-only in `pipeline/manifest.rs` so it does not invalidate your shader cache):

1. **`cardmem.rs`:** Adds `FOUR_GB_UNDER` (`4,800 MiB`), `four_gb_mode()`, lowers automatic `copy_placement_cap` to `min(budget / 5, 512 MiB)` (and lowers explicit reserve floor from 50% → 10%), and raises `pressure_floor` inside the target margin from 2 → 3 so far+near bands shed one mip *before* WDDM spills to DDR4.
2. **`shadow.rs`:** Caps `CARD_MOST` at `256 MiB` and `WINDOW_MAPPED_MOST` at `256 MiB` in 4 GB mode (excess buffers stay in pinned system RAM where they remain 100% correct, freeing VRAM for random-access textures, render targets, and BVHs).
3. **`mips.rs`:** Drops kept-mip cache ceiling from `128 MiB` floor to `32 MiB` when calm and `0 MiB` under pressure.
4. **`texheap.rs`:** Adds `BLOCK_ULTRA_COMPACT = 16 MiB` (halves D3D12MA per-pool block sizes to `8 / 16 / 4 / 8 / 16 MiB` across all 5 pools with zero C++ changes needed) and enables 2-block compaction whenever over target in 4 GB mode.
5. **`pager.rs`:** Scales `auto_category_target` on 4 GB cards to `30%` of available memory (floored at `768 MiB`) while leaving the native total pool intact so required map/phone loads never deadlock.
6. **`rt.rs`:** Cuts idle RT transient spares from `16 MiB` → `4 MiB` per kind (`12 MiB` max vs `48 MiB`) and triggers eager BLAS compaction & slab segregation `256 MiB` *before* hitting target.
7. **`ownedslab.rs`:** Drops slab `SLACK` from `64 MiB` → `16 MiB` and shrinks per-bin slot multipliers (`1 / 2 / 4`).
8. **`host.rs` & `list.rs`:** Cuts idle `Pool::Bind` scratch (`32 → 12 MiB`), `card_constants` (`32 → 8 MiB`), and idle indirect buffers (`16 → 8 MiB`).

---

## Honest Engineering Expectation (Why 3.8 GB at 1080p Is Brutal)

Per VODKA's own calibrated `launcher/src/vram-model.json`:
- Base Series S footprint (`< 10 GiB` tier, 1080p output, 720p internal): **5,650 MiB**
- DLSS Performance (960×540 internal vs. 720p): **~-105 MiB**
- **Upstream baseline before optimization:** **~5.5 GiB** (plus Windows DWM/driver ~0.4–0.6 GiB)

These runner-level cuts target **~1.5–1.9 GiB** of reducible runner overhead (shadow copies, mapped windows, dead mip cache, D3D12MA slack, idle RT/bind/indirect/slab pools, and streaming category oversubscription), pulling pressure dramatically closer to **~3.6–4.0 GiB** — however, **GPU memory usage inside dense Vice City scenes still depends on fixed engine render targets, hardware DXR BVHs, DLSS buffers, and driver allocations.** If `card memory summary` in `launcher.log` still reports `at_budget_samples > 0`, test `-DisableHardwareRT` (`LARP_RT=off`) in `scripts/launch-4gb-1080p.ps1` to isolate how much VRAM the DXR BVHs and positions pool consume.

---

## Build & Run

### Option A: GitHub Actions (No Local MSVC Required)
1. Push this repo (or merge the branch into `main`).
2. Go to **Actions → Build VODKA 4GB VRAM (Windows) → Run workflow**.
3. Download the `vodka-4gb-win64` artifact.

### Option B: Local Windows Build
Requires Rust `1.98.1` (`x86_64-pc-windows-msvc`), Visual Studio Build Tools, and Git:
```powershell
.\scripts\apply-and-build.ps1
```

### Launch at 1080p DLSS Performance
```powershell
.\scripts\launch-4gb-1080p.ps1 -GameExe "D:\Games\...\game_scarlett_master.exe"
```

---

## Verification & Untested Limits

- **Verified here:**
  - `git apply --check` confirms `patches/0001-4gb-vram-runner-profile.patch` applies cleanly to `skuza-oss/vodka` `da4549a766325faecbd58d7c0b830b1614d2b44b` (`v0.8.1`).
  - Line-by-line review of all modified functions, types, visibility, and unit tests in `cardmem.rs`, `host.rs`, `list.rs`, `mips.rs`, `ownedslab.rs`, `pager.rs`, `pipeline/manifest.rs`, `rt.rs`, `shadow.rs`, and `texheap.rs`.
- **Not tested here (requires Windows + RTX 3050 4 GB + game copy):**
  - Windows MSVC compilation (`x86_64-pc-windows-msvc`) — Linux devbox has no Windows SDK / DirectX headers.
  - Real-world FPS, 1% lows, VRAM residency, PCIe bandwidth contention from system-RAM shadow buffers, and visual frame comparisons on an RTX 3050 4 GB laptop.
  - Note: live shadow-copy demotion (`cardmem::demote_due`) was intentionally **not** wired in without GPU hardware testing due to lock-ordering and in-flight hazard risks.