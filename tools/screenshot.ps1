# Opens the app, waits for results and covers to load, saves docs/screenshot.png, then closes it.
# Captures the window itself (PrintWindow), so other windows on top don't matter. Don't minimize it.
# Usage: powershell -ExecutionPolicy Bypass -File tools\screenshot.ps1 [-Wait 8]
param([int]$Wait = 8)

Add-Type -AssemblyName System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Win {
    public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attr, out RECT r, int size);
}
'@
[void][Win]::SetProcessDPIAware()   # real pixel sizes on scaled displays

$root = Split-Path $PSScriptRoot
$app = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$root\osu-search.ps1`""
try {
    for ($i = 0; $i -lt 100 -and $app.MainWindowHandle -eq 0; $i++) { Start-Sleep -Milliseconds 200; $app.Refresh() }
    if ($app.MainWindowHandle -eq 0) { throw 'App window did not appear.' }
    Start-Sleep -Seconds $Wait
    $h = $app.MainWindowHandle

    $win = New-Object Win+RECT; [void][Win]::GetWindowRect($h, [ref]$win)
    $frame = New-Object Win+RECT; [void][Win]::DwmGetWindowAttribute($h, 9, [ref]$frame, 16)   # 9 = visible bounds, without the shadow

    $bmp = New-Object Drawing.Bitmap ($win.R - $win.L), ($win.B - $win.T)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc(); [void][Win]::PrintWindow($h, $hdc, 2); $g.ReleaseHdc($hdc); $g.Dispose()   # 2 = render WPF content too

    $crop = $bmp.Clone([Drawing.Rectangle]::new($frame.L - $win.L, $frame.T - $win.T, $frame.R - $frame.L, $frame.B - $frame.T), $bmp.PixelFormat)
    $out = Join-Path $root 'docs\screenshot.png'
    New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
    $crop.Save($out, [Drawing.Imaging.ImageFormat]::Png)
    "Saved $out ($($crop.Width)x$($crop.Height))"
} finally {
    Stop-Process -Id $app.Id -ErrorAction SilentlyContinue
}
