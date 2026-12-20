<#
.SYNOPSIS
    Clones skuza-oss/vodka at pinned commit v0.8.1, applies the 4 GB VRAM runner
    patch, runs unit tests, and builds vodka.exe in release mode.
#>
param(
    [string]$VodkaDir = "$PSScriptRoot\..\build\vodka",
    [string]$UpstreamCommit = "da4549a766325faecbd58d7c0b830b1614d2b44b",
    [switch]$SkipTests
)

$ErrorActionPreference = "Stop"
$PatchFile = (Resolve-Path "$PSScriptRoot\..\patches\0001-4gb-vram-runner-profile.patch").Path

if (-not (Test-Path "$VodkaDir\.git")) {
    New-Item -ItemType Directory -Force -Path (Split-Path $VodkaDir -Parent) | Out-Null
    Write-Host "Cloning skuza-oss/vodka..."
    git clone --no-checkout https://github.com/skuza-oss/vodka.git $VodkaDir
}

Push-Location $VodkaDir
try {
    git fetch origin $UpstreamCommit --depth 1
    git checkout --force $UpstreamCommit
    git apply --check $PatchFile
    git apply $PatchFile
    Write-Host "Applied 4 GB VRAM runner patch cleanly."

    if (-not $SkipTests) {
        Write-Host "Running unit tests for modified memory/VRAM modules..."
        cargo test -p larp-gpu --lib -- cardmem::tests mips::kept_limit_tests texheap::tests pager::tests::auto_category_target rt::prebuilt_tests::only_over_target rt::prebuilt_tests::transient_spares
    }

    Write-Host "Building vodka.exe (release)..."
    cargo build --release -p larp
    $Exe = Join-Path $VodkaDir "target\release\vodka.exe"
    if (-not (Test-Path $Exe)) {
        $Exe = Join-Path $VodkaDir "target\release\larp.exe"
    }
    Write-Host "Build complete: $Exe"
}
finally {
    Pop-Location
}
