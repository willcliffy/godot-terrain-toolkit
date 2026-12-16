param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$AddonName
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$addonSrc = Join-Path $repoRoot "addons\$AddonName"
$godotPs1 = Join-Path $repoRoot "godot.ps1"
$probeSrc = Join-Path $repoRoot "tests\iso_probe.gd"

if (-not (Test-Path -LiteralPath $addonSrc)) {
    Write-Error "Addon directory not found: $addonSrc"
    exit 1
}

foreach ($required in @("plugin.cfg", "plugin.gd", "README.md")) {
    if (-not (Test-Path -LiteralPath (Join-Path $addonSrc $required))) {
        Write-Error "Missing required addon file: addons\$AddonName\$required"
        exit 1
    }
}

# Check for hardcoded cross-addon or demo paths inside addon scripts/shaders
$forbiddenHits = Get-ChildItem -Path $addonSrc -Recurse -File -Include *.gd,*.gdshader,*.glsl,*.tscn,*.tres |
    Select-String -Pattern 'res://demos/|res://addons/' -ErrorAction SilentlyContinue
if ($forbiddenHits) {
    Write-Error "Forbidden hardcoded res://addons/ or res://demos/ path found in addons\${AddonName}:"
    $forbiddenHits | ForEach-Object { Write-Host "  $($_.Path):$($_.LineNumber): $($_.Line.Trim())" }
    exit 1
}

$tmpDir = Join-Path $repoRoot ("tmp_isolation_" + $AddonName + "_" + $PID)
try {
    New-Item -ItemType Directory -Path (Join-Path $tmpDir "addons") -Force | Out-Null
    Copy-Item -Path $addonSrc -Destination (Join-Path $tmpDir "addons\$AddonName") -Recurse -Force
    Copy-Item -Path $probeSrc -Destination (Join-Path $tmpDir "iso_probe.gd") -Force

    $projContent = @"
config_version=5

[application]
config/name="IsolationTest_$AddonName"
config/features=PackedStringArray("4.7", "Forward Plus")

[editor_plugins]
enabled=PackedStringArray("res://addons/$AddonName/plugin.cfg")
"@
    Set-Content -Path (Join-Path $tmpDir "project.godot") -Value $projContent -Encoding UTF8

    $importOutput = & $godotPs1 --headless --path $tmpDir --import 2>&1
    $importExit = $LASTEXITCODE
    if ($importExit -ne 0) {
        $importOutput | ForEach-Object { Write-Host $_ }
        Write-Error "Godot --import failed in isolated project for $AddonName (exit $importExit)"
        exit 1
    }

    $probeOutput = & $godotPs1 --headless --path $tmpDir --script res://iso_probe.gd "--" $AddonName 2>&1
    $probeExit = $LASTEXITCODE
    $probeOutput | ForEach-Object { Write-Host $_ }

    $errors = @($probeOutput | Where-Object { $_ -match '^(SCRIPT ERROR|ERROR):' })
    if ($probeExit -ne 0 -or $errors.Count -gt 0) {
        Write-Error "Isolation probe failed for $AddonName (exit=$probeExit, errors=$($errors.Count))"
        exit 1
    }

    Write-Host "ISOLATION PASS: addons/$AddonName"
    exit 0
}
finally {
    if (Test-Path -LiteralPath $tmpDir) {
        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
