# Vouy Persistent Windows Computer Use Daemon (Win32 + UIAutomation + Layered Blue Overlay)
# Runs hidden via stdin/stdout JSON-lines with zero console windows.
$ErrorActionPreference = "SilentlyContinue"
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

Add-Type @"
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

public static class VouyWin32 {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int maxCount);
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, int dwData, UIntPtr dwExtraInfo);
    [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    public const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    public const uint MOUSEEVENTF_LEFTUP = 0x0004;
    public const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    public const uint MOUSEEVENTF_RIGHTUP = 0x0010;
    public const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020;
    public const uint MOUSEEVENTF_MIDDLEUP = 0x0040;
    public const uint MOUSEEVENTF_WHEEL = 0x0800;
    public const uint MOUSEEVENTF_HWHEEL = 0x1000;
    public const uint WM_CLOSE = 0x0010;

    public static List<Dictionary<string, object>> ListWindows() {
        var list = new List<Dictionary<string, object>>();
        IntPtr fg = GetForegroundWindow();
        EnumWindows((hWnd, lParam) => {
            if (!IsWindowVisible(hWnd)) return true;
            int len = GetWindowTextLength(hWnd);
            if (len <= 0) return true;
            var sb = new StringBuilder(len + 1);
            GetWindowText(hWnd, sb, sb.Capacity);
            string title = sb.ToString().Trim();
            if (string.IsNullOrEmpty(title) || title == "Vouy Computer Use Overlay") return true;
            RECT r;
            GetWindowRect(hWnd, out r);
            if ((r.Right - r.Left) < 40 || (r.Bottom - r.Top) < 30) return true;
            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            string app = "";
            try { app = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName; } catch {}
            list.Add(new Dictionary<string, object> {
                { "hwnd", hWnd.ToInt64() },
                { "app", app },
                { "title", title },
                { "active", hWnd == fg },
                { "x", r.Left },
                { "y", r.Top },
                { "w", r.Right - r.Left },
                { "h", r.Bottom - r.Top }
            });
            return true;
        }, IntPtr.Zero);
        return list;
    }

    public static void SmoothMove(int x2, int y2, int steps) {
        Point p = Cursor.Position;
        int x1 = p.X, y1 = p.Y;
        if (steps < 1) { SetCursorPos(x2, y2); return; }
        for (int i = 1; i <= steps; i++) {
            double t = (double)i / steps;
            double e = 1.0 - Math.Pow(1.0 - t, 3.0);
            SetCursorPos((int)(x1 + (x2 - x1) * e), (int)(y1 + (y2 - y1) * e));
            Thread.Sleep(6);
        }
    }
}

public class VouyBlueOverlay : Form {
    private float _alpha = 0f;
    private float _targetAlpha = 0f;
    private float _cx = 300f, _cy = 180f, _tx = 300f, _ty = 180f;
    private string _status = "Vouy";
    private string _pill = "";
    private DateTime _pillUntil = DateTime.MinValue;
    private RectangleF _callout = RectangleF.Empty;
    private string _calloutLabel = "";
    private DateTime _calloutUntil = DateTime.MinValue;
    private DateTime _lastAction = DateTime.MinValue;
    private double _pulse = 0.0;
    private System.Windows.Forms.Timer _timer;

    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= 0x80000 | 0x20 | 0x80 | 0x08000000; // LAYERED | TRANSPARENT | TOOLWINDOW | NOACTIVATE
            return cp;
        }
    }

    public VouyBlueOverlay() {
        this.Text = "Vouy Computer Use Overlay";
        this.FormBorderStyle = FormBorderStyle.None;
        this.ShowInTaskbar = false;
        this.TopMost = true;
        this.DoubleBuffered = true;
        this.BackColor = Color.Magenta;
        this.TransparencyKey = Color.Magenta;
        this.Bounds = Screen.PrimaryScreen.Bounds;
        _timer = new System.Windows.Forms.Timer();
        _timer.Interval = 33;
        _timer.Tick += (s, e) => TickAnim();
    }

    public void Send(string op, double x, double y, string status, string text, double w, double h) {
        if (this.InvokeRequired) {
            this.BeginInvoke((Action)(() => Send(op, x, y, status, text, w, h)));
            return;
        }
        if (op == "hide") {
            _targetAlpha = 0f;
            _pill = "";
            _callout = RectangleF.Empty;
            _calloutUntil = DateTime.MinValue;
            if (!_timer.Enabled) _timer.Start();
            return;
        }
        _targetAlpha = 1f;
        _lastAction = DateTime.UtcNow;
        _pulse = 1.0;
        if (!string.IsNullOrEmpty(status)) _status = status.Length > 28 ? status.Substring(0, 28) : status;
        if (x >= 0 && y >= 0) {
            _tx = (float)x; _ty = (float)y;
        }
        if (op == "pill" && !string.IsNullOrEmpty(text)) {
            _pill = text; _pillUntil = DateTime.UtcNow.AddSeconds(5.5);
        }
        if ((op == "callout" || op == "highlight" || op == "point") && x >= 0 && y >= 0) {
            _callout = new RectangleF((float)x, (float)y, (float)Math.Max(0, w), (float)Math.Max(0, h));
            _calloutLabel = !string.IsNullOrEmpty(text) ? text : _status;
            _calloutUntil = DateTime.UtcNow.AddSeconds(6.0);
        }
        if (!this.Visible) {
            this.Bounds = Screen.PrimaryScreen.Bounds;
            this.Show();
        }
        if (!_timer.Enabled) _timer.Start();
        this.Invalidate();
    }

    private void TickAnim() {
        if (_targetAlpha > 0f && (DateTime.UtcNow - _lastAction).TotalSeconds > 11.0) _targetAlpha = 0f;
        _alpha += (_targetAlpha - _alpha) * 0.22f;
        this.Opacity = Math.Min(1.0, _alpha * 0.92);
        _cx += (_tx - _cx) * 0.35f;
        _cy += (_ty - _cy) * 0.35f;
        _pulse = Math.Max(0.0, _pulse - 0.08);
        if (_alpha < 0.02f && _targetAlpha == 0f) {
            _timer.Stop();
            this.Hide();
            return;
        }
        this.Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e) {
        if (_alpha < 0.02f) return;
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        int w = this.Width, h = this.Height;

        Color blueBright = Color.FromArgb(255, 59, 130, 246);
        Color blueSky = Color.FromArgb(255, 125, 211, 252);

        for (int i = 0; i < 4; i++) {
            double phase = DateTime.UtcNow.TimeOfDay.TotalSeconds * 2 - i * Math.PI / 2;
            int span = (int)(4 + Math.Sin(phase) * 1.5 + _pulse * 2);
            Rectangle band = i == 0 ? new Rectangle(0,0,w,span) :
                i == 1 ? new Rectangle(w-span,0,span,h) :
                i == 2 ? new Rectangle(0,h-span,w,span) : new Rectangle(0,0,span,h);
            using (var fade = new LinearGradientBrush(band, blueBright,
                    blueSky, 90f + i * 90f))
                g.FillRectangle(fade, band);
        }

        // Optional Sky-style callout box
        if (DateTime.UtcNow < _calloutUntil) {
            using (var pen = new Pen(Color.FromArgb(255, 47, 110, 245), 3f)) {
                if (_callout.Width > 4 && _callout.Height > 4)
                    g.DrawRectangle(pen, _callout.X, _callout.Y, _callout.Width, _callout.Height);
                else
                    g.DrawEllipse(pen, _callout.X - 18, _callout.Y - 18, 36, 36);
            }
        }

        // Sky-style top-center pill
        if (!string.IsNullOrEmpty(_pill) && DateTime.UtcNow < _pillUntil) {
            using (var font = new Font("Segoe UI", 10f, FontStyle.Bold)) {
                SizeF sz = g.MeasureString(_pill, font);
                float bw = sz.Width + 36f, bh = sz.Height + 14f;
                float px = (w - bw) / 2f, py = 20f;
                using (var bg = new SolidBrush(Color.FromArgb(255, 248, 252, 255)))
                using (var rim = new Pen(blueSky, 1.6f))
                using (var dot = new SolidBrush(Color.FromArgb(255, 47, 110, 245)))
                using (var fg = new SolidBrush(Color.FromArgb(255, 15, 23, 42))) {
                    g.FillRectangle(bg, px, py, bw, bh);
                    g.DrawRectangle(rim, px, py, bw, bh);
                    g.FillEllipse(dot, px + 11f, py + bh / 2f - 4f, 8f, 8f);
                    g.DrawString(_pill, font, fg, px + 24f, py + 6f);
                }
            }
        }

        // Custom chunky rounded bright-blue cursor (#2f6ef5) + crisp white outline
        g.TranslateTransform(_cx, _cy);
        using (var path = new GraphicsPath()) {
            path.AddBezier(2.4f, 0.7f, 0.2f, 0.2f, 0.5f, 2.5f, 1.7f, 20.6f);
            path.AddBezier(1.7f, 20.6f, 2.0f, 23.8f, 5.2f, 22.0f, 8.3f, 18.6f);
            path.AddBezier(8.3f, 18.6f, 10.2f, 17.6f, 15.6f, 17.5f, 18.6f, 13.0f);
            path.AddLine(18.6f, 13.0f, 4.4f, 1.4f);
            path.CloseFigure();
            using (var brush = new SolidBrush(Color.FromArgb(255, 47, 110, 245)))
            using (var pen = new Pen(Color.White, 2f) { LineJoin = LineJoin.Round }) {
                g.FillPath(brush, path);
                g.DrawPath(pen, path);
            }
        }
        using (var font = new Font("Segoe UI", 8.5f, FontStyle.Bold)) {
            SizeF sz = g.MeasureString(_status, font);
            float bx = 18f, by = 18f, bw = sz.Width + 14f, bh = sz.Height + 6f;
            using (var bg = new SolidBrush(Color.FromArgb(255, 47, 110, 245)))
            using (var fg = new SolidBrush(Color.White)) {
                g.FillRectangle(bg, bx, by, bw, bh);
                g.DrawString(_status, font, fg, bx + 7f, by + 3f);
            }
        }
    }
}
"@ -ReferencedAssemblies System.Windows.Forms, System.Drawing -ErrorAction Stop

function Test-SafeHttpUrl($u) {
    if ([string]::IsNullOrWhiteSpace($u)) { return $false }
    if ($u -match "[\r\n\t\s]") { return $false }
    return ($u.StartsWith("http://", [System.StringComparison]::OrdinalIgnoreCase) -or $u.StartsWith("https://", [System.StringComparison]::OrdinalIgnoreCase))
}

$script:overlay = $null
$script:overlayReady = New-Object System.Threading.ManualResetEventSlim($false)
$overlayThread = New-Object System.Threading.Thread([System.Threading.ThreadStart]{
    $script:overlay = New-Object VouyBlueOverlay
    $script:overlayReady.Set()
    [System.Windows.Forms.Application]::Run()
})
$overlayThread.SetApartmentState([System.Threading.ApartmentState]::STA)
$overlayThread.IsBackground = $true
$overlayThread.Start()
$script:overlayReady.Wait(2000) | Out-Null

function Resolve-XY($rx, $ry) {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $x = if ($null -ne $rx) { [double]$rx } else { 0.5 }
    $y = if ($null -ne $ry) { [double]$ry } else { 0.5 }
    if ($x -ge 0.0 -and $x -le 1.0 -and $y -ge 0.0 -and $y -le 1.0) {
        return @([int]($b.Left + $x * $b.Width), [int]($b.Top + $y * $b.Height))
    }
    return @([int]$x, [int]$y)
}

function Send-Overlay($op, $x, $y, $status, $text, $w, $h) {
    if ($null -ne $script:overlay) {
        $script:overlay.Send($op, $x, $y, $status, $text, $w, $h)
    }
}

function Send-Combo($combo) {
    $c = ($combo.ToString()).ToLower().Trim()
    $map = @{
        "return" = "{ENTER}"; "enter" = "{ENTER}"; "tab" = "{TAB}"; "escape" = "{ESC}"; "esc" = "{ESC}";
        "backspace" = "{BACKSPACE}"; "delete" = "{DELETE}"; "space" = " ";
        "up" = "{UP}"; "down" = "{DOWN}"; "left" = "{LEFT}"; "right" = "{RIGHT}";
        "home" = "{HOME}"; "end" = "{END}"; "pageup" = "{PGUP}"; "pagedown" = "{PGDN}";
    }
    $parts = $c -split "\+"
    $prefix = ""
    $key = $parts[-1]
    for ($i = 0; $i -lt $parts.Length - 1; $i++) {
        switch ($parts[$i].Trim()) {
            "ctrl" { $prefix += "^" }
            "control" { $prefix += "^" }
            "alt" { $prefix += "%" }
            "shift" { $prefix += "+" }
        }
    }
    $k = if ($map.ContainsKey($key)) { $map[$key] } else { $key }
    [System.Windows.Forms.SendKeys]::SendWait("$prefix$k")
}

function Read-UIElements($maxItems) {
    $els = @()
    try {
        $fg = [VouyWin32]::GetForegroundWindow()
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($fg)
        if ($null -eq $root) { return $els }
        $cond = [System.Windows.Automation.Condition]::TrueCondition
        $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)
        for ($i = 0; $i -lt $all.Count -and $els.Count -lt $maxItems; $i++) {
            $el = $all.Item($i)
            $name = $el.Current.Name
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            $rect = $el.Current.BoundingRectangle
            if ($rect.IsEmpty -or $rect.Width -lt 4 -or $rect.Height -lt 4) { continue }
            $els += @{
                role = $el.Current.ControlType.ProgrammaticName -replace "^ControlType\.", ""
                name = $name.Substring(0, [Math]::Min(80, $name.Length))
                cx = [int]($rect.Left + $rect.Width / 2)
                cy = [int]($rect.Top + $rect.Height / 2)
                w = [int]$rect.Width
                h = [int]$rect.Height
            }
        }
    } catch {}
    return $els
}

function Handle-Request($req) {
    $action = ("" + $req.action).ToLower().Trim()
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds

    if ($action -eq "hide_overlay") {
        Send-Overlay "hide" -1 -1 "" "" 0 0
        return @{ ok = $true }
    }
    if ($action -eq "pill") {
        Send-Overlay "pill" -1 -1 "Vouy" ("" + $req.text) 0 0
        return @{ ok = $true; shown = "pill" }
    }
    if ($action -in @("callout", "highlight", "point")) {
        $xy = Resolve-XY $req.x $req.y
        $bw = if ($null -ne $req.w) { [double]$req.w } else { 0 }
        $bh = if ($null -ne $req.h) { [double]$req.h } else { 0 }
        if ($bw -gt 0 -and $bw -le 1) { $bw *= $b.Width }
        if ($bh -gt 0 -and $bh -le 1) { $bh *= $b.Height }
        Send-Overlay $action $xy[0] $xy[1] "Look here" ("" + $req.text) $bw $bh
        return @{ ok = $true; shown = $action; x = $xy[0]; y = $xy[1] }
    }
    if ($action -in @("inspect_state", "state", "desktop_state")) {
        Send-Overlay "read" -1 -1 "Inspecting" "" 0 0
        $wins = [VouyWin32]::ListWindows()
        $active = $wins | Where-Object { $_["active"] -eq $true } | Select-Object -First 1
        $maxUi = if ($req.max_items) { [int]$req.max_items } else { 30 }
        $ui = Read-UIElements $maxUi
        return @{ ok = $true; screen_width = $b.Width; screen_height = $b.Height; active_window = $active; windows = @($wins | Select-Object -First 18); ui_elements = $ui }
    }
    if ($action -in @("list_windows", "list_apps")) {
        Send-Overlay "read" -1 -1 "Scanning apps" "" 0 0
        $wins = [VouyWin32]::ListWindows()
        $apps = @($wins | ForEach-Object { "$($_['app']): $($_['title'])" })
        return @{ ok = $true; apps = $apps; windows = $wins; screen_width = $b.Width; screen_height = $b.Height }
    }
    if ($action -in @("focus_window", "window_action")) {
        $qApp = ("" + $req.app).Trim().ToLower()
        $qTitle = ("" + $req.title).Trim().ToLower()
        if (-not $qApp -and -not $qTitle) { return @{ ok = $false; error = "Missing app or title" } }
        $op = if ($req.window_op) { ("" + $req.window_op).ToLower() } else { "focus" }
        $label = if ($qApp) { $qApp } else { $qTitle }
        Send-Overlay "focus" -1 -1 "Focus $label" "" 0 0
        $wins = [VouyWin32]::ListWindows()
        $hit = $wins | Where-Object {
            $a = ("" + $_["app"]).ToLower()
            $t = ("" + $_["title"]).ToLower()
            $mApp = (-not $qApp) -or $a.Contains($qApp) -or $t.Contains($qApp)
            $mTitle = (-not $qTitle) -or $t.Contains($qTitle)
            $mApp -and $mTitle
        } | Select-Object -First 1
        if ($null -eq $hit) { return @{ ok = $false; error = "No window matching '$label'" } }
        $hwnd = [IntPtr]([long]$hit["hwnd"])
        switch ($op) {
            "maximize" { [VouyWin32]::ShowWindow($hwnd, 3) | Out-Null }
            "minimize" { [VouyWin32]::ShowWindow($hwnd, 6) | Out-Null }
            "close" { [VouyWin32]::PostMessage($hwnd, [VouyWin32]::WM_CLOSE, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }
            "move_resize" {
                $bnd = $req.bounds
                [VouyWin32]::MoveWindow($hwnd, [int]$bnd.x, [int]$bnd.y, [int]$bnd.width, [int]$bnd.height, $true) | Out-Null
            }
            default {
                [VouyWin32]::ShowWindow($hwnd, 9) | Out-Null
                [VouyWin32]::SetForegroundWindow($hwnd) | Out-Null
            }
        }
        return @{ ok = $true; window = $hit }
    }
    if ($action -in @("read_ui", "read_screen")) {
        Send-Overlay "read" -1 -1 "Reading UI" "" 0 0
        $maxUi = if ($req.max_items) { [int]$req.max_items } else { 60 }
        $els = Read-UIElements $maxUi
        return @{ ok = $true; count = $els.Count; elements = $els }
    }
    if ($action -eq "click_text") {
        $needle = ("" + $req.text).Trim().ToLower()
        if (-not $needle) { return @{ ok = $false; error = "Missing text" } }
        $els = Read-UIElements 100
        foreach ($el in $els) {
            if (("" + $el.name).ToLower().Contains($needle)) {
                Send-Overlay "click" $el.cx $el.cy $el.name "" 0 0
                [VouyWin32]::SmoothMove($el.cx, $el.cy, 8)
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTDOWN, 0, 0, 0, [UIntPtr]::Zero)
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTUP, 0, 0, 0, [UIntPtr]::Zero)
                return @{ ok = $true; clicked = $el; x = $el.cx; y = $el.cy }
            }
        }
        return @{ ok = $false; error = "Could not find UI element matching '$needle'" }
    }
    if ($action -eq "screenshot") {
        Send-Overlay "screenshot" -1 -1 "Looking" "" 0 0
        $rawW = if ($req.max_width) { [int]$req.max_width } else { 1280 }
        $maxW = [Math]::Max(320, [Math]::Min(3840, $rawW))
        $dir = Join-Path $env:USERPROFILE ".vouy\cache\screen"
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $path = Join-Path $dir "screen-$ts.jpg"
        $bmp = New-Object System.Drawing.Bitmap($b.Width, $b.Height)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
        $g.Dispose()
        $outW = $b.Width; $outH = $b.Height
        if ($b.Width -gt $maxW) {
            $outW = $maxW
            $outH = [Math]::Max(1, [int]([double]$b.Height * $maxW / $b.Width))
            $resized = New-Object System.Drawing.Bitmap($outW, $outH)
            $rg = [System.Drawing.Graphics]::FromImage($resized)
            $rg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $rg.DrawImage($bmp, 0, 0, $outW, $outH)
            $rg.Dispose(); $bmp.Dispose(); $bmp = $resized
        }
        $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Jpeg)
        $bmp.Dispose()
        Get-ChildItem -Path $dir -Filter "screen-*.jpg" | Sort-Object LastWriteTime -Descending | Select-Object -Skip 12 | Remove-Item -Force -ErrorAction SilentlyContinue
        return @{ ok = $true; path = $path; image_width = $outW; image_height = $outH; screen_width = $b.Width; screen_height = $b.Height }
    }
    if ($action -eq "open_app") {
        $app = ("" + $req.app).Trim()
        if (-not $app) { return @{ ok = $false; error = "Missing app name" } }
        Send-Overlay "open_app" -1 -1 "Open $app" "" 0 0
        if ($app.Length -gt 200 -or $app -match '[\x00-\x1f]') { return @{ ok = $false; error = "Invalid app name" } }
        $aliases = @{ calculator = "calc"; calc = "calc"; paint = "mspaint"; "task manager" = "taskmgr"; "command prompt" = "cmd"; cmd = "cmd"; "file explorer" = "explorer"; explorer = "explorer"; "control panel" = "control"; "snipping tool" = "snippingtool"; wordpad = "write"; notepad = "notepad"; "windows terminal" = "wt"; terminal = "wt"; powershell = "powershell"; settings = "ms-settings:" }
        $key = $app.ToLower()
        $names = @()
        if ($aliases.ContainsKey($key)) { $names += $aliases[$key] }
        $names += $app
        foreach ($n in $names) {
            try { Start-Process $n -ErrorAction Stop; return @{ ok = $true; opened = $app } } catch { }
        }
        # Last resort: a Start menu shortcut whose name matches.
        $roots = @("$env:ProgramData\Microsoft\Windows\Start Menu\Programs", "$env:APPDATA\Microsoft\Windows\Start Menu\Programs")
        $lnk = Get-ChildItem -Path $roots -Filter "*.lnk" -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.BaseName -like "*$app*" } | Select-Object -First 1
        if ($lnk) {
            try { Start-Process $lnk.FullName -ErrorAction Stop; return @{ ok = $true; opened = $app } } catch { }
        }
        return @{ ok = $false; error = "No app named `"$app`" was found" }
    }
    if ($action -eq "open_url") {
        $url = ("" + $req.url).Trim()
        if (-not (Test-SafeHttpUrl $url)) { return @{ ok = $false; error = "URL must start with http:// or https://" } }
        Send-Overlay "browser" -1 -1 "Opening URL" "" 0 0
        Start-Process $url
        return @{ ok = $true; opened = $url }
    }
    if ($action -eq "browser") {
        $bop = ("" + $req.browser_action).ToLower().Trim()
        Send-Overlay "browser" -1 -1 "Browser $bop" "" 0 0
        if ($req.browser) {
            $null = Handle-Request @{ action = "focus_window"; app = $req.browser }
            Start-Sleep -Milliseconds 90
        }
        switch ($bop) {
            "open_url" {
                $u = ("" + $req.url).Trim()
                if (-not (Test-SafeHttpUrl $u)) { return @{ ok = $false; error = "URL must start with http:// or https://" } }
                Start-Process $u; return @{ ok = $true; url = $u }
            }
            "new_tab" { Send-Combo "ctrl+t"; return @{ ok = $true } }
            "close_tab" { Send-Combo "ctrl+w"; return @{ ok = $true } }
            "next_tab" { Send-Combo "ctrl+tab"; return @{ ok = $true } }
            "prev_tab" { Send-Combo "ctrl+shift+tab"; return @{ ok = $true } }
            "back" { Send-Combo "alt+left"; return @{ ok = $true } }
            "forward" { Send-Combo "alt+right"; return @{ ok = $true } }
            "refresh" { Send-Combo "ctrl+r"; return @{ ok = $true } }
            "reload" { Send-Combo "ctrl+r"; return @{ ok = $true } }
            "address_bar" {
                Send-Combo "ctrl+l"
                if ($req.url) { Start-Sleep -Milliseconds 60; [System.Windows.Forms.Clipboard]::SetText("" + $req.url); Send-Combo "ctrl+v"; Start-Sleep -Milliseconds 30; Send-Combo "return" }
                return @{ ok = $true; url = $req.url }
            }
            "navigate" {
                Send-Combo "ctrl+l"
                if ($req.url) { Start-Sleep -Milliseconds 60; [System.Windows.Forms.Clipboard]::SetText("" + $req.url); Send-Combo "ctrl+v"; Start-Sleep -Milliseconds 30; Send-Combo "return" }
                return @{ ok = $true; url = $req.url }
            }
            "find" {
                Send-Combo "ctrl+f"
                if ($req.text) { Start-Sleep -Milliseconds 60; [System.Windows.Forms.Clipboard]::SetText("" + $req.text); Send-Combo "ctrl+v"; Send-Combo "return" }
                return @{ ok = $true }
            }
            "scroll_down" { [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_WHEEL, 0, 0, -480, [UIntPtr]::Zero); return @{ ok = $true } }
            "scroll_up" { [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_WHEEL, 0, 0, 480, [UIntPtr]::Zero); return @{ ok = $true } }
            default { return @{ ok = $false; error = "Unknown browser_action: $bop" } }
        }
    }
    if ($action -in @("move", "click", "double_click", "right_click", "middle_click")) {
        $xy = Resolve-XY $req.x $req.y
        Send-Overlay $action $xy[0] $xy[1] $action "" 0 0
        [VouyWin32]::SmoothMove($xy[0], $xy[1], 8)
        switch ($action) {
            "click" {
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTDOWN, 0, 0, 0, [UIntPtr]::Zero)
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTUP, 0, 0, 0, [UIntPtr]::Zero)
            }
            "double_click" {
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTDOWN, 0, 0, 0, [UIntPtr]::Zero)
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTUP, 0, 0, 0, [UIntPtr]::Zero)
                Start-Sleep -Milliseconds 45
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTDOWN, 0, 0, 0, [UIntPtr]::Zero)
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTUP, 0, 0, 0, [UIntPtr]::Zero)
            }
            "right_click" {
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_RIGHTDOWN, 0, 0, 0, [UIntPtr]::Zero)
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_RIGHTUP, 0, 0, 0, [UIntPtr]::Zero)
            }
            "middle_click" {
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_MIDDLEDOWN, 0, 0, 0, [UIntPtr]::Zero)
                [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_MIDDLEUP, 0, 0, 0, [UIntPtr]::Zero)
            }
        }
        return @{ ok = $true; x = $xy[0]; y = $xy[1] }
    }
    if ($action -eq "drag") {
        $p1 = Resolve-XY $req.x $req.y
        $p2 = Resolve-XY $req.to_x $req.to_y
        Send-Overlay "drag" $p1[0] $p1[1] "Dragging" "" 0 0
        [VouyWin32]::SmoothMove($p1[0], $p1[1], 6)
        [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTDOWN, 0, 0, 0, [UIntPtr]::Zero)
        [VouyWin32]::SmoothMove($p2[0], $p2[1], 14)
        [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_LEFTUP, 0, 0, 0, [UIntPtr]::Zero)
        Send-Overlay "move" $p2[0] $p2[1] "Dropped" "" 0 0
        return @{ ok = $true; from = $p1; to = $p2 }
    }
    if ($action -eq "type") {
        $txt = "" + $req.text
        Send-Overlay "type" -1 -1 "Typing" "" 0 0
        if ($txt.Length -gt 0) {
            [System.Windows.Forms.Clipboard]::SetText($txt)
            Start-Sleep -Milliseconds 25
            Send-Combo "ctrl+v"
        }
        return @{ ok = $true }
    }
    if ($action -eq "key") {
        $combo = "" + $(if ($req.combo) { $req.combo } else { $req.text })
        Send-Overlay "key" -1 -1 "Key $combo" "" 0 0
        Send-Combo $combo
        return @{ ok = $true }
    }
    if ($action -eq "scroll") {
        $dy = if ($null -ne $req.dy) { [int]$req.dy } else { -360 }
        Send-Overlay "scroll" -1 -1 "Scrolling" "" 0 0
        if ($null -ne $req.x -and $null -ne $req.y) {
            $xy = Resolve-XY $req.x $req.y
            [VouyWin32]::SmoothMove($xy[0], $xy[1], 4)
        }
        [VouyWin32]::mouse_event([VouyWin32]::MOUSEEVENTF_WHEEL, 0, 0, $dy, [UIntPtr]::Zero)
        return @{ ok = $true }
    }
    if ($action -eq "clipboard_get") {
        return @{ ok = $true; text = [System.Windows.Forms.Clipboard]::GetText() }
    }
    if ($action -eq "clipboard_set") {
        $txt = "" + $req.text
        if ([string]::IsNullOrEmpty($txt)) {
            [System.Windows.Forms.Clipboard]::Clear()
        } else {
            [System.Windows.Forms.Clipboard]::SetText($txt)
        }
        return @{ ok = $true }
    }
    if ($action -eq "wait") {
        $ms = [Math]::Max(10, [Math]::Min(10000, [int]$(if ($req.ms) { $req.ms } else { 300 })))
        Start-Sleep -Milliseconds $ms
        return @{ ok = $true; waited_ms = $ms }
    }
    return @{ ok = $false; error = "Unknown Windows computer_use action: $action" }
}

while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try {
        $req = $line | ConvertFrom-Json
        $res = Handle-Request $req
    } catch {
        $res = @{ ok = $false; error = $_.Exception.Message }
    }
    [Console]::Out.WriteLine(($res | ConvertTo-Json -Compress -Depth 6))
    [Console]::Out.Flush()
}
