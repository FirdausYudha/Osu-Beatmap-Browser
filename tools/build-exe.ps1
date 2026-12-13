# Builds osu-beatmap-browser.exe (launcher with the app icon) using the C# compiler that ships with Windows.
# Usage: powershell -ExecutionPolicy Bypass -File tools\build-exe.ps1
$root = Split-Path $PSScriptRoot
$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
$out = Join-Path $root 'osu-beatmap-browser.exe'
& $csc /nologo /target:winexe /optimize+ /reference:System.Windows.Forms.dll `
    "/win32icon:$root\assets\icon.ico" "/out:$out" "$PSScriptRoot\launcher.cs"
if ($LASTEXITCODE) { throw "csc failed ($LASTEXITCODE)" }
"Built $out"
