# Lightweight z-order watcher for desktop widgets.
# Widgets stay topmost unless a fullscreen app or the taskbar overlaps them.

$mutex = New-Object System.Threading.Mutex($false, 'Local\DesktopWidgetZOrderWatcher')
if (-not $mutex.WaitOne(0)) { exit 0 }

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class WidgetZWatcher
{
    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);
    [DllImport("user32.dll")] private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    private struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    private static readonly Dictionary<IntPtr, bool> State = new Dictionary<IntPtr, bool>();
    private static readonly List<RECT> Taskbars = new List<RECT>();
    private static readonly List<IntPtr> Widgets = new List<IntPtr>();
    private static HashSet<uint> ProcessIds = new HashSet<uint>();
    private static readonly EnumWindowsProc CollectCallback = Collect;

    public static void Tick(uint[] pids)
    {
        ProcessIds = new HashSet<uint>(pids ?? new uint[0]);
        Taskbars.Clear();
        Widgets.Clear();
        EnumWindows(CollectCallback, IntPtr.Zero);

        IntPtr foreground = GetForegroundWindow();
        var alive = new HashSet<IntPtr>();

        foreach (IntPtr h in Widgets)
        {
            alive.Add(h);
            bool lower = TaskbarOverlaps(h) || FullscreenForegroundCovers(h, foreground);
            bool topmost = !lower;

            bool previous;
            if (!State.TryGetValue(h, out previous) || previous != topmost)
            {
                IntPtr after = topmost ? new IntPtr(-1) : new IntPtr(1);
                SetWindowPos(h, after, 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0040);
                State[h] = topmost;
            }
        }

        var dead = new List<IntPtr>();
        foreach (IntPtr h in State.Keys)
        {
            if (!alive.Contains(h)) dead.Add(h);
        }
        foreach (IntPtr h in dead) State.Remove(h);
    }

    private static bool Collect(IntPtr hWnd, IntPtr lParam)
    {
        if (!IsWindowVisible(hWnd)) return true;

        RECT rect;
        if (!GetWindowRect(hWnd, out rect) || rect.Right <= rect.Left || rect.Bottom <= rect.Top)
            return true;

        var className = new StringBuilder(256);
        GetClassName(hWnd, className, className.Capacity);
        string cls = className.ToString();
        if (cls == "Shell_TrayWnd" || cls == "Shell_SecondaryTrayWnd")
        {
            Taskbars.Add(rect);
            return true;
        }

        uint pid;
        GetWindowThreadProcessId(hWnd, out pid);
        if (ProcessIds.Contains(pid)) Widgets.Add(hWnd);

        return true;
    }

    private static bool TaskbarOverlaps(IntPtr hWnd)
    {
        RECT bar;
        if (!GetWindowRect(hWnd, out bar)) return false;

        foreach (RECT tray in Taskbars)
        {
            int w = Math.Max(0, Math.Min(tray.Right, bar.Right) - Math.Max(tray.Left, bar.Left));
            int h = Math.Max(0, Math.Min(tray.Bottom, bar.Bottom) - Math.Max(tray.Top, bar.Top));
            if (w > 0 && h > 0) return true;
        }
        return false;
    }

    private static bool FullscreenForegroundCovers(IntPtr widget, IntPtr foreground)
    {
        if (foreground == IntPtr.Zero || foreground == widget || !IsWindowVisible(foreground))
            return false;

        var className = new StringBuilder(256);
        GetClassName(foreground, className, className.Capacity);
        string cls = className.ToString();
        if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd" || cls == "Shell_SecondaryTrayWnd")
            return false;

        IntPtr foregroundMonitor = MonitorFromWindow(foreground, 2);
        IntPtr widgetMonitor = MonitorFromWindow(widget, 2);
        if (foregroundMonitor != widgetMonitor) return false;

        var mi = new MONITORINFO();
        mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
        if (!GetMonitorInfo(foregroundMonitor, ref mi)) return false;

        RECT r;
        if (!GetWindowRect(foreground, out r)) return false;

        RECT m = mi.rcMonitor;
        const int tolerance = 2;
        return r.Left <= m.Left + tolerance &&
               r.Top <= m.Top + tolerance &&
               r.Right >= m.Right - tolerance &&
               r.Bottom >= m.Bottom - tolerance;
    }
}
'@

function Get-WidgetProcessIds {
    $now = [Environment]::TickCount
    if ($script:PidCacheAt -and ($now - $script:PidCacheAt) -lt 2000) {
        return $script:PidCache
    }
    $script:PidCacheAt = $now
    $script:PidCache = @(
        Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object {
            ($_.Name -eq 'powershell.exe' -or $_.Name -eq 'pwsh.exe') -and
            ($_.CommandLine -like '*lyrics-bar.ps1*' -or $_.CommandLine -like '*battery-v3.ps1*')
        } |
        ForEach-Object { [uint32]$_.ProcessId }
    )
    return $script:PidCache
}

while ($true) {
    $pids = Get-WidgetProcessIds
    if ($pids.Count -gt 0) {
        [WidgetZWatcher]::Tick([uint32[]]$pids)
        Start-Sleep -Milliseconds 30
    } else {
        Start-Sleep -Milliseconds 300
    }
}
