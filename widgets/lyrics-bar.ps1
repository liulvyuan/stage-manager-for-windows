param([int]$Port = 9333, [ValidateSet('ncm','qq')][string]$Player = 'ncm')
$ErrorActionPreference = 'Continue'

# ---------- 单实例 ----------
$mutex = New-Object System.Threading.Mutex($false, ('Local\LyricsBarWidget_' + $Player))
if (-not $mutex.WaitOne(0)) { exit 0 }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Runtime.WindowsRuntime
Add-Type -AssemblyName System.Net.Http

if (-not ('LyricsWindowZ' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class LyricsWindowZ
{
    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

    [DllImport("user32.dll")]
    public static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder lpClassName, int nMaxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);

    [DllImport("user32.dll", EntryPoint="GetWindowLongPtrW")]
    public static extern IntPtr GetWindowLong(IntPtr h, int i);

    [DllImport("user32.dll", EntryPoint="SetWindowLongPtrW")]
    public static extern IntPtr SetWindowLong(IntPtr h, int i, IntPtr v);

    // 工具窗口 + 不激活：不进任务栏/Alt-Tab，也不被台前调度收为卡片。
    public static void Apply(IntPtr h)
    {
        if (h == IntPtr.Zero) return;
        long style = GetWindowLong(h, -20).ToInt64();
        style |= 0x00000080L | 0x08000000L;
        SetWindowLong(h, -20, new IntPtr(style));
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }
}
'@
}

# ---------- 读取网易云内部播放位置 ----------
Add-Type -ReferencedAssemblies System.Net.Http -TypeDefinition @'
using System;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
public static class Cdp
{
    static ClientWebSocket ws;
    static int id;
    public static string LastError = "";

    public static string PageUrl(string port)
    {
        try
        {
            using (var c = new System.Net.Http.HttpClient())
            {
                c.Timeout = TimeSpan.FromMilliseconds(2500);
                string json = c.GetStringAsync("http://127.0.0.1:" + port + "/json").Result;
                foreach (System.Text.RegularExpressions.Match m in System.Text.RegularExpressions.Regex.Matches(json, "\"webSocketDebuggerUrl\"\\s*:\\s*\"([^\"]+)\""))
                    return m.Groups[1].Value.Replace("\\/", "/");
            }
        }
        catch (Exception e) { LastError = e.Message; }
        return null;
    }

    public static bool Connect(string url)
    {
        Close();
        try
        {
            ws = new ClientWebSocket();
            ws.ConnectAsync(new Uri(url), CancellationToken.None).Wait(4000);
            return ws.State == WebSocketState.Open;
        }
        catch (Exception e) { LastError = e.Message; Close(); return false; }
    }

    public static void Close()
    {
        try { if (ws != null) ws.Dispose(); } catch { }
        ws = null;
    }

    static string Js(string s)
    {
        return "\"" + s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", "\\r").Replace("\n", "\\n").Replace("\t", "\\t") + "\"";
    }

    public static string Eval(string expr)
    {
        if (ws == null || ws.State != WebSocketState.Open) throw new Exception("closed");
        id++;
        string msg = "{\"id\":" + id + ",\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":" + Js(expr) + ",\"returnByValue\":true}}";
        byte[] b = Encoding.UTF8.GetBytes(msg);
        Task t = ws.SendAsync(new ArraySegment<byte>(b), WebSocketMessageType.Text, true, CancellationToken.None);
        if (!t.Wait(3000)) throw new Exception("send timeout");
        StringBuilder sb = new StringBuilder();
        byte[] buf = new byte[65536];
        while (true)
        {
            Task<WebSocketReceiveResult> r = ws.ReceiveAsync(new ArraySegment<byte>(buf), CancellationToken.None);
            if (!r.Wait(4000)) throw new Exception("recv timeout");
            sb.Append(Encoding.UTF8.GetString(buf, 0, r.Result.Count));
            if (!r.Result.EndOfMessage) continue;
            string text = sb.ToString();
            // 跳过 CDP 主动推送的事件，只取本次求值对应的响应
            if (!System.Text.RegularExpressions.Regex.IsMatch(text, "\"id\"\\s*:\\s*" + id + "(\\D|$)")) { sb.Clear(); continue; }
            return text;
        }
    }
}
'@

$script:JsState = @'
(() => {
  let best = null, bw = 0;
  for (const s of document.querySelectorAll('.slider-default')) {
    const i = s.querySelector('input');
    if (!i) continue;
    const w = s.getBoundingClientRect().width;
    if (w > bw) { bw = w; best = i; }
  }
  const b = Array.from(document.querySelectorAll('button')).find(x => x.title === '播放' || x.title === '暂停');
  return JSON.stringify({ v: best ? Number(best.value) : -1, playing: b ? b.title === '暂停' : false });
})()
'@

# 读取播放栏里记录的当前歌曲（编号、歌名、歌手）
$script:JsTrack = @'
(() => {
  let best = null, bw = 0;
  for (const s of document.querySelectorAll('.slider-default')) {
    const i = s.querySelector('input');
    if (!i) continue;
    const w = s.getBoundingClientRect().width;
    if (w > bw) { bw = w; best = i; }
  }
  if (!best) return 'null';
  const fk = Object.keys(best).find(k => k.indexOf('__reactInternalInstance$') === 0);
  if (!fk) return 'null';
  let f = best[fk];
  for (let i = 0; i < 80 && f; i++, f = f.return) {
    const p = f.memoizedProps;
    if (p && p.curTrack && p.curTrack.id) {
      const t = p.curTrack;
      const ar = Array.isArray(t.ar) ? t.ar : (Array.isArray(t.artists) ? t.artists : []);
      return JSON.stringify({ id: t.id, name: t.name || '', ar: ar.map(x => x.name).join('/') });
    }
  }
  return 'null';
})()
'@

# ---------- 读取歌名和歌手（系统媒体通道） ----------
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]

function Await($op, [Type]$t) {
    $m = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
    $task = $m.MakeGenericMethod($t).Invoke($null, @($op))
    if (-not $task.Wait(2500)) { throw 'timeout' }
    return $task.Result
}

function Get-Song {
    try {
        $mgr = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
        foreach ($s in $mgr.GetSessions()) {
            if ($s.SourceAppUserModelId -notlike '*cloudmusic*') { continue }
            $p = Await ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
            if ($p.Title) { return ([string]$p.Title + '|' + [string]$p.Artist) }
        }
    } catch { }
    return $null
}

# ---------- 歌词获取 ----------
$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromSeconds(8)
$http.DefaultRequestHeaders.Referrer = New-Object System.Uri('https://music.163.com/')
$http.DefaultRequestHeaders.Add('Cookie', 'os=pc; appver=2.9.7')

$httpQq = New-Object System.Net.Http.HttpClient
$httpQq.Timeout = [TimeSpan]::FromSeconds(8)
$httpQq.DefaultRequestHeaders.Referrer = New-Object System.Uri('https://y.qq.com/')

$script:Lyrics = $null        # 排序后的 (时间, 文本)
$script:LyricsKey = ''
$script:Fetch = $null         # 当前进行中的网络请求
# 0 无 1 网易云按编号 2 备用来源精确匹配 3 备用来源搜索 4 QQ音乐搜索 5 QQ音乐按编号 6 网易云按歌名搜索
$script:FetchStage = 0
$script:FetchFailKey = @{}    # 已确认取不到歌词的歌曲，不再重复请求
$script:FetchName = ''
$script:FetchArtist = ''
$script:FetchId = ''

function Start-LyricsFetch([string]$id, [string]$name, [string]$artist) {
    if ($script:FetchFailKey.ContainsKey($script:TrackKey)) { return }
    $script:FetchName = $name
    $script:FetchArtist = $artist
    $script:FetchId = ''
    if ($Player -eq 'qq') { Start-QqSearch; return }
    if ($id -match '^\d+$') {
        $script:Fetch = $http.GetStringAsync('https://music.163.com/api/song/lyric?id=' + $id + '&lv=1&kv=1&tv=-1')
        $script:FetchStage = 1
    } else {
        Start-FallbackFetch
    }
}

function Start-QqSearch {
    $script:Fetch = $httpQq.GetStringAsync('https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=' + [Uri]::EscapeDataString(($script:FetchName + ' ' + $script:FetchArtist).Trim()) + '&format=json&is_xml=0')
    $script:FetchStage = 4
}

# 当前来源没有歌词时，换下一个来源
function Start-FallbackFetch {
    $n = [Uri]::EscapeDataString($script:FetchName)
    $a = [Uri]::EscapeDataString($script:FetchArtist)
    if ($script:FetchStage -eq 4) {
        $script:Fetch = $httpQq.GetStringAsync('https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=' + $script:FetchId + '&format=json&nobase64=1&g_tk=5381&inCharset=utf8&outCharset=utf-8')
        $script:FetchStage = 5
    } elseif ($script:FetchStage -eq 6) {
        $script:Fetch = $http.GetStringAsync('https://lrclib.net/api/get?track_name=' + $n + '&artist_name=' + $a)
        $script:FetchStage = 2
    } elseif ($script:FetchStage -eq 2) {
        $script:Fetch = $http.GetStringAsync('https://lrclib.net/api/search?track_name=' + $n + '&artist_name=' + $a)
        $script:FetchStage = 3
    } else {
        # 普通启动网易云拿不到内部歌曲编号时，先按歌名和歌手补查编号
        $script:Fetch = $http.GetStringAsync('https://music.163.com/api/search/get?s=' + [Uri]::EscapeDataString(($script:FetchName + ' ' + $script:FetchArtist).Trim()) + '&type=1&limit=10')
        $script:FetchStage = 6
    }
}

function ConvertFrom-Lrc([string]$lrc) {
    $list = New-Object System.Collections.ArrayList
    if (-not $lrc) { return $list }
    $off = 0.0
    $om = [regex]::Match($lrc, '\[offset:\s*(-?\d+)\s*\]')
    if ($om.Success) { $off = [double]$om.Groups[1].Value / 1000.0 }
    foreach ($line in ($lrc -split "`n")) {
        # 一行里可能带多个时间标记，全部展开
        $tags = [regex]::Matches($line, '\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]')
        if ($tags.Count -eq 0) { continue }
        $text = $line.Substring($tags[$tags.Count - 1].Index + $tags[$tags.Count - 1].Length).Trim()
        if (-not $text) { continue }
        if ($text -match '^(作词|作曲|编曲|制作人|词|曲|监唱|和声|吉他|贝斯|鼓|键盘|录音|混音|母带)\s*[:：]') { continue }
        foreach ($m in $tags) {
            $frac = $m.Groups[3].Value
            $ms = 0
            if ($frac.Length -eq 1) { $ms = [int]$frac * 100 } elseif ($frac.Length -ge 2) { $ms = [int]$frac.Substring(0, 2) }
            $t = [int]$m.Groups[1].Value * 60 + [int]$m.Groups[2].Value + $ms / 1000.0 + $off
            [void]$list.Add([pscustomobject]@{ T = $t; X = $text })
        }
    }
    return @($list | Sort-Object T)
}

function Step-LyricsFetch {
    if ($script:FetchStage -eq 0) { return }
    if (-not $script:Fetch.IsCompleted) { return }
    $task = $script:Fetch
    $script:Fetch = $null
    try {
        if ($task.IsFaulted) { throw 'request failed' }
        $body = $task.Result
        $main = @()
        switch ($script:FetchStage) {
            1 {
                $j = $body | ConvertFrom-Json
                $lrcText = ''
                if ($j.lrc) { $lrcText = [string]$j.lrc.lyric }
                $main = ConvertFrom-Lrc $lrcText
            }
            2 {
                $j = $body | ConvertFrom-Json
                $main = ConvertFrom-Lrc ([string]$j.syncedLyrics)
            }
            3 {
                $j = @($body | ConvertFrom-Json)
                $pick = $null
                foreach ($x in $j) { if ($x.syncedLyrics) { $pick = $x; break } }
                if (-not $pick) { throw 'not found' }
                $main = ConvertFrom-Lrc ([string]$pick.syncedLyrics)
            }
            4 {
                # QQ 音乐搜索：优先歌名完全一致且歌手相符的条目
                $j = $body | ConvertFrom-Json
                $items = @($j.data.song.itemlist)
                if ($items.Count -eq 0) { throw 'not found' }
                $want = ([string]$script:FetchName -replace '\s', '').ToLower()
                $pick = $null
                $alt = $null
                foreach ($it in $items) {
                    $nm = ([string]$it.name -replace '\s', '').ToLower()
                    if (-not $alt) { $alt = $it }
                    if ($nm -eq $want) {
                        if (-not $pick) { $pick = $it }
                        if ($script:FetchArtist -and ([string]$it.singer -like ('*' + $script:FetchArtist + '*'))) { $pick = $it; break }
                    }
                }
                if (-not $pick) { $pick = $alt }
                $script:FetchId = [string]$pick.mid
                Start-FallbackFetch
                return
            }
            5 {
                $j = $body | ConvertFrom-Json
                $main = ConvertFrom-Lrc ([string]$j.lyric)
            }
            6 {
                $j = $body | ConvertFrom-Json
                $songs = @($j.result.songs)
                if ($songs.Count -eq 0) { throw 'not found' }
                $want = ([string]$script:FetchName -replace '\s', '').ToLower()
                $pick = $null
                foreach ($song in $songs) {
                    $nm = ([string]$song.name -replace '\s', '').ToLower()
                    $ars = @($song.artists | ForEach-Object { [string]$_.name }) -join '/'
                    if ($nm -eq $want -and (-not $script:FetchArtist -or $ars -like ('*' + $script:FetchArtist + '*'))) { $pick = $song; break }
                    if (-not $pick -and $nm -eq $want) { $pick = $song }
                }
                if (-not $pick) { $pick = $songs[0] }
                $script:FetchId = [string]$pick.id
                $script:Fetch = $http.GetStringAsync('https://music.163.com/api/song/lyric?id=' + $script:FetchId + '&lv=1&kv=1&tv=-1')
                $script:FetchStage = 1
                return
            }
        }
        if ($main.Count -eq 0) { throw 'no lyric' }
        $script:Lyrics = $main
        $script:LyricsKey = $script:TrackKey
    } catch {
        if ($script:FetchStage -eq 4) { $script:FetchStage = 1 }
        if ($script:FetchStage -ne 3) { Start-FallbackFetch; return }
        $script:FetchFailKey[$script:TrackKey] = 1
        try { [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot ('debug-' + $Player + '.txt')), ('阶段 ' + $script:FetchStage + ' | ' + $_.Exception.Message), [System.Text.Encoding]::UTF8) } catch { }
    }
    $script:FetchStage = 0
}

function Get-Line([double]$pos) {
    if (-not $script:Lyrics -or $script:Lyrics.Count -eq 0) { return $null }
    if ($pos -lt $script:Lyrics[0].T) { return '' }
    $lo = 0; $hi = $script:Lyrics.Count - 1; $ans = 0
    while ($lo -le $hi) {
        $mid = [int](($lo + $hi) / 2)
        if ($script:Lyrics[$mid].T -le $pos) { $ans = $mid; $lo = $mid + 1 } else { $hi = $mid - 1 }
    }
    return $script:Lyrics[$ans].X
}

function Get-Pair([double]$pos) {
    if (-not $script:Lyrics -or $script:Lyrics.Count -eq 0) { return $null }
    $p = $pos + 0.5
    if ($p -lt $script:Lyrics[0].T) { return $null }
    $lo = 0; $hi = $script:Lyrics.Count - 1; $ans = 0
    while ($lo -le $hi) {
        $mid = [int](($lo + $hi) / 2)
        if ($script:Lyrics[$mid].T -le $p) { $ans = $mid; $lo = $mid + 1 } else { $hi = $mid - 1 }
    }
    # 每两句构成一组，进入第三句时才一次性换成后面两句
    $start = [int]([Math]::Floor($ans / 2) * 2)
    $a = [string]$script:Lyrics[$start].X
    $b = ''
    if ($start + 1 -lt $script:Lyrics.Count) { $b = [string]$script:Lyrics[$start + 1].X }
    return @{ A = $a; B = $b }
}

# ---------- 界面（与电量组件相同的样式） ----------
[System.Windows.Forms.Application]::EnableVisualStyles()
# 界面消息处理中的异常不再让进程崩溃，而是记录到 ui-error.log
try {
    [System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException)
    [void][System.Windows.Forms.Application]::add_ThreadException({
        param($s, $e)
        try { [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot 'ui-error.log'), ((Get-Date).ToString('HH:mm:ss') + ' ' + $e.Exception.Message + "`r`n")) } catch { }
    }.GetNewClosure())
} catch { }
. (Join-Path $PSScriptRoot 'widget-cfg.ps1')
$script:CfgKey = 'lyrics'
if ($Player -eq 'qq') { $script:CfgKey = 'lyricsqq' }

$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'
$form.ShowInTaskbar = $false
$form.TopMost = $true
$form.StartPosition = 'Manual'
$form.Text = 'LyricsBar-' + $Player
$form.add_HandleCreated({ [LyricsWindowZ]::Apply($form.Handle) })

$pairPanel = New-Object System.Windows.Forms.TableLayoutPanel
$pairPanel.Dock = 'Fill'
$pairPanel.RowCount = 1
$pairPanel.ColumnCount = 1
$pairPanel.Padding = '0'
$pairPanel.Margin = '0'
[void]$pairPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
$lbl = New-Object System.Windows.Forms.Label
$lbl2 = New-Object System.Windows.Forms.Label
foreach($l in @($lbl,$lbl2)) {
    $l.Dock = 'Fill'
    $l.TextAlign = 'MiddleCenter'
    $l.AutoEllipsis = $true
    $l.Margin = '0'
    $l.Text = ''
}
[void]$pairPanel.Controls.Add($lbl, 0, 0)
$form.Controls.Add($pairPanel)

$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$maxW = [int]($wa.Width * 0.8)
$script:CurW = 0
$script:C = Read-Cfg $script:CfgKey
$script:h = Get-LyricHeight $script:C

function Set-Round($f, $w, $hh) { Set-CfgShape $f $w $hh (Get-CfgRadius $script:C $hh) }
function Get-LyricHeight($c) { return Get-CfgHeight $c }

# 每条组件把自己的高度写入记录文件，上下位置按"电量、网易云歌词、QQ音乐歌词"的顺序依次向上叠放
$script:PresPath = (Join-Path $PSScriptRoot ('presence-' + $Player + '.txt'))
$script:Present = $false
$script:OtherPath = (Join-Path $PSScriptRoot 'presence-ncm.txt')
if ($Player -eq 'ncm') { $script:OtherPath = (Join-Path $PSScriptRoot 'presence-qq.txt') }
$script:OtherStamp = ''

$script:OrderPath = (Join-Path $PSScriptRoot ('order-' + $Player + '.txt'))
$script:PlayOrder = [long]0
$script:WasPlaying = $false
$script:OrderInitialized = $false

function Read-OtherPresence {
    $proc = 'QQMusic'
    if ($Player -eq 'qq') { $proc = 'cloudmusic' }
    if (-not (Get-Process -Name $proc -ErrorAction SilentlyContinue)) { return $null }
    try {
        $v = [System.IO.File]::ReadAllText($script:OtherPath).Trim().Split('|')
        if ($v.Count -lt 3) { return $null }
        $h = [int]$v[0]; $w = [int]$v[1]; $o = [long]$v[2]
        if ($h -le 0 -or $w -le 0) { return $null }
        return @{ H = $h; W = $w; Order = $o }
    } catch { return $null }
}

# 读取电量组件的高度和宽度；读不到时按电量配置高度回退。
function Read-BatteryPresence {
    try {
        $v = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'battery-presence.txt')).Trim().Split('|')
        if ($v.Count -ge 2) {
            $bh = [int]$v[0]; $bw = [int]$v[1]
            if ($bh -gt 0) { return @{ H = $bh; W = $bw } }
        }
    } catch { }
    $bc = Read-Cfg 'battery'
    return @{ H = (Get-CfgHeight $bc); W = 0 }
}

function Set-Presence([bool]$on) {
    $v = '0|0|0'
    if ($on -and $script:C.visible) {
        $v = ([string]$script:h + '|' + [string]$form.Width + '|' + [string]$script:PlayOrder)
    }
    try {
        $cur = ''
        try { $cur = [System.IO.File]::ReadAllText($script:PresPath).Trim() } catch { }
        if ($cur -ne $v) { [System.IO.File]::WriteAllText($script:PresPath, $v) }
    } catch { }
}

function Update-PlayOrder {
    $playing = [bool]$script:Playing
    if ($playing -and $script:TrackKey) {
        $existingKey = ''; $existingOrder = [long]0
        try {
            $v = [System.IO.File]::ReadAllText($script:OrderPath).Trim() -split "\r?\n"
            if ($v.Count -eq 2) { $existingKey = $v[0]; $existingOrder = [long]$v[1] }
        } catch { }
        $needNew = ($existingKey -ne $script:TrackKey)
        if ($script:OrderInitialized -and -not $script:WasPlaying) { $needNew = $true }
        if ($needNew) {
            $script:PlayOrder = [DateTime]::UtcNow.Ticks
            try { [System.IO.File]::WriteAllText($script:OrderPath, ($script:TrackKey + "`n" + [string]$script:PlayOrder)) } catch { }
        } else {
            $script:PlayOrder = $existingOrder
        }
        $script:OrderInitialized = $true
    }
    if (-not $playing) { $script:OrderInitialized = $true }
    $script:WasPlaying = $playing
}

# 两句歌词的淡出覆盖层，组件本身固定尺寸，不会因换句跳动
$fade = New-Object System.Windows.Forms.Form
$fade.FormBorderStyle = 'None'
$fade.ShowInTaskbar = $false
$fade.TopMost = $true
$fade.StartPosition = 'Manual'
$fade.BackColor = $form.BackColor
$fade.Opacity = 0
$fade.add_HandleCreated({ [LyricsWindowZ]::Apply($fade.Handle) })
$fadePanel = New-Object System.Windows.Forms.TableLayoutPanel
$fadePanel.Dock = 'Fill'
$fadePanel.RowCount = 1
$fadePanel.ColumnCount = 1
$fadePanel.Padding = '0'
$fadePanel.Margin = '0'
[void]$fadePanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
$fadeLbl = New-Object System.Windows.Forms.Label
$fadeLbl2 = New-Object System.Windows.Forms.Label
foreach($l in @($fadeLbl,$fadeLbl2)) {
    $l.Dock = 'Fill'
    $l.TextAlign = 'MiddleCenter'
    $l.AutoEllipsis = $true
    $l.Margin = '0'
}
[void]$fadePanel.Controls.Add($fadeLbl, 0, 0)
$fade.Controls.Add($fadePanel)
$script:FadeUntil = 0.0

function Set-Layout {
    # 每一组两句都重新调整栏宽，栏宽与当前文字宽保持黄金比例
    $script:h = Get-LyricHeight $script:C
    $texts = @($lbl.Text)
    $textW = 0
    foreach($tx in $texts) {
        if ($tx) {
            $w = [System.Windows.Forms.TextRenderer]::MeasureText($tx, $lbl.Font).Width
            if ($w -gt $textW) { $textW = $w }
        }
    }
    $need = [int][Math]::Ceiling($textW * 1.618)
    if ($need -lt 200) { $need = 200 }
    if ($need -gt $maxW) { $need = $maxW }
    $form.Width = $need
    $form.Height = $script:h
    $other = Read-OtherPresence
    $bat = Read-BatteryPresence
    $gap = [int]$script:C.gap + 12
    $rightEdge = [int]($wa.Right - 12)
    $batTop = [int]($wa.Bottom - 12 - $bat.H)
    $form.Top = $batTop - 8 - $script:h
    if ($other) {
        # 两组歌词作为整体靠右堆叠，先开始播放的在左，后开始的在右
        $total = $need + [int]$other.W + $gap
        $left = $rightEdge - $total
        $ownOrder = $script:PlayOrder
        $otherOrder = [long]$other.Order
        if ($ownOrder -le 0) { $ownOrder = [long]::MaxValue }
        if ($otherOrder -le 0) { $otherOrder = [long]::MaxValue }
        $ownLeft = $ownOrder -le $otherOrder
        if ($ownOrder -eq $otherOrder) { $ownLeft = ($Player -eq 'ncm') }
        if ($ownLeft) { $form.Left = $left } else { $form.Left = $left + [int]$other.W + $gap }
    } else {
        $form.Left = $rightEdge - $need
    }
    Set-Round $form $need $script:h
    $script:CurW = $need
    $script:LayoutTrackKey = $script:TrackKey
    $script:LayoutLyricsKey = $script:LyricsKey
}

# 按当前设置更新外观
function Apply-Cfg {
    $script:h = Get-LyricHeight $script:C
    $form.Opacity = [double]$script:C.opacity
    $form.BackColor = [System.Drawing.Color]::FromArgb([int]$script:C.backR, [int]$script:C.backG, [int]$script:C.backB)
    $script:C.fontSize = [double](Read-Cfg 'battery').fontSize
    foreach($l in @($lbl,$lbl2,$fadeLbl,$fadeLbl2)) {
        $l.ForeColor = [System.Drawing.Color]::FromArgb([int]$script:C.textR, [int]$script:C.textG, [int]$script:C.textB)
        $l.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', [single]$script:C.fontSize)
    }
    $fade.BackColor = $form.BackColor
    Set-Presence $script:Present
    Set-Layout
}
Apply-Cfg

function Set-Pair([string]$a, [string]$b) {
    $combined = $a
    if ($b) { $combined = $a + '   ' + $b }
    if ($lbl.Text -eq $combined) { return }
    if ($script:FadeUntil -gt 0) {
        $script:FadeUntil = 0
        $fade.Hide()
    }
    $fadeLbl.Text = $lbl.Text
    $fadeLbl2.Text = ''
    $fade.BackColor = $form.BackColor
    $fade.Bounds = $form.Bounds
    Set-CfgShape $fade $fade.Width $fade.Height (Get-CfgRadius $script:C $fade.Height)
    $fade.Opacity = $script:C.opacity
    $script:FadeUntil = $sw.Elapsed.TotalMilliseconds + 220
    $lbl.Text = $combined
    $lbl2.Text = ''
    Set-Layout
    if ($script:Shown) { $fade.Show(); [LyricsWindowZ]::Apply($fade.Handle) } else { $fade.Hide() }
    try { [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot ('status-' + $Player + '.txt')), ($a + ' | ' + $b), [System.Text.Encoding]::UTF8) } catch { }
}

# ---------- QQ 音乐：从系统媒体通道读取歌名和精确进度 ----------
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionPlaybackInfo, Windows.Media.Control, ContentType = WindowsRuntime]
$script:QqMgr = $null
$script:QqHave = $false
$script:QqNext = -10000
$script:QqSess = $null
$script:QqSongNext = -10000

function Invoke-QqTick($ms) {
    $iv = 200
    if (-not $script:QqHave) { $iv = 1200 }
    if (($ms - $script:QqNext) -lt $iv) { return }
    $script:QqNext = $ms
    $targetProc = 'QQMusic'
    $sessionMatch = '*QQMusic*'
    if ($Player -eq 'ncm') { $targetProc = 'cloudmusic'; $sessionMatch = '*cloudmusic*' }
    $script:ProcAlive = [bool](Get-Process -Name $targetProc -ErrorAction SilentlyContinue)
    if (-not $script:ProcAlive) { $script:QqHave = $false; $script:QqSess = $null; return }
    try {
        if (-not $script:QqMgr) {
            $script:QqMgr = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
        }
        if (-not $script:QqSess) {
            foreach ($s in $script:QqMgr.GetSessions()) {
                if ($s.SourceAppUserModelId -like $sessionMatch) { $script:QqSess = $s; $script:QqSongNext = -10000; break }
            }
        }
        $sess = $script:QqSess
        if (-not $sess) { $script:QqHave = $false; return }
        # 歌曲信息每 1.5 秒读取一次，避免媒体属性接口频繁阻塞界面
        if ($ms -ge $script:QqSongNext) {
            $script:QqSongNext = $ms + 1500
            $p = Await ($sess.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
            if ($p.Title) {
                $song = ([string]$p.Title + '|' + [string]$p.Artist)
                if ($song -ne $script:Song) {
                    $script:Song = $song
                    $script:TrackId = ''
                    $script:TrackKey = 's|' + $song
                    $script:Lyrics = $null
                    $script:LyricsKey = ''
                    $script:FetchStage = 0
                    $script:BaseVal = -1
                }
            }
        }
        $tl = $sess.GetTimelineProperties()
        $cur = $tl.Position.TotalMilliseconds / 1000.0
        $script:Playing = ([string]$sess.GetPlaybackInfo().PlaybackStatus -eq 'Playing')
        $predicted = $cur
        if ($script:BaseVal -ge 0) { $predicted = $script:BaseVal + (($ms - $script:BaseMs) / 1000.0) }
        # 小范围时间戳抖动不重置进度，只有暂停、切歌或明确拖动进度条才重新对齐
        if ($Player -eq 'ncm' -and $cur -eq 0) {
            # 网易云普通启动时系统时间轴恒为 0，按播放/暂停状态自行累计进度
            if ($script:BaseVal -lt 0) { $script:BaseVal = 0; $script:BaseMs = $ms }
            if ($script:Playing) {
                if (-not $script:NcmWasPlaying) { $script:BaseMs = $ms }
            } elseif ($script:NcmWasPlaying) {
                $script:BaseVal = $script:BaseVal + (($ms - $script:BaseMs) / 1000.0)
                $script:BaseMs = $ms
            }
            $script:NcmWasPlaying = $script:Playing
        } elseif ($script:BaseVal -lt 0 -or -not $script:Playing -or [Math]::Abs($cur - $predicted) -gt 1.5) {
            $script:BaseVal = $cur
            $script:BaseMs = $ms
        }
        $script:QqHave = $true
    } catch {
        $script:QqHave = $false
        $script:QqMgr = $null
        $script:QqSess = $null
    }
}

# ---------- 主循环 ----------
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$script:BaseVal = -1
$script:BaseMs = 0.0
$script:PrevMs = 0.0
$script:Playing = $false
$script:Song = ''
$script:TrackId = ''
$script:TrackKey = ''
$script:SongNext = -10000
$script:ProcNext = -10000
$script:ProcAlive = $true
$script:ReconnectNext = -10000
$script:Connected = $false
$script:Shown = $false
$script:DbgNext = 0
$script:CfgLast = 0

function Hide-Bar {
    $script:FadeUntil = 0
    $fade.Hide()
    if ($script:Shown) { $form.Hide(); $script:Shown = $false }
}
function Show-Bar {
    # 设置里关闭显示时不出现
    if (-not $script:C.visible) { Hide-Bar; return }
    if (-not $script:Shown) {
        $form.Show()
        [LyricsWindowZ]::Apply($form.Handle)
        $script:Shown = $true
        $script:WindowTopmost = $null
    }
}

$script:WindowTopmost = $null
function Test-FullscreenForeground {
    try {
        $hwnd = [LyricsWindowZ]::GetForegroundWindow()
        if ($hwnd -eq [IntPtr]::Zero) { return $false }
        if ($form.IsHandleCreated -and $hwnd -eq $form.Handle) { return $false }
        if ($fade.IsHandleCreated -and $hwnd -eq $fade.Handle) { return $false }
        if (-not [LyricsWindowZ]::IsWindowVisible($hwnd)) { return $false }

        $className = New-Object System.Text.StringBuilder 256
        [void][LyricsWindowZ]::GetClassName($hwnd, $className, $className.Capacity)
        if ($className.ToString() -in @('Progman', 'WorkerW', 'Shell_TrayWnd')) { return $false }

        $foreMonitor = [LyricsWindowZ]::MonitorFromWindow($hwnd, 2)
        $barMonitor = [LyricsWindowZ]::MonitorFromWindow($form.Handle, 2)
        if ($foreMonitor -ne $barMonitor) { return $false }

        $mi = New-Object LyricsWindowZ+MONITORINFO
        $mi.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf([type]([LyricsWindowZ+MONITORINFO]))
        if (-not [LyricsWindowZ]::GetMonitorInfo($foreMonitor, [ref]$mi)) { return $false }

        $r = New-Object LyricsWindowZ+RECT
        if (-not [LyricsWindowZ]::GetWindowRect($hwnd, [ref]$r)) { return $false }

        $m = $mi.rcMonitor
        $tol = 2
        return ($r.Left -le ($m.Left + $tol) -and
                $r.Top -le ($m.Top + $tol) -and
                $r.Right -ge ($m.Right - $tol) -and
                $r.Bottom -ge ($m.Bottom - $tol))
    } catch {
        return $false
    }
}

function Test-TaskbarOverlap {
    try {
        if (-not $form.IsHandleCreated -or -not [LyricsWindowZ]::IsWindowVisible($form.Handle)) { return $false }
        $tray = [LyricsWindowZ]::FindWindow('Shell_TrayWnd', $null)
        if ($tray -eq [IntPtr]::Zero -or -not [LyricsWindowZ]::IsWindowVisible($tray)) { return $false }

        $t = New-Object LyricsWindowZ+RECT
        $b = New-Object LyricsWindowZ+RECT
        if (-not [LyricsWindowZ]::GetWindowRect($tray, [ref]$t)) { return $false }
        if (-not [LyricsWindowZ]::GetWindowRect($form.Handle, [ref]$b)) { return $false }

        $overlapW = [Math]::Max(0, [Math]::Min($t.Right, $b.Right) - [Math]::Max($t.Left, $b.Left))
        $overlapH = [Math]::Max(0, [Math]::Min($t.Bottom, $b.Bottom) - [Math]::Max($t.Top, $b.Top))
        return ($overlapW -gt 0 -and $overlapH -gt 0)
    } catch {
        return $false
    }
}

function Update-WindowZOrder {
    if (-not $script:Shown) { return }
    $occluded = (Test-FullscreenForeground) -or (Test-TaskbarOverlap)
    $shouldTopmost = -not $occluded
    if ($script:WindowTopmost -eq $shouldTopmost) { return }
    $script:WindowTopmost = $shouldTopmost

    # 普通状态置于所有非置顶窗口之上；全屏应用位于前台时沉底，避免悬浮在全屏画面上。
    $insertAfter = [IntPtr](-1)
    if (-not $shouldTopmost) { $insertAfter = [IntPtr]1 }
    foreach ($w in @($form, $fade)) {
        try {
            if ($w.IsHandleCreated) {
                [void][LyricsWindowZ]::SetWindowPos($w.Handle, $insertAfter, 0, 0, 0, 0, 0x13)
            }
        } catch { }
    }
}

while ($true) {
    [System.Windows.Forms.Application]::DoEvents()
    $ms = $sw.Elapsed.TotalMilliseconds
    $pos = $null

    # 整组两句原地淡出，固定尺寸，不产生任何位置或宽度跳变
    if ($script:FadeUntil -gt 0) {
        $elapsed = 220 - ($script:FadeUntil - $ms)
        if ($elapsed -ge 220) {
            $script:FadeUntil = 0
            $fade.Hide()
        } else {
            $fade.Opacity = [Math]::Max(0, 1 - ($elapsed / 220)) * [double]$script:C.opacity
        }
    }

    # 外观设置或另一条组件的有无发生变化时，重新摆放
    if (($ms - $script:CfgLast) -gt 400) {
        $script:CfgLast = $ms
        if (Test-CfgChanged) {
            $script:C = Read-Cfg $script:CfgKey
            Apply-Cfg
        }
        $st = 'none'
        try { $st = [System.IO.File]::GetLastWriteTimeUtc($script:OtherPath).Ticks.ToString() } catch { }
        if ($st -ne $script:OtherStamp) { $script:OtherStamp = $st; Set-Layout }
    }

    if ($Player -eq 'ncm') {
        if (($ms - $script:ProcNext) -gt 2500) {
            $script:ProcNext = $ms
            $script:ProcAlive = [bool](Get-Process -Name cloudmusic -ErrorAction SilentlyContinue)
            if (-not $script:ProcAlive) {
                $script:Connected = $false
                [Cdp]::Close()
            }
        }
        $script:Present = $script:ProcAlive
        if ($script:ProcAlive) {
            if (-not $script:Connected) {
                if (($ms - $script:ReconnectNext) -lt 3000) { Start-Sleep -Milliseconds 150; continue }
                $script:ReconnectNext = $ms
                $url = [Cdp]::PageUrl([string]$Port)
                if ($url) { $script:Connected = [Cdp]::Connect($url) }
                if (-not $script:Connected) {
                    # 普通启动的网易云也能通过系统媒体通道自动显示歌词
                    Invoke-QqTick $ms
                    if ($script:QqHave) {
                        if ($script:Playing) { $pos = $script:BaseVal + (($ms - $script:BaseMs) / 1000.0) } else { $pos = $script:BaseVal }
                    }
                }
            }

            if ($script:Connected) {
                # 每次循环都重新读取播放位置，不能只在首次连接时读取
                try {
                    $reply = [Cdp]::Eval($script:JsState)
                    $j = ($reply | ConvertFrom-Json).result.result.value | ConvertFrom-Json
                    if ($j.v -ge 0) {
                        if ($j.v -ne $script:BaseVal) {
                            $script:BaseVal = [double]$j.v
                            $script:BaseMs = ($script:PrevMs + $ms) / 2.0
                        }
                        $script:Playing = [bool]$j.playing
                        if ($script:Playing) { $pos = $script:BaseVal + (($ms - $script:BaseMs) / 1000.0) } else { $pos = $script:BaseVal }
                    }
                    $script:PrevMs = $ms
                } catch {
                    $script:Connected = $false
                    [Cdp]::Close()
                    Start-Sleep -Milliseconds 200
                    continue
                }

                # 歌曲信息：优先取网易云内部的当前歌曲编号，取不到时退回系统媒体通道
                if (($ms - $script:SongNext) -gt 1500) {
                    $script:SongNext = $ms
                    $track = $null
                    try {
                        $raw = ([Cdp]::Eval($script:JsTrack) | ConvertFrom-Json).result.result.value
                        if ($raw -and $raw -ne 'null') { $track = $raw | ConvertFrom-Json }
                    } catch { }
                    if ($track) {
                        $id = [string]$track.id
                        $s = ([string]$track.name + '|' + [string]$track.ar)
                        if ($id -ne $script:TrackId) {
                            $script:TrackId = $id
                            $script:TrackKey = $id
                            $script:Song = $s
                            $script:Lyrics = $null
                            $script:LyricsKey = ''
                            $script:FetchStage = 0
                            $script:BaseVal = -1
                            $script:BaseMs = $ms
                        } elseif ($s -ne $script:Song) { $script:Song = $s }
                    } else {
                        $s = Get-Song
                        if ($s -and $s -ne $script:Song) {
                            $script:Song = $s
                            $script:TrackId = ''
                            $script:TrackKey = 's|' + $s
                            $script:Lyrics = $null
                            $script:LyricsKey = ''
                            $script:FetchStage = 0
                            $script:BaseVal = -1
                            $script:BaseMs = $ms
                        }
                    }
                }
            }
        }
    } else {
        Invoke-QqTick $ms
        $script:Present = [bool]$script:QqHave
        if ($script:QqHave) {
            if ($script:Playing) { $pos = $script:BaseVal + (($ms - $script:BaseMs) / 1000.0) } else { $pos = $script:BaseVal }
        }
    }

    $previousOrder = $script:PlayOrder
    Update-PlayOrder
    if ($previousOrder -ne $script:PlayOrder) { Set-Layout }
    if ($script:Present) { Show-Bar } else { Hide-Bar }
    Set-Presence $script:Present

    if ($script:Present -and $script:Song -and $script:LyricsKey -ne $script:TrackKey -and $script:FetchStage -eq 0) {
        $p2 = @('', '')
        if ($script:Song) { $p2 = $script:Song.Split('|') }
        Start-LyricsFetch $script:TrackId $p2[0] $p2[1]
    }
    Step-LyricsFetch
    if ($script:LayoutTrackKey -ne $script:TrackKey -or $script:LayoutLyricsKey -ne $script:LyricsKey) { Set-Layout }

    $parts = @('', '')
    if ($script:Song) { $parts = $script:Song.Split('|') }
    if ($script:Present) {
        if ($null -eq $pos) {
            if ($script:Song) { Set-Pair $parts[0] $parts[1] }
            elseif ($Player -eq 'ncm') { Set-Pair '网易云音乐' '暂无播放' }
        } else {
            $pair = Get-Pair $pos
            if ($pair) { Set-Pair $pair.A $pair.B }
            elseif ($script:Song) { Set-Pair $parts[0] $parts[1] }
            else { Set-Pair '' '' }
        }
    }
    if (($ms - $script:DbgNext) -gt 1000) {
        $script:DbgNext = $ms
        try {
            $lc = -1; if ($script:Lyrics) { $lc = @($script:Lyrics).Count }
            [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot ('state-' + $Player + '.txt')), ('pos=' + $pos + ' h=' + $script:h + ' fs=' + $script:C.fontSize + ' playing=' + $script:Playing + ' stage=' + $script:FetchStage + ' lines=' + $lc + ' key=' + $script:TrackKey + ' present=' + $script:Present + ' fail=' + $script:FetchFailKey.Count), [System.Text.Encoding]::UTF8)
        } catch { }
    }
    # 过渡期间提高刷新频率，避免透明度和宽度变化显得有顿挫
    if ($script:FadeUntil -gt 0) { Start-Sleep -Milliseconds 16 } else { Start-Sleep -Milliseconds 70 }
}
