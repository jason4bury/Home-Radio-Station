<#
.SYNOPSIS
    Draws Home Radio Station's icon: a white radio mast sending out waves on a solid rounded tile in the app's colour.

.DESCRIPTION
    Writes assets\Home-Radio-Station.ico (16, 20, 24, 32, 40, 48, 64 and 256 pixels, each drawn at its own size so
    small ones stay sharp) and assets\Home-Radio-Station.png (256 pixels, for the README and About box). The tile
    fills the whole square, so the taskbar icon is full size and solid. Run it again with -Colour when the app's
    colour changes ($script:AccentColour in src\Home-Radio-Station.ps1).

.EXAMPLE
    .\tools\Make-Icon.ps1 -Colour '#1F2A44'

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour = '#1F2A44',
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'assets' }
Add-Type -AssemblyName System.Drawing

function New-RoundRect([single]$X, [single]$Y, [single]$W, [single]$H, [single]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    if ($R -le 0.5) { $p.AddRectangle((New-Object Drawing.RectangleF $X, $Y, $W, $H)); return $p }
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
    $s = [single]$Size
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $top  = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 34), [Math]::Min(255, $base.G + 34), [Math]::Min(255, $base.B + 34))
    $small = $Size -le 24

    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($small) { $s * 0.16 } else { $s * 0.2 }
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $s, $s), $top, $base, 90.0
    $g.FillPath($brush, (New-RoundRect 0 0 $s $s $r))

    $white = [Drawing.Brushes]::White
    $cx = $s * 0.5
    $lw = if ($small) { [Math]::Max(1.6, $s * 0.09) } else { $s * 0.06 }
    $pen = New-Object Drawing.Pen ([Drawing.Color]::White), ([single]$lw)
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'

    # The mast: an A-shaped tower from the top light down to the ground, with a cross brace.
    $top = if ($small) { $s * 0.40 } else { $s * 0.38 }
    $foot = if ($small) { $s * 0.88 } else { $s * 0.86 }
    $half = if ($small) { $s * 0.20 } else { $s * 0.17 }
    $g.DrawLine($pen, [single]$cx, [single]$top, [single]($cx - $half), [single]$foot)
    $g.DrawLine($pen, [single]$cx, [single]$top, [single]($cx + $half), [single]$foot)
    if ($Size -ge 32) {
        $by = $top + ($foot - $top) * 0.55
        $bw = $half * 0.55
        $g.DrawLine($pen, [single]($cx - $bw), [single]$by, [single]($cx + $bw), [single]$by)
    }

    # The light at the top.
    $dr = if ($small) { $s * 0.10 } else { $s * 0.075 }
    $g.FillEllipse($white, [single]($cx - $dr), [single]($top - $dr * 1.6), [single](2 * $dr), [single](2 * $dr))

    # Radio waves either side of the light: one arc when small, two when big.
    $wy = $top - $dr * 0.6
    $waves = if ($Size -ge 32) { 2 } else { 1 }
    for ($i = 1; $i -le $waves; $i++) {
        $wr = if ($small) { $s * 0.27 } else { $s * (0.16 + 0.12 * ($i - 1)) }
        $rect = New-Object Drawing.RectangleF ([single]($cx - $wr)), ([single]($wy - $wr)), ([single](2 * $wr)), ([single](2 * $wr))
        $sweep = if ($small) { 70 } else { 64 }
        $g.DrawArc($pen, $rect, [single](180 - $sweep / 2), [single]$sweep)
        $g.DrawArc($pen, $rect, [single](-$sweep / 2), [single]$sweep)
    }
    $g.Dispose()
    return $bmp
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$pngs = foreach ($sz in $sizes) {
    $img = New-IconImage $sz
    $ms = New-Object IO.MemoryStream
    $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    if ($sz -eq 256) { $img.Save((Join-Path $OutDir 'Home-Radio-Station.png'), [Drawing.Imaging.ImageFormat]::Png) }
    $img.Dispose()
    , $ms.ToArray()
}
# An .ico with a PNG for every size (Windows Vista and later read these).
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $sz = $sizes[$i]; $len = $pngs[$i].Length
    $bw.Write([byte]($sz % 256)); $bw.Write([byte]($sz % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($pn in $pngs) { $bw.Write($pn) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir 'Home-Radio-Station.ico'), $out.ToArray())
Write-Output "Home-Radio-Station.ico ($($sizes -join ', ') px) and Home-Radio-Station.png in $OutDir, colour $Colour"
