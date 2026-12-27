# Shows a built Arke, transparency at 100%, over stripes of known colors, in the light and the dark
# theme, active and inactive. Logs the window's colors in front of each stripe, and a small picture
# as base64, so the glass can be checked from the log of try-build.yml.
param([string] $Exe = 'target\release-fast\arke.exe')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class W {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [StructLayout(LayoutKind.Sequential)] public struct R { public int l, t, r, b; }
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out R r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr h, int x, int y, int w, int hh, bool p);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out R r, int s);
  delegate bool Each(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(Each f, IntPtr l);
  static string Class(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  // The window as DWM draws it, border included (DWMWA_EXTENDED_FRAME_BOUNDS).
  public static R Frame(IntPtr h) { R r; DwmGetWindowAttribute(h, 9, out r, 16); return r; }
  // Minimizes every console window: the runner's agent, and a debug build's own console.
  public static int HideConsoles() {
    int n = 0;
    EnumWindows((h, l) => { if (IsWindowVisible(h) && Class(h) == "ConsoleWindowClass") { ShowWindow(h, 6); n++; } return true; }, IntPtr.Zero);
    return n;
  }
  // The largest visible top-level window of process `pid` that is not a console.
  public static IntPtr WindowOf(uint pid) {
    IntPtr best = IntPtr.Zero; long area = 0;
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid && IsWindowVisible(h) && Class(h) != "ConsoleWindowClass") {
        R r; GetWindowRect(h, out r); long a = (long)(r.r - r.l) * (r.b - r.t);
        if (a > area) { area = a; best = h; }
      }
      return true;
    }, IntPtr.Zero);
    return best;
  }
}
'@
[W]::SetProcessDPIAware() | Out-Null
Write-Host "OS build $((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuild)"
$personalize = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize'
Set-ItemProperty $personalize EnableTransparency 1 -Type DWord

function Wait($ms) {
  $until = (Get-Date).AddMilliseconds($ms)
  while ((Get-Date) -lt $until) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 20 }
}
$stripes = 'White', 'Black', 'DodgerBlue', 'Orange'
$back = New-Object Windows.Forms.Form
$back.FormBorderStyle = 'None'; $back.StartPosition = 'Manual'
$back.Bounds = New-Object Drawing.Rectangle 0, 0, 1024, 768
for ($n = 0; $n -lt 4; $n++) {
  $p = New-Object Windows.Forms.Panel
  $p.Bounds = New-Object Drawing.Rectangle ($n * 256), 0, 256, 768
  $p.BackColor = [Drawing.Color]::FromName($stripes[$n]); $back.Controls.Add($p)
}

function Shot($name) {
  $bmp = New-Object Drawing.Bitmap 1024, 768; $g = [Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen(0, 0, 0, 0, $bmp.Size)
  $line = for ($n = 0; $n -lt 4; $n++) {
    $c = $bmp.GetPixel($n * 256 + 128, 640); '{0} {1:X2}{2:X2}{3:X2}' -f $stripes[$n], $c.R, $c.G, $c.B
  }
  Write-Host "$name at y 640: $($line -join ', ')"
  $small = New-Object Drawing.Bitmap $bmp, 640, 480; $jpeg = New-Object IO.MemoryStream
  $small.Save($jpeg, [Drawing.Imaging.ImageFormat]::Jpeg)
  Write-Host "PICTURE $name $([Convert]::ToBase64String($jpeg.ToArray()))"
  $g.Dispose(); $bmp.Dispose(); $small.Dispose()
}

$env:ARKE_NO_FOLDER_HANDLER = '1'; $env:ARKE_UNINSTALL_SANDBOX = '1'
[W]::HideConsoles() | Out-Null
foreach ($theme in 'light', 'dark') {
  $dir = Join-Path $env:RUNNER_TEMP "arke-glass-$theme"
  New-Item -ItemType Directory -Force "$dir\Roaming\Arke", "$dir\Local" | Out-Null
  $settings = @{ whats_new_auto = $false; keep_running = $false; update_auto = $false; open_folders_in_arke = $false
    welcome_seen = $true; onboarding_done = $true; theme = $theme; material = 'mica'; backdrop = 'acrylic'; glass = 100
    window = @{ x = 60; y = 60; width = 900; height = 640; maximized = $false } }
  [IO.File]::WriteAllText("$dir\Roaming\Arke\settings.json", ($settings | ConvertTo-Json -Depth 4))
  $env:APPDATA = "$dir\Roaming"; $env:LOCALAPPDATA = "$dir\Local"
  $back.Show(); $back.Activate(); Wait 500
  New-Item -ItemType Directory -Force "$dir\folder" | Out-Null
  $proc = Start-Process (Resolve-Path $Exe) "$dir\folder" -PassThru
  $window = [IntPtr]::Zero
  for ($i = 0; $i -lt 60 -and $window -eq [IntPtr]::Zero; $i++) { Wait 500; $window = [W]::WindowOf([uint32]$proc.Id) }
  if ($window -eq [IntPtr]::Zero) { Write-Host 'no Arke window'; exit 1 }
  [W]::MoveWindow($window, 40, 40, 944, 688, $true) | Out-Null
  [W]::SetForegroundWindow($window) | Out-Null; Wait 5000
  Shot "$theme-active"
  # In front of nothing but itself: another window takes the focus.
  $other = New-Object Windows.Forms.Form
  $other.StartPosition = 'Manual'; $other.Bounds = New-Object Drawing.Rectangle 0, 740, 200, 28
  $other.Show(); $other.Activate(); Wait 1500
  Shot "$theme-inactive"
  $other.Close()
  Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
  Get-ChildItem $dir -Recurse -Filter 'arke*.log' | Get-Content | Select-String 'glass|WARN|ERROR|panick' | Select-Object -First 20 | ForEach-Object { Write-Host $_ }
}
