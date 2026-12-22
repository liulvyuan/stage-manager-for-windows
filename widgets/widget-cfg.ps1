# 歌词条和电量组件共用的外观设置
$script:CfgPath = (Join-Path $PSScriptRoot 'widget-settings.json')
$script:CfgStamp = ''

function Get-CfgDefaults {
    return [ordered]@{
        visible = $true; opacity = 0.93; fontSize = 10.5; radius = -1
        backR = 24; backG = 24; backB = 26; textR = 238; textG = 238; textB = 242; gap = 6
    }
}

# radius：-1 表示胶囊形（圆角等于高度的一半），其余为圆角像素
function Read-Cfg([string]$name) {
    $d = Get-CfgDefaults
    try {
        if ([System.IO.File]::Exists($script:CfgPath)) {
            $j = [System.IO.File]::ReadAllText($script:CfgPath) | ConvertFrom-Json
            $p0 = $j.PSObject.Properties[$name]
            if ($p0) {
                $s = $p0.Value
                foreach ($k in @($d.Keys)) {
                    $p = $s.PSObject.Properties[$k]
                    if ($p) { $d[$k] = $p.Value }
                }
            }
        }
    } catch { }
    $o = [double]$d.opacity; if ($o -lt 0.3) { $o = 0.3 }; if ($o -gt 1) { $o = 1 }; $d.opacity = $o
    $fs = [double]$d.fontSize; if ($fs -lt 8) { $fs = 8 }; if ($fs -gt 30) { $fs = 30 }; $d.fontSize = $fs
    $g = [int]$d.gap; if ($g -lt 0) { $g = 0 }; if ($g -gt 400) { $g = 400 }; $d.gap = $g
    $d.visible = [bool]$d.visible
    return $d
}

# 设置文件有变动时返回一次真
function Test-CfgChanged {
    try {
        if (-not [System.IO.File]::Exists($script:CfgPath)) {
            if ($script:CfgStamp -eq 'none') { return $false }
            $script:CfgStamp = 'none'
            return $true
        }
        $fi = New-Object System.IO.FileInfo($script:CfgPath)
        $t = $fi.LastWriteTimeUtc.Ticks.ToString() + '_' + $fi.Length
        if ($t -eq $script:CfgStamp) { return $false }
        $script:CfgStamp = $t
        return $true
    } catch { return $false }
}

function Get-CfgHeight($c) { return [int][Math]::Ceiling(17 + [double]$c.fontSize * 1.6) }

function Get-CfgRadius($c, [int]$h) {
    $x = [int]$c.radius
    if ($x -lt 0) { $x = [int]($h / 2) }
    if ($x -gt [int]($h / 2)) { $x = [int]($h / 2) }
    if ($x -lt 0) { $x = 0 }
    return $x
}

function Set-CfgShape($f, [int]$w, [int]$h, [int]$rad) {
    if ($rad -le 0) { $f.Region = $null; return }
    $gp = New-Object System.Drawing.Drawing2D.GraphicsPath
    $gp.AddArc(0, 0, $rad, $rad, 180, 90)
    $gp.AddArc($w - $rad, 0, $rad, $rad, 270, 90)
    $gp.AddArc($w - $rad, $h - $rad, $rad, $rad, 0, 90)
    $gp.AddArc(0, $h - $rad, $rad, $rad, 90, 90)
    $gp.CloseFigure()
    $old = $f.Region
    $f.Region = New-Object System.Drawing.Region($gp)
    if ($old) { $old.Dispose() }
    $gp.Dispose()
}
