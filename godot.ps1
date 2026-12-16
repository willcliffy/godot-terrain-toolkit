param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$GodotArgs
)

$version = if ($env:GODOT_VERSION) { $env:GODOT_VERSION } else { "4.7.2" }
$installDir = if ($env:GODOT_INSTALL_DIR) { $env:GODOT_INSTALL_DIR } else { Join-Path $env:USERPROFILE ".local\share\godot\versions" }
$consoleExe = Join-Path $installDir "$version\Godot_v$version-stable_win64_console.exe"
$guiExe = Join-Path $installDir "$version\Godot_v$version-stable_win64.exe"

$exe = if (Test-Path -LiteralPath $consoleExe) {
    $consoleExe
} elseif (Test-Path -LiteralPath $guiExe) {
    $guiExe
} else {
    Write-Error "Godot $version not found under $installDir. Run ./godot.sh once or install Godot $version."
    exit 1
}

& $exe @GodotArgs
exit $LASTEXITCODE
