<#
.SYNOPSIS
    Draws Pre-order Countdown's icon: a white calendar page with a countdown number, on a solid rounded tile in the app's colour.

.DESCRIPTION
    Writes assets\Pre-Order-Countdown.ico (16, 20, 24, 32, 40, 48 and 64 pixels as bitmaps, each drawn at its own
    size so small ones stay sharp, and 256 pixels as PNG) and assets\Pre-Order-Countdown.png (256 pixels, for the
    README and About box). The tile fills the whole square, so the taskbar icon is full size and solid. Run it
    again with -Colour when the app's colour changes ($script:AccentColour in src\Pre-Order-Countdown.ps1).

.EXAMPLE
    .\tools\Make-Icon.ps1 -Colour '#2F5DBA'

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour = '#2F5DBA',
    [string]$OutDir = '',   # empty: the repo's assets folder
    [string]$Name = 'Pre-Order-Countdown'
)

$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'assets' }
Add-Type -AssemblyName System.Drawing

function New-RoundRect([float]$X, [float]$Y, [float]$W, [float]$H, [float]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $dark = [Drawing.Color]::FromArgb(255, [int]($base.R * 0.62), [int]($base.G * 0.62), [int]($base.B * 0.62))
    $top = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 26), [Math]::Min(255, $base.G + 26), [Math]::Min(255, $base.B + 26))
    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($Size -le 24) { $Size * 0.16 } else { $Size * 0.2 }
    $tile = New-RoundRect 0 0 $Size $Size $r
    $g.FillPath((New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $Size, $Size), $top, $base, 90.0), $tile)
    # The calendar page: white, with a coloured strip along the top.
    $m = if ($Size -le 20) { $Size * 0.12 } else { $Size * 0.17 }
    $pw = $Size - 2 * $m; $py = $m + $Size * 0.03; $ph = $Size - $py - $m
    $page = New-RoundRect $m $py $pw $ph ([Math]::Max(1.0, $Size * 0.08))
    $g.FillPath([Drawing.Brushes]::White, $page)
    $strip = $ph * 0.26
    $g.SetClip($page); $g.FillRectangle((New-Object Drawing.SolidBrush $dark), $m, $py, $pw, $strip); $g.ResetClip()
    if ($Size -ge 32) {
        # Two rings at the top of the page.
        $rw = [Math]::Max(2.0, $Size * 0.05); $rh = $Size * 0.13
        foreach ($cx in ($m + $pw * 0.3), ($m + $pw * 0.7)) { $g.FillPath([Drawing.Brushes]::White, (New-RoundRect ($cx - $rw / 2) ($py - $rh * 0.45) $rw $rh ($rw / 2))) }
    }
    # The countdown number, as large as fits under the strip.
    $glyph = New-Object Drawing.Drawing2D.GraphicsPath
    $glyph.AddString('7', (New-Object Drawing.FontFamily 'Segoe UI'), [int][Drawing.FontStyle]::Bold, 100, (New-Object Drawing.PointF 0, 0), [Drawing.StringFormat]::GenericTypographic)
    $b = $glyph.GetBounds()
    $areaH = $ph - $strip
    $scale = ($areaH * 0.7) / $b.Height
    $mx = New-Object Drawing.Drawing2D.Matrix
    $mx.Translate($Size / 2, $py + $strip + $areaH / 2)
    $mx.Scale($scale, $scale)
    $mx.Translate(-($b.X + $b.Width / 2), -($b.Y + $b.Height / 2))
    $glyph.Transform($mx)
    $g.FillPath((New-Object Drawing.SolidBrush $base), $glyph)
    $g.Dispose()
    return $bmp
}

function Get-DibBytes([Drawing.Bitmap]$Bmp) {
    <# A 32-bit bitmap .ico entry (BITMAPINFOHEADER, bottom-up BGRA rows, then the AND mask). #>
    $s = $Bmp.Width
    $ms = New-Object IO.MemoryStream; $w = New-Object IO.BinaryWriter $ms
    $w.Write([uint32]40); $w.Write([int32]$s); $w.Write([int32]($s * 2)); $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]0); $w.Write([uint32]0); $w.Write([int32]0); $w.Write([int32]0); $w.Write([uint32]0); $w.Write([uint32]0)
    for ($y = $s - 1; $y -ge 0; $y--) { for ($x = 0; $x -lt $s; $x++) { $c = $Bmp.GetPixel($x, $y); $w.Write([byte]$c.B); $w.Write([byte]$c.G); $w.Write([byte]$c.R); $w.Write([byte]$c.A) } }
    $rowBytes = [int]([Math]::Ceiling($s / 32.0) * 4)
    for ($y = $s - 1; $y -ge 0; $y--) {
        $row = New-Object byte[] $rowBytes
        for ($x = 0; $x -lt $s; $x++) { if ($Bmp.GetPixel($x, $y).A -eq 0) { $row[[int][Math]::Floor($x / 8)] = $row[[int][Math]::Floor($x / 8)] -bor (0x80 -shr ($x % 8)) } }
        $w.Write($row)
    }
    $w.Flush()
    return , $ms.ToArray()
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$parts = foreach ($s in $sizes) {
    $img = New-IconImage $s
    if ($s -eq 256) {
        $ms = New-Object IO.MemoryStream
        $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
        $img.Save((Join-Path $OutDir "$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
        , $ms.ToArray()
    } else { , (Get-DibBytes $img) }
    $img.Dispose()
}
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]; $len = $parts[$i].Length
    $bw.Write([byte]($s % 256)); $bw.Write([byte]($s % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($p in $parts) { $bw.Write($p) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir "$Name.ico"), $out.ToArray())
Write-Output "$Name.ico ($($sizes -join ', ') px) and $Name.png in $OutDir, colour $Colour"
