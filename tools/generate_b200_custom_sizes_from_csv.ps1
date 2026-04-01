param(
    [string]$CsvPath = "C:\Work\Codex\MICRO_Booksim\results\gpu_hbm_symmetric_b200_custom_sizes_ir03_20260401\gpu_hbm_symmetric_b200_custom_sizes_ir03.csv"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $CsvPath)) {
    throw "CSV not found: $CsvPath"
}

$rows = Import-Csv -LiteralPath $CsvPath
$outputDir = Join-Path (Split-Path -Parent $CsvPath) "analysis_outputs"
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null

$routingOrder = @("baseline","fixed_min","min_oblivious","min_adaptive","near_min_1hop","near_min_2hop")
$routingLabel = @{
    "baseline" = "baseline"
    "fixed_min" = "fixed_min"
    "min_oblivious" = "min_oblivious"
    "min_adaptive" = "min_adaptive"
    "near_min_1hop" = "near_min_1hop"
    "near_min_2hop" = "near_min_2hop"
}
$routingColor = @{
    "baseline" = "#1f77b4"
    "fixed_min" = "#8c564b"
    "min_oblivious" = "#ff7f0e"
    "min_adaptive" = "#2ca02c"
    "near_min_1hop" = "#9467bd"
    "near_min_2hop" = "#7f7f7f"
}
$sizes = @("2","4","8","16","32")

function Normalize-Routing {
    param($routing, $nearMinK)
    if ($routing -eq "near_min_random") {
        if ([string]$nearMinK -eq "1") { return "near_min_1hop" }
        if ([string]$nearMinK -eq "2") { return "near_min_2hop" }
    }
    return $routing
}

$data = @()
foreach ($r in $rows) {
    $data += [pscustomobject]@{
        Size = [string]$r.size_mib
        Scenario = [string]$r.scenario
        Routing = Normalize-Routing $r.routing $r.near_min_k
        TimeTaken = [double]$r.time_taken
        XbarXbar = [double]$r.xbar_xbar_sat
        XbarMc = [double]$r.xbar_mc_sat
        McMc = [double]$r.mc_mc_sat
    }
}

$csvOut = Join-Path $outputDir "gpu_hbm_symmetric_b200_custom_sizes_ir03_from_csv_summary.csv"
$data | Export-Csv -LiteralPath $csvOut -NoTypeInformation -Encoding UTF8

Add-Type -AssemblyName System.Drawing

$textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#1f2937"))
$gridPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#e5e7eb"))
$axisPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#374151"), 1.2)
$titleFont = New-Object System.Drawing.Font("Arial", 18, [System.Drawing.FontStyle]::Bold)
$subFont = New-Object System.Drawing.Font("Arial", 9.5)
$labelFont = New-Object System.Drawing.Font("Arial", 8.5)
$groupFont = New-Object System.Drawing.Font("Arial", 10.5, [System.Drawing.FontStyle]::Bold)
$annotFont = New-Object System.Drawing.Font("Arial", 8.8, [System.Drawing.FontStyle]::Bold)
$fmtCenter = New-Object System.Drawing.StringFormat
$fmtCenter.Alignment = [System.Drawing.StringAlignment]::Center
$fmtCenter.LineAlignment = [System.Drawing.StringAlignment]::Center

function Get-OrderedRow {
    param([array]$Data, [string]$Size, [string]$Routing)
    return $Data | Where-Object { $_.Size -eq $Size -and $_.Routing -eq $Routing } | Select-Object -First 1
}

# Time taken grouped bar chart
$timePng = Join-Path $outputDir "gpu_hbm_symmetric_b200_custom_sizes_ir03_time_taken_v2.png"
$w = 1420; $h = 620; $plotLeft = 90; $plotRight = 40; $plotTop = 60; $plotBottom = 150
$plotWidth = $w - $plotLeft - $plotRight; $plotHeight = $h - $plotTop - $plotBottom
$barWidth = 24; $intraGap = 4; $sectionGap = 36; $tickCount = 5
$sectionWidth = ($routingOrder.Count * $barWidth) + (($routingOrder.Count - 1) * $intraGap)
$totalWidth = ($sizes.Count * $sectionWidth) + (($sizes.Count - 1) * $sectionGap)
$xOffset = ($plotWidth - $totalWidth) / 2; if ($xOffset -lt 0) { $xOffset = 0 }
$maxTime = ($data | Measure-Object -Property TimeTaken -Maximum).Maximum
$timeYMax = [Math]::Ceiling(($maxTime + 500) / 1000) * 1000

$bmp = New-Object System.Drawing.Bitmap($w, $h)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
$g.Clear([System.Drawing.Color]::White)
$g.DrawString("Time taken by Size and Routing", $titleFont, $textBrush, 90, 12)
$g.DrawString("Source: gpu_hbm_symmetric_b200_custom_sizes_ir03.csv", $subFont, $textBrush, 90, 38)
for ($i=0; $i -lt $tickCount; $i++) {
    $val = $i * ($timeYMax / ($tickCount - 1))
    $y = $plotTop + $plotHeight - (($val / $timeYMax) * $plotHeight)
    $g.DrawLine($gridPen, $plotLeft, $y, ($plotLeft + $plotWidth), $y)
    $g.DrawString(("{0:N0}" -f $val), $labelFont, $textBrush, 28, ($y - 8))
}
$g.DrawLine($axisPen, $plotLeft, $plotTop, $plotLeft, ($plotTop + $plotHeight))
$g.DrawLine($axisPen, $plotLeft, ($plotTop + $plotHeight), ($plotLeft + $plotWidth), ($plotTop + $plotHeight))
for ($si=0; $si -lt $sizes.Count; $si++) {
    $startX = $plotLeft + $xOffset + ($si * ($sectionWidth + $sectionGap))
    for ($ri=0; $ri -lt $routingOrder.Count; $ri++) {
        $routing = $routingOrder[$ri]
        $row = Get-OrderedRow -Data $data -Size $sizes[$si] -Routing $routing
        if (-not $row) { continue }
        $x = [int]($startX + ($ri * ($barWidth + $intraGap)))
        $bh = [int](($row.TimeTaken / $timeYMax) * $plotHeight)
        $y = [int]($plotTop + $plotHeight - $bh)
        $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColor[$routing]))
        $g.FillRectangle($brush, $x, $y, $barWidth, $bh)
        $state = $g.Save()
        $g.TranslateTransform(($x + ($barWidth / 2)), ($plotTop + $plotHeight + 34))
        $g.RotateTransform(-45)
        $g.DrawString($routingLabel[$routing], $labelFont, $textBrush, [System.Drawing.RectangleF]::new(-24, -6, 48, 12), $fmtCenter)
        $g.Restore($state)
    }
    if ($si -gt 0) {
        $dividerX = [int]($startX - ($sectionGap / 2))
        $g.DrawLine((New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#dbe4f0"),1)), $dividerX, $plotTop, $dividerX, ($plotTop + $plotHeight + 90))
    }
    $g.DrawString(($sizes[$si] + "MiB"), $groupFont, $textBrush, [System.Drawing.RectangleF]::new($startX, ($plotTop + $plotHeight + 80), $sectionWidth, 18), $fmtCenter)
}
$legendX = $plotLeft + 14; $legendY = $plotTop + 16
$g.FillRectangle((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(235,255,255,255))), $legendX, $legendY, 172, 110)
$g.DrawRectangle((New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#d1d5db"))), $legendX, $legendY, 172, 110)
for ($i=0; $i -lt $routingOrder.Count; $i++) {
    $ly = $legendY + 17 + ($i * 15)
    $key = $routingOrder[$i]
    $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColor[$key]))
    $g.FillRectangle($brush, ($legendX + 9), ($ly - 8), 11, 11)
    $g.DrawString($routingLabel[$key], $labelFont, $textBrush, [System.Drawing.RectangleF]::new(($legendX + 28), ($ly - 9), 132, 12), (New-Object System.Drawing.StringFormat))
}
$bmp.Save($timePng, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()

# Saturation chart with 3 panels
$satPng = Join-Path $outputDir "gpu_hbm_symmetric_b200_custom_sizes_ir03_average_saturation_v2.png"
$w = 1420; $h = 860; $panelHeight = 220; $panelGap = 40; $plotLeft = 90; $plotRight = 40; $plotTop = 60
$plotWidth = $w - $plotLeft - $plotRight
$metrics = @("XbarXbar","XbarMc","McMc")
$metricLabel = @{ "XbarXbar" = "Xbar-Xbar"; "XbarMc" = "Xbar-MC"; "McMc" = "MC-MC" }
$bmp2 = New-Object System.Drawing.Bitmap($w, $h)
$g2 = [System.Drawing.Graphics]::FromImage($bmp2)
$g2.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g2.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
$g2.Clear([System.Drawing.Color]::White)
$g2.DrawString("Average Saturation by Link Type", $titleFont, $textBrush, 90, 12)
$g2.DrawString("Source: gpu_hbm_symmetric_b200_custom_sizes_ir03.csv", $subFont, $textBrush, 90, 38)
$xPositions = @{}; for ($i=0; $i -lt $sizes.Count; $i++) { $xPositions[$sizes[$i]] = $plotLeft + 70 + ($i * 220) }
for ($mi=0; $mi -lt $metrics.Count; $mi++) {
    $metric = $metrics[$mi]
    $panelTop = $plotTop + ($mi * ($panelHeight + $panelGap)); $panelBottom = $panelTop + $panelHeight
    $maxVal = 100.0
    $g2.DrawString($metricLabel[$metric], $groupFont, $textBrush, 90, ($panelTop - 16))
    for ($t=0; $t -lt 5; $t++) {
        $val = $t * ($maxVal / 4)
        $y = $panelBottom - (($val / $maxVal) * $panelHeight)
        $g2.DrawLine($gridPen, $plotLeft, $y, ($plotLeft + $plotWidth), $y)
        $g2.DrawString((("{0:N0}" -f $val) + "%"), $labelFont, $textBrush, 28, ($y - 8))
    }
    $g2.DrawLine($axisPen, $plotLeft, $panelTop, $plotLeft, $panelBottom)
    $g2.DrawLine($axisPen, $plotLeft, $panelBottom, ($plotLeft + $plotWidth), $panelBottom)
    for ($ri=0; $ri -lt $routingOrder.Count; $ri++) {
        $routing = $routingOrder[$ri]
        $points = New-Object System.Collections.Generic.List[System.Drawing.PointF]
        foreach ($size in $sizes) {
                $row = Get-OrderedRow -Data $data -Size $size -Routing $routing
                if ($row) {
                    $x = [single]$xPositions[$size]
                    $pctVal = [double]$row.$metric * 100.0
                    $y = [single]($panelBottom - (($pctVal / $maxVal) * $panelHeight))
                    $points.Add([System.Drawing.PointF]::new($x, $y))
                }
            }
        if ($points.Count -ge 2) {
            $pen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml($routingColor[$routing]), 2.2)
            $g2.DrawLines($pen, $points.ToArray())
        }
        foreach ($pt in $points) {
            $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColor[$routing]))
            $g2.FillEllipse($brush, ($pt.X - 4), ($pt.Y - 4), 8, 8)
        }
    }
    foreach ($size in $sizes) {
        $g2.DrawString(($size + "MiB"), $labelFont, $textBrush, [System.Drawing.RectangleF]::new($xPositions[$size]-25, $panelBottom + 8, 50, 12), $fmtCenter)
    }
}
$legendX = $plotLeft + $plotWidth - 160; $legendY = $plotTop + 10
$g2.FillRectangle((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(235,255,255,255))), $legendX, $legendY, 172, 110)
$g2.DrawRectangle((New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#d1d5db"))), $legendX, $legendY, 172, 110)
for ($i=0; $i -lt $routingOrder.Count; $i++) {
    $ly = $legendY + 17 + ($i * 15)
    $key = $routingOrder[$i]
    $pen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml($routingColor[$key]), 2.2)
    $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColor[$key]))
    $g2.DrawLine($pen, ($legendX + 10), ($ly - 3), ($legendX + 24), ($ly - 3))
    $g2.FillEllipse($brush, ($legendX + 14), ($ly - 6), 6, 6)
    $g2.DrawString($routingLabel[$key], $labelFont, $textBrush, [System.Drawing.RectangleF]::new(($legendX + 32), ($ly - 9), 130, 12), (New-Object System.Drawing.StringFormat))
}
$bmp2.Save($satPng, [System.Drawing.Imaging.ImageFormat]::Png)
$g2.Dispose(); $bmp2.Dispose()

$summaryPath = Join-Path $outputDir "gpu_hbm_symmetric_b200_custom_sizes_ir03_from_csv_summary.txt"
$summary = @(
    "Generated: $(Get-Date -Format s)"
    "Source CSV: $CsvPath"
    "Graphs were generated from CSV only."
)
[System.IO.File]::WriteAllLines($summaryPath, $summary)

Write-Output "Wrote:"
Write-Output "  $csvOut"
Write-Output "  $timePng"
Write-Output "  $satPng"
Write-Output "  $summaryPath"
