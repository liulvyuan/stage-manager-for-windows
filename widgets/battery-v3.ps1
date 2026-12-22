param([switch]$NoGui, [int]$Loops = 1)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class ZTop
{
    [DllImport("user32.dll")] public static extern IntPtr SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll", EntryPoint="GetWindowLongPtrW")] public static extern IntPtr GetWindowLongPtr(IntPtr h, int index);
    [DllImport("user32.dll", EntryPoint="SetWindowLongPtrW")] public static extern IntPtr SetWindowLongPtr(IntPtr h, int index, IntPtr value);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr h, int command);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);
    [DllImport("user32.dll")] public static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO mi);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder name, int count);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string className, string windowName);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    public struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    public static bool IsFullscreenForeground(IntPtr bar)
    {
        if (bar == IntPtr.Zero) return false;
        IntPtr fg = GetForegroundWindow();
        if (fg == IntPtr.Zero || fg == bar || !IsWindowVisible(fg)) return false;

        var cn = new System.Text.StringBuilder(256);
        GetClassName(fg, cn, cn.Capacity);
        string cls = cn.ToString();
        if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd") return false;

        IntPtr fgMon = MonitorFromWindow(fg, 2);
        IntPtr barMon = MonitorFromWindow(bar, 2);
        if (fgMon != barMon) return false;

        var mi = new MONITORINFO();
        mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
        if (!GetMonitorInfo(fgMon, ref mi)) return false;

        RECT r;
        if (!GetWindowRect(fg, out r)) return false;

        RECT m = mi.rcMonitor;
        const int tol = 2;
        return r.Left <= m.Left + tol && r.Top <= m.Top + tol &&
               r.Right >= m.Right - tol && r.Bottom >= m.Bottom - tol;
    }

    public static bool IsTaskbarOverlapping(IntPtr bar)
    {
        if (bar == IntPtr.Zero || !IsWindowVisible(bar)) return false;
        IntPtr tray = FindWindow("Shell_TrayWnd", null);
        if (tray == IntPtr.Zero || !IsWindowVisible(tray)) return false;

        RECT t, b;
        if (!GetWindowRect(tray, out t) || !GetWindowRect(bar, out b)) return false;

        int w = Math.Max(0, Math.Min(t.Right, b.Right) - Math.Max(t.Left, b.Left));
        int h = Math.Max(0, Math.Min(t.Bottom, b.Bottom) - Math.Max(t.Top, b.Top));
        return w > 0 && h > 0;
    }

    // ClassIsland（课表组件）窗口矩形，用于把电量组件放到它上方左侧
    public static RECT GetClassIslandRect()
    {
        IntPtr h = FindWindow(null, "ClassIsland");
        RECT r = new RECT();
        r.Left = r.Top = -1;
        if (h == IntPtr.Zero || !IsWindowVisible(h)) return r;
        if (!GetWindowRect(h, out r)) { r.Left = r.Top = -1; }
        return r;
    }

    public static void SetLevel(IntPtr h, bool topmost)
    {
        IntPtr after = topmost ? new IntPtr(-1) : new IntPtr(1);
        SetWindowPos(h, after, 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0040);
    }

    public static void Apply(IntPtr h)
    {
        if (h == IntPtr.Zero) return;
        // 工具窗口 + 不激活：Win+D/显示桌面不会把它当普通窗口最小化。
        long style = GetWindowLongPtr(h, -20).ToInt64();
        style |= 0x00000080L | 0x08000000L;
        SetWindowLongPtr(h, -20, new IntPtr(style));
        Keep(h);
    }
    public static void Keep(IntPtr h) { SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0040); }
    public static void Restore(IntPtr h)
    {
        if (h == IntPtr.Zero) return;
        if (IsIconic(h)) ShowWindowAsync(h, 9);
        Apply(h);
    }
}
'@

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public class OutRead
{
    [StructLayout(LayoutKind.Sequential)]
    public struct OVERLAPPED { public IntPtr Internal; public IntPtr InternalHigh; public uint Offset; public uint OffsetHigh; public IntPtr hEvent; }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr CreateEventW(IntPtr sec, bool manual, bool initial, IntPtr name);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool WriteFile(IntPtr h, IntPtr buf, int n, IntPtr written, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool ReadFile(IntPtr h, IntPtr buf, int n, IntPtr read, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetOverlappedResult(IntPtr h, IntPtr ov, out int transferred, bool wait);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CancelIoEx(IntPtr h, IntPtr ov);

    const string GuidStr = "{4d1e55b2-f16f-11cf-88cb-001111000030}";
    const uint FILE_FLAG_OVERLAPPED = 0x40000000;
    const int ERROR_IO_PENDING = 997;

    public static string MakePath(string instanceId) { return "\\\\?\\" + instanceId.Replace('\\', '#') + "#" + GuidStr; }

    static bool Io(IntPtr h, byte[] buf, bool write, int len, int timeoutMs)
    {
        IntPtr mem = Marshal.AllocHGlobal(len), ov = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(OVERLAPPED))), ev = CreateEventW(IntPtr.Zero, true, false, IntPtr.Zero);
        try
        {
            if (write) Marshal.Copy(buf, 0, mem, len);
            else for (int i = 0; i < len; i++) Marshal.WriteByte(mem, i, 0);
            var o = new OVERLAPPED(); o.hEvent = ev;
            Marshal.StructureToPtr(o, ov, false);
            bool ok = write ? WriteFile(h, mem, len, IntPtr.Zero, ov) : ReadFile(h, mem, len, IntPtr.Zero, ov);
            if (!ok)
            {
                int err = Marshal.GetLastWin32Error();
                if (err != ERROR_IO_PENDING) { CancelIoEx(h, ov); return false; }
                if (WaitForSingleObject(ev, (uint)timeoutMs) != 0) { CancelIoEx(h, ov); WaitForSingleObject(ev, 400); return false; }
            }
            int t;
            if (!GetOverlappedResult(h, ov, out t, true)) return false;
            if (!write) Marshal.Copy(mem, buf, 0, len);
            return true;
        }
        finally { Marshal.FreeHGlobal(mem); Marshal.FreeHGlobal(ov); CloseHandle(ev); }
    }

    public static string Read(string instanceId)
    {
        IntPtr h = CreateFileW(MakePath(instanceId), 0x80000000u | 0x40000000u, 3, IntPtr.Zero, 3, FILE_FLAG_OVERLAPPED, IntPtr.Zero);
        if (h == IntPtr.Zero || h.ToInt64() == -1) return null;
        try
        {
            var req = new byte[65];
            req[0] = 0x11; req[1] = 0xF9;
            for (int i = 2; i < 65; i++) req[i] = 0xFF;
            if (!Io(h, req, true, 65, 400)) return null;
            for (int round = 0; round < 4; round++)
            {
                var reply = new byte[65];
                if (!Io(h, reply, false, 65, 800)) return null;
                if (!(reply[0] == 0x11 || reply[0] == 0x12)) continue;
                if (reply[1] != 0xF9) continue;
                int v0 = reply[2] ^ 0xFF, v1 = reply[3] ^ 0xFF;
                int vendor = v0 | (v1 << 8);
                int level = reply[11] ^ 0xFF, charge = reply[12] ^ 0xFF;
                if (vendor != 0x3837 && vendor != 0x5253 && vendor != 0x41E4) return null;
                if (level > 100) return null;
                if (level == 0) return "asleep";
                return level + "|" + (charge != 0);
            }
            return null;
        }
        finally { CloseHandle(h); }
    }
}
'@

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public class MchoseOv
{
    [StructLayout(LayoutKind.Sequential)]
    public struct HIDD_ATTRIBUTES { public int Size; public ushort VendorID; public ushort ProductID; public ushort VersionNumber; }

    [StructLayout(LayoutKind.Sequential)]
    public struct OVERLAPPED { public IntPtr Internal; public IntPtr InternalHigh; public uint Offset; public uint OffsetHigh; public IntPtr hEvent; }

    [StructLayout(LayoutKind.Sequential)]
    public struct HIDP_CAPS
    {
        public ushort Usage, UsagePage, InputReportByteLength, OutputReportByteLength, FeatureReportByteLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 17)] public ushort[] Reserved;
        public ushort NumberLinkCollectionNodes, NumberInputButtonCaps, NumberInputValueCaps, NumberInputDataIndices,
            NumberOutputButtonCaps, NumberOutputValueCaps, NumberOutputDataIndices,
            NumberFeatureButtonCaps, NumberFeatureValueCaps, NumberFeatureDataIndices;
    }

    [DllImport("hid.dll", SetLastError = true)] public static extern bool HidD_GetAttributes(IntPtr h, ref HIDD_ATTRIBUTES a);
    [DllImport("hid.dll")] public static extern bool HidD_GetPreparsedData(IntPtr h, ref IntPtr pp);
    [DllImport("hid.dll")] public static extern bool HidD_FreePreparsedData(IntPtr pp);
    [DllImport("hid.dll")] public static extern int HidP_GetCaps(IntPtr pp, ref HIDP_CAPS caps);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr CreateEventW(IntPtr sec, bool manual, bool initial, IntPtr name);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool DeviceIoControl(IntPtr h, uint code, IntPtr inBuf, int inSize, IntPtr outBuf, int outSize, IntPtr bytes, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetOverlappedResult(IntPtr h, IntPtr ov, out int transferred, bool wait);
    [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CancelIoEx(IntPtr h, IntPtr ov);

    const string GuidStr = "{4d1e55b2-f16f-11cf-88cb-001111000030}";
    const uint IOCTL_HID_GET_FEATURE = 0x000B0191;
    const uint IOCTL_HID_SET_FEATURE = 0x000B0192;
    const uint FILE_FLAG_OVERLAPPED = 0x40000000;
    const int ERROR_IO_PENDING = 997;

    public static string MakePath(string instanceId) { return "\\\\?\\" + instanceId.Replace('\\', '#') + "#" + GuidStr; }

    static bool Control(IntPtr h, uint code, byte[] buf, bool readBack, int timeoutMs)
    {
        IntPtr mem = IntPtr.Zero, ov = IntPtr.Zero, ev = IntPtr.Zero;
        try
        {
            mem = Marshal.AllocHGlobal(buf.Length);
            Marshal.Copy(buf, 0, mem, buf.Length);
            ev = CreateEventW(IntPtr.Zero, true, false, IntPtr.Zero);
            ov = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(OVERLAPPED)));
            var o = new OVERLAPPED(); o.hEvent = ev;
            Marshal.StructureToPtr(o, ov, false);
            bool ok = DeviceIoControl(h, code, mem, buf.Length, mem, buf.Length, IntPtr.Zero, ov);
            if (!ok)
            {
                int err = Marshal.GetLastWin32Error();
                if (err != ERROR_IO_PENDING)
                {
                    CancelIoEx(h, ov);
                    return false;
                }
                if (WaitForSingleObject(ev, (uint)timeoutMs) != 0)
                {
                    CancelIoEx(h, ov);
                    WaitForSingleObject(ev, 1000);
                    return false;
                }
            }
            int trans;
            if (!GetOverlappedResult(h, ov, out trans, true)) return false;
            if (readBack) Marshal.Copy(mem, buf, 0, buf.Length);
            return true;
        }
        catch { return false; }
        finally
        {
            if (mem != IntPtr.Zero) Marshal.FreeHGlobal(mem);
            if (ov != IntPtr.Zero) Marshal.FreeHGlobal(ov);
            if (ev != IntPtr.Zero) CloseHandle(ev);
        }
    }

    public static string Read(string instanceId)
    {
        IntPtr h = CreateFileW(MakePath(instanceId), 0x80000000u | 0x40000000u, 3, IntPtr.Zero, 3, FILE_FLAG_OVERLAPPED, IntPtr.Zero);
        if (h == IntPtr.Zero || h.ToInt64() == -1) return null;
        try
        {
            var at = new HIDD_ATTRIBUTES(); at.Size = Marshal.SizeOf(at);
            if (!HidD_GetAttributes(h, ref at)) return null;
            if (at.VendorID != 0x3837) return null;
            int featLen = 0;
            IntPtr pp = IntPtr.Zero;
            if (HidD_GetPreparsedData(h, ref pp))
            {
                var caps = new HIDP_CAPS(); caps.Reserved = new ushort[17];
                HidP_GetCaps(pp, ref caps);
                featLen = caps.FeatureReportByteLength;
                HidD_FreePreparsedData(pp);
            }
            int len = featLen > 1 ? featLen : 65;
            foreach (byte rid in new byte[] { 0x11, 0x12 })
            {
                for (int a = 0; a < 4; a++)
                {
                    var req = new byte[len];
                    req[0] = rid; req[1] = 0xF9;
                    int fillTo = rid == 0x11 ? Math.Min(21, len) : len;
                    for (int i = 2; i < fillTo; i++) req[i] = 0xFF;
                    if (!Control(h, IOCTL_HID_SET_FEATURE, req, false, 500)) break;
                    System.Threading.Thread.Sleep(120);
                    var reply = new byte[len];
                    reply[0] = rid;
                    if (!Control(h, IOCTL_HID_GET_FEATURE, reply, true, 500)) continue;
                    if (!(reply[0] == 0x11 || reply[0] == 0x12) || reply[1] != 0xF9) continue;
                    int v0 = reply[2] ^ 0xFF, v1 = reply[3] ^ 0xFF;
                    int vendor = v0 | (v1 << 8);
                    int b9 = reply[11] ^ 0xFF, b10 = reply[12] ^ 0xFF;
                    if (vendor != 0x3837 && vendor != 0x5253 && vendor != 0x41E4) continue;
                    if (b9 > 100) continue;
                    if (b9 == 0) return "asleep";
                    return b9 + "|" + ((vendor == 0x41E4) ? (b10 == 1) : (b10 != 0));
                }
            }
            return null;
        }
        finally { CloseHandle(h); }
    }
}
'@

Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

public static class LofreeNative
{
    [StructLayout(LayoutKind.Sequential)] public class OVERLAPPED { public IntPtr L, H; public uint P, O; public IntPtr E; }
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern IntPtr CreateFileW(string n,uint a,uint s,IntPtr sec,uint d,uint f,IntPtr t);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool WriteFile(IntPtr h,byte[] b,int n,out int written,OVERLAPPED o);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool ReadFile(IntPtr h,byte[] b,int n,out int read,OVERLAPPED o);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] static extern IntPtr CreateEventW(IntPtr s,bool m,bool i,string n);
    [DllImport("kernel32.dll", SetLastError=true)] static extern uint WaitForSingleObject(IntPtr h,uint ms);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetOverlappedResult(IntPtr h,OVERLAPPED o,out int n,bool wait);
    [DllImport("kernel32.dll", SetLastError=true)] static extern bool CancelIoEx(IntPtr h,OVERLAPPED o);
    [DllImport("hid.dll")] static extern bool HidD_FlushQueue(IntPtr h);
    static IntPtr NewEvent() { return CreateEventW(IntPtr.Zero,true,false,null); }
    static bool WaitIo(IntPtr h, IntPtr ev, OVERLAPPED ov, int ms, out int count)
    {
        count=0;
        if (WaitForSingleObject(ev,(uint)Math.Max(0,ms))!=0) { CancelIoEx(h,ov); return false; }
        return GetOverlappedResult(h,ov,out count,false);
    }
    public static string ReadBattery(string id, int timeoutMs)
    {
        if (String.IsNullOrEmpty(id)) return "offline";
        string path="\\\\?\\"+id.Replace('\\','#')+"#{4d1e55b2-f16f-11cf-88cb-001111000030}";
        IntPtr h=CreateFileW(path,0xC0000000u,3,IntPtr.Zero,3,0x40000000u,IntPtr.Zero);
        if (h==IntPtr.Zero || h.ToInt64()==-1) return "offline";
        IntPtr we=NewEvent(), re=NewEvent();
        try
        {
            HidD_FlushQueue(h);
            var req=new byte[64]; req[0]=4; req[3]=0x1A; req[4]=6;
            var wov=new OVERLAPPED{E=we}; int written;
            bool ws=WriteFile(h,req,req.Length,out written,wov);
            int werr=ws?0:Marshal.GetLastWin32Error();
            if (!ws && (werr!=997 || !WaitIo(h,we,wov,1000,out written))) return "offline";
            var sw=Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds<timeoutMs)
            {
                var data=new byte[64]; var rov=new OVERLAPPED{E=re}; int got;
                bool rs=ReadFile(h,data,data.Length,out got,rov);
                int err=rs?0:Marshal.GetLastWin32Error();
                if (!rs && err!=997) return "offline";
                int left=(int)Math.Max(1,timeoutMs-sw.ElapsedMilliseconds);
                if (!rs && !WaitIo(h,re,rov,left,out got)) return "offline";
                if (got<10 || data[0]!=4) continue;
                if (data[3]==0xFF && data[4]==6) return "sleep";
                if (data[3]==0x1A && data[4]==6 && data[8]<=100) return data[8]+"|"+(data[9]!=0?1:0);
            }
            return "offline";
        }
        catch { return "offline"; }
        finally { CancelIoEx(h,null); CloseHandle(h); CloseHandle(we); CloseHandle(re); }
    }
}
'@

$script:CacheFile = (Join-Path $PSScriptRoot 'last.json')
$script:LastGood = $null
if (Test-Path $script:CacheFile) {
    try {
        $c = Get-Content $script:CacheFile -Raw | ConvertFrom-Json
        $script:LastGood = [pscustomobject]@{ Level = [int]$c.Level; Charging = [bool]$c.Charging; At = [datetime]$c.At }
    } catch { }
}

function Get-MouseInstance {
    $d = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like 'HID\VID_3837&PID_*&MI_02&COL02*' } | Select-Object -First 1
    if ($d) { return $d.InstanceId }
    return $null
}

function Get-StatusText {
    $inst = Get-MouseInstance
    if (-not $inst) { return '鼠标未连接' }
    $r = $null
    for ($i = 0; $i -lt 3; $i++) {
        try { $r = [OutRead]::Read($inst) } catch { $r = $null }
        if ($r -and $r -ne 'asleep') { break }
        if (-not $r) { try { $r = [MchoseOv]::Read($inst) } catch { } }
        if ($r -and $r -ne 'asleep') { break }
        Start-Sleep -Milliseconds 120
    }
    if ($r -and $r -ne 'asleep') {
        $parts = $r.Split('|')
        $script:LastGood = [pscustomobject]@{ Level = [int]$parts[0]; Charging = ($parts[1] -eq 'True'); At = Get-Date }
        try { @{ Level = $script:LastGood.Level; Charging = $script:LastGood.Charging; At = $script:LastGood.At.ToString('o') } | ConvertTo-Json -Compress | Set-Content $script:CacheFile -Encoding UTF8 } catch { }
        return ('鼠标 ' + $parts[0] + '%' + $(if ($parts[1] -eq 'True') { ' 充电中' } else { '' }))
    }
    if ($r -eq 'asleep') { return '鼠标 休眠' }
    if ($script:LastGood -and ((Get-Date) - $script:LastGood.At).TotalHours -lt 6) {
        return ('鼠标 ' + $script:LastGood.Level + '%' + $(if ($script:LastGood.Charging) { ' 充电中' } else { '' }))
    }
    return '鼠标 待机'
}

$script:KbdNext = [datetime]::MinValue
$script:KbdText = '键盘 读取中'

function Get-KeyboardStatusText {
    if ((Get-Date) -lt $script:KbdNext) {
        return $script:KbdText
    }
    $script:KbdNext = (Get-Date).AddSeconds(15)

    $a = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like 'HID\VID_388D&PID_0025&MI_01&COL04*' } |
        Select-Object -First 1
    if ($a) {
        $r = $null
        try { $r = [LofreeNative]::ReadBattery($a.InstanceId, 2200) } catch { }
        if ($r -match '^\d+\|') {
            $parts = $r.Split('|')
            $script:KbdText = '键盘 ' + $parts[0] + '%' + $(if ($parts[1] -eq '1') { ' 充电中' } else { '' })
        } elseif ($r -ne 'sleep' -or -not $script:KbdText) {
            $script:KbdText = '键盘 未连接'
        }
    } else {
        $script:KbdText = '键盘 未连接'
    }
    return $script:KbdText
}

$script:HsNext = [datetime]::MinValue
$script:HsText = '耳机 检测中'

function Get-HeadsetStatusText {
    if ((Get-Date) -lt $script:HsNext) {
        return $script:HsText
    }
    $script:HsNext = (Get-Date).AddSeconds(10)
    # 西伯利亚 K02BS（2.4G 接收器 VID_10D6&PID_4801）没有向 Windows 暴露电池，
    # 无法读到百分比；耳机关机后接收器仍在，音频端点不会消失，
    # 所以这里只能反映 2.4G 接收器是否插在电脑上
    $a = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.Class -eq 'AudioEndpoint' -and $_.FriendlyName -match 'K02BS' } |
        Select-Object -First 1
    if ($a) { $script:HsText = '耳机 接收器已插' } else { $script:HsText = '耳机 接收器未插' }
    return $script:HsText
}

if ($NoGui) {
    $inst = Get-MouseInstance
    if (-not $inst) { Write-Output 'no-device'; exit 0 }
    1..$Loops | ForEach-Object {
        $raw = $null
        try { $raw = [OutRead]::Read($inst) } catch { $raw = 'err' }
        if (-not $raw) { try { $raw = [MchoseOv]::Read($inst) } catch { } }
        Write-Output ("$($_): " + $raw)
        Start-Sleep -Milliseconds 220
    }
    exit 0
}

[System.Windows.Forms.Application]::EnableVisualStyles()
# 界面消息处理中的异常不再让进程崩溃，而是记录到 ui-error.log
try {
    [System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException)
    [void][System.Windows.Forms.Application]::add_ThreadException({
        param($s, $e)
        try { [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot 'ui-error.log'), ((Get-Date).ToString('HH:mm:ss') + ' ' + $e.Exception.ToString() + "`r`n-----" + "`r`n")) } catch { }
    }.GetNewClosure())
} catch { }
. (Join-Path $PSScriptRoot 'widget-cfg.ps1')
$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'
$form.ShowInTaskbar = $false
$form.TopMost = $true
$form.StartPosition = 'Manual'
$form.Text = 'BatteryBar'
$form.add_HandleCreated({ [ZTop]::Apply($form.Handle) })

$lbl = New-Object System.Windows.Forms.Label
$lbl.Dock = 'Fill'
$lbl.TextAlign = 'MiddleCenter'
$lbl.Text = '鼠标 读取中…'
$form.Controls.Add($lbl)

$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$script:C = Read-Cfg 'battery'
$script:h = Get-CfgHeight $script:C
$script:Pad = [int]([double]$script:C.fontSize * 2 + 23)
$form.Width = 200

# 右下角上下堆叠：电量在最下面，歌词在电量上方；右边缘距屏幕右边 12px，底边距 12px。
function Get-Anchor {
    $rightEdge = [int]($wa.Right - 12)
    $top = [int]($wa.Bottom - 12 - $script:h)
    return @{ Left = [int]($rightEdge - $form.Width); Top = $top }
}

# 把自身高度和宽度写给歌词组件，供上下堆叠定位；隐藏时写 0|0。
function Set-BatteryPresence {
    $v = '0|0'
    if ($script:C.visible) { $v = ([string]$script:h + '|' + [string]$form.Width) }
    try { [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot 'battery-presence.txt'), $v) } catch { }
}

function Set-Round($f, $w, $hh) { Set-CfgShape $f $w $hh (Get-CfgRadius $script:C $hh) }

# 按当前设置更新外观
function Apply-Cfg {
    $script:h = Get-CfgHeight $script:C
    $script:Pad = [int]([double]$script:C.fontSize * 2 + 23)
    $form.Opacity = [double]$script:C.opacity
    $form.TransparencyKey = [System.Drawing.Color]::Empty
    $form.BackColor = [System.Drawing.Color]::FromArgb([int]$script:C.backR, [int]$script:C.backG, [int]$script:C.backB)
    $lbl.ForeColor = [System.Drawing.Color]::FromArgb([int]$script:C.textR, [int]$script:C.textG, [int]$script:C.textB)
    $lbl.BackColor = [System.Drawing.Color]::Transparent
    $lbl.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', [single]$script:C.fontSize)
    $form.Height = $script:h
    $anc = Get-Anchor
    $form.Left = $anc.Left
    $form.Top = $anc.Top
    Set-Round $form $form.Width $script:h
    Set-BatteryPresence
    if ($script:C.visible) { $form.Show() } else { $form.Hide() }
    # WinForms 建窗后会回写 CreateParams 扩展样式，这里在 Show 之后再补一次工具窗口/不激活位，避免被台前调度收走。
    [ZTop]::Apply($form.Handle)
}
Apply-Cfg

$script:WindowTopmost = $null
function Update-WindowZOrder {
    if (-not $form.IsHandleCreated) { return }
    $occluded = [ZTop]::IsFullscreenForeground($form.Handle) -or [ZTop]::IsTaskbarOverlapping($form.Handle)
    $shouldTopmost = -not $occluded
    if ($script:WindowTopmost -eq $shouldTopmost) { return }
    $script:WindowTopmost = $shouldTopmost
    [ZTop]::SetLevel($form.Handle, $shouldTopmost)
}

$form.Refresh()
$last = 0
$lastTop = 0
$lastZ = 0
$cfgLast = 0
while ($true) {
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 100
    $now = [Environment]::TickCount
    if (($now - $cfgLast) -gt 500) {
        $cfgLast = $now
        if (Test-CfgChanged) { $script:C = Read-Cfg 'battery'; Apply-Cfg }
    }
    if (($now - $lastTop) -gt 500) {
        $lastTop = $now
        if ($script:C.visible) {
            if ([ZTop]::IsIconic($form.Handle)) {
                [ZTop]::ShowWindowAsync($form.Handle, 9) | Out-Null
            } elseif (-not [ZTop]::IsWindowVisible($form.Handle)) {
                $form.Show()
            }
        }
    }
    if (($now - $lastZ) -gt 200) {
        $lastZ = $now
        Update-WindowZOrder
    }
    if (($now - $last) -gt 2000) {
        $t = Get-StatusText
        $t = $t + '｜音响 100%｜' + (Get-KeyboardStatusText) + '｜' + (Get-HeadsetStatusText)
        $lbl.Text = $t
        $need = [System.Windows.Forms.TextRenderer]::MeasureText($t, $lbl.Font).Width + $script:Pad
        if ($need -lt 150) { $need = 150 }
        if ([math]::Abs($form.Width - $need) -gt 3) {
            $form.Width = $need
            $anc = Get-Anchor
            $form.Left = $anc.Left
            $form.Top = $anc.Top
            Set-Round $form $need $script:h
        }
        $anc = Get-Anchor
        if ([math]::Abs($form.Top - $anc.Top) -gt 1) { $form.Top = $anc.Top }
        if ([math]::Abs($form.Left - $anc.Left) -gt 1) { $form.Left = $anc.Left }
        Set-BatteryPresence
        $last = $now
    }
}
