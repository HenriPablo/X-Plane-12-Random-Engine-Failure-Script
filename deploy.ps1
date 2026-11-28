Param(
    [string]$XPlanePath = "C:\X-Plane 12",
    [string]$ScriptName = "random_engine_out.lua",
    [switch]$Force,
    [switch]$DryRun,
    # Also install the logic self-test, which runs once at load and writes a
    # PASS/FAIL block to Log.txt. Off by default so it never runs during real
    # practice; delete Scripts\reo_selftest.lua to remove it.
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

function Write-Info($msg) { Write-Host "[deploy] $msg" -ForegroundColor Cyan }
function Write-Warn($msg) { Write-Host "[deploy] WARN: $msg" -ForegroundColor Yellow }
function Write-Err($msg)  { Write-Host "[deploy] ERROR: $msg" -ForegroundColor Red }

# Resolve paths
$projectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$srcPath = Join-Path $projectRoot 'src\main.lua'
$srcModulesDir = Join-Path $projectRoot 'src\modules'
$pluginsPath = Join-Path $XPlanePath 'Resources\plugins'
$fwlPath = Join-Path $pluginsPath 'FlyWithLua'
$targetDir = Join-Path $fwlPath 'Scripts'
$targetPath = Join-Path $targetDir $ScriptName
$modulesTargetDir = Join-Path $fwlPath 'Modules'

Write-Info "Project root: $projectRoot"
Write-Info "Source script: $srcPath"
Write-Info "X-Plane path: $XPlanePath"
Write-Info "Target dir: $targetDir"
Write-Info "Target file: $targetPath"

if (!(Test-Path $srcPath)) {
    Write-Err "Source script not found at $srcPath"
    exit 1
}

if (!(Test-Path $XPlanePath)) {
    Write-Err "X-Plane path not found: $XPlanePath"
    Write-Host "  Tip: Use -XPlanePath 'D:\Games\X-Plane 12' or your actual install path."
    exit 1
}

if (!(Test-Path $fwlPath)) {
    Write-Warn "FlyWithLua plugin folder not found at $fwlPath"
    Write-Warn "Will still create target Scripts folder so you can copy after installing FlyWithLua."
}

if ($DryRun) {
    Write-Info "Dry run enabled. No changes will be made."
}

# Ensure target directory exists
if (!(Test-Path $targetDir)) {
    Write-Info "Creating directory: $targetDir"
    if (-not $DryRun) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
}

# Backup existing target file
if (Test-Path $targetPath) {
    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupPath = "$targetPath.bak.$timestamp"
    if ($Force) {
        Write-Info "Force enabled: existing file will be overwritten without backup."
    } else {
        Write-Info "Backing up existing file to $backupPath"
        if (-not $DryRun) { Copy-Item $targetPath $backupPath -Force }
    }
}

# Copy source to target
if ($DryRun) {
    Write-Info "Would copy $srcPath -> $targetPath"
} else {
    Write-Info "Copying $srcPath -> $targetPath"
    Copy-Item $srcPath $targetPath -Force
}

# Copy the modules the main script requires. Without these it logs a FATAL and
# refuses to arm, so they are not optional.
if (Test-Path $srcModulesDir) {
    if (!(Test-Path $modulesTargetDir)) {
        Write-Info "Creating directory: $modulesTargetDir"
        if (-not $DryRun) { New-Item -ItemType Directory -Path $modulesTargetDir -Force | Out-Null }
    }
    foreach ($mod in Get-ChildItem -Path $srcModulesDir -Filter '*.lua') {
        $modTarget = Join-Path $modulesTargetDir $mod.Name
        if ((Test-Path $modTarget) -and (-not $Force)) {
            $modStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            Write-Info "Backing up existing module to $modTarget.bak.$modStamp"
            if (-not $DryRun) { Copy-Item $modTarget "$modTarget.bak.$modStamp" -Force }
        }
        if ($DryRun) {
            Write-Info "Would copy module $($mod.Name) -> $modTarget"
        } else {
            Write-Info "Copying module $($mod.Name) -> $modTarget"
            Copy-Item $mod.FullName $modTarget -Force
        }
    }
} else {
    Write-Warn "No modules directory at $srcModulesDir - the script will not run without it."
}

# Opt-in self-test.
if ($SelfTest) {
    $selfTestSrc = Join-Path $projectRoot 'src\selftest\reo_selftest.lua'
    $selfTestTarget = Join-Path $targetDir 'reo_selftest.lua'
    if (Test-Path $selfTestSrc) {
        if ($DryRun) {
            Write-Info "Would copy self-test reo_selftest.lua -> $selfTestTarget"
        } else {
            Write-Info "Copying self-test reo_selftest.lua -> $selfTestTarget"
            Copy-Item $selfTestSrc $selfTestTarget -Force
        }
    } else {
        Write-Warn "No self-test found at $selfTestSrc"
    }
}

Write-Host ""
Write-Host "Deployment complete." -ForegroundColor Green
if ((Test-Path $targetPath) -or $DryRun) {
    Write-Host "Installed script name: $ScriptName"
    Write-Host "Location: $targetDir"
    Write-Host "Modules: $modulesTargetDir"
}

Write-Host ""
Write-Host "Next steps:" -ForegroundColor Cyan
Write-Host "  1) Start X-Plane (or Reload All Lua Scripts from FlyWithLua menu)."
Write-Host "  2) Load a multi-engine aircraft."
Write-Host "  3) Check Log.txt for 'Random Engine Failure script loaded successfully!' and subsequent schedule/trigger logs."
