<#
.SYNOPSIS
    Launches the patched VODKA runner tuned for a 4 GB VRAM laptop GPU
    (e.g. RTX 3050 4 GB + i5-11400H + 16 GB DDR4) at 1920x1080 DLSS Performance.
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$GameExe,
    [string]$VodkaExe = "$PSScriptRoot\..\build\vodka\target\release\vodka.exe",
    [int]$CardBudgetMB = 3600,
    [int]$StreamBudgetMB = 1024,
    [switch]$DisableHardwareRT
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $VodkaExe)) {
    throw "VODKA executable not found at: $VodkaExe"
}
if (-not (Test-Path $GameExe)) {
    throw "Game executable not found at: $GameExe"
}

$VodkaDir = Split-Path (Resolve-Path $VodkaExe).Path -Parent

# --- 4 GB VRAM runner profile (keeps 1920x1080 output!) ---
$env:LARP_4GB_MODE = "1"
$env:LARP_TEX_BLOCK_MB = "16"           # Halve D3D12MA per-pool slack (8/16/4/8/16 MiB)
$env:LARP_KEPT_MIPS_MB = "0"            # Do not hold dead unreferenced mip chains in VRAM
$env:LARP_IDLE_INDIRECT_CAP_MB = "8"    # Halve idle indirect argument buffer cache
$env:LARP_CARD_HEAP_MB = "32"           # Smallest card buffer heap supported
$env:LARP_GEOMETRY_CHUNK_MB = "1"       # Smaller streamed geometry chunks to limit fragmentation
$env:LARP_RT_POSITIONS_MB = "256"       # Shrink sparse RT position pool cap from 512 -> 256 MiB
$env:LARP_COPY_ADMIT_RESERVE_MB = "2800"# Keep optional shadow copies mostly in system RAM
$env:LARP_DRIVER_CACHE_TRIM = "pressure"# Aggressively trim NVIDIA DXCache working set on 16 GB RAM
$env:LARP_ARENA_KEEP = "128"            # Keep pager warm RAM pool lean on 16 GB DDR4
$env:LARP_ALIAS_SHARE = "1"             # Ensure alias pool sharing stays enabled

# Optional: uncomment or pass -DisableHardwareRT to test DXR BVH overhead separately
if ($DisableHardwareRT) {
    $env:LARP_RT = "off"
    Write-Host "Hardware RT disabled (LARP_RT=off) for A/B VRAM comparison."
}

# --- Display & upscaler (1080p DLSS Performance) ---
$env:LARP_RESOLUTION = "1920x1080"
if (Test-Path "$VodkaDir\dlss") {
    $env:LARP_DLSS_PATH = "$VodkaDir\dlss"
}
if (Test-Path "$VodkaDir\streamline") {
    $env:LARP_STREAMLINE_DIR = "$VodkaDir\streamline"
}
if (Test-Path "$VodkaDir\fsr") {
    $env:LARP_FSR_PATH = "$VodkaDir\fsr"
}

Write-Host "Launching VODKA (4 GB profile) at 1920x1080, card budget ${CardBudgetMB} MiB, stream budget ${StreamBudgetMB} MiB..."
& $VodkaExe run $GameExe `
    --execute `
    --console series-s `
    --card-budget $CardBudgetMB `
    --stream-budget $StreamBudgetMB
