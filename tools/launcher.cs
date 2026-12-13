// Tiny launcher so the app has a proper .exe with an icon. It only starts osu-search.ps1
// (next to the exe) with PowerShell, hidden, so no console window flashes.
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

class Launcher
{
    static void Main()
    {
        string dir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        string script = Path.Combine(dir, "osu-search.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show("osu-search.ps1 was not found next to this exe.\nKeep the exe in the same folder as the script.",
                "osu! beatmap browser", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }
        var psi = new ProcessStartInfo("powershell.exe",
            "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + script + "\"");
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        Process.Start(psi);
    }
}
