param(
    [string]$BundleRoot = "C:\Work\Codex\MICRO_Booksim\results\compare_256mib_bundle_20260401"
)

$ErrorActionPreference = "Stop"

function Get-LogMetrics {
    param(
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return $null
    }

    $content = Get-Content -LiteralPath $Path -Raw

    $runtimeMatch = [regex]::Matches($content, 'Total run time\s+([0-9]+(?:\.[0-9]+)?)')
    $satMatch = [regex]::Matches($content, 'Miss link avg saturation:\s+XBAR_XBAR=([0-9]+(?:\.[0-9]+)?)%\s+XBAR_MC=([0-9]+(?:\.[0-9]+)?)%\s+MC_MC=([0-9]+(?:\.[0-9]+)?)%')

    if ($runtimeMatch.Count -eq 0 -or $satMatch.Count -eq 0) {
        return $null
    }

    $runtime = [double]$runtimeMatch[$runtimeMatch.Count - 1].Groups[1].Value
    $sat = $satMatch[$satMatch.Count - 1]

    return [pscustomobject]@{
        RuntimeSec = $runtime
        XbarXbar = [double]$sat.Groups[1].Value
        XbarMc = [double]$sat.Groups[2].Value
        McMc = [double]$sat.Groups[3].Value
        Path = $Path
    }
}

function New-Row {
    param(
        [string]$Section,
        [string]$Routing,
        [string]$Path
    )

    $metrics = Get-LogMetrics -Path $Path
    return [pscustomobject]@{
        Section = $Section
        Routing = $Routing
        RuntimeSec = if ($metrics) { $metrics.RuntimeSec } else { $null }
        XbarXbar = if ($metrics) { $metrics.XbarXbar } else { $null }
        XbarMc = if ($metrics) { $metrics.XbarMc } else { $null }
        McMc = if ($metrics) { $metrics.McMc } else { $null }
        Source = if ($metrics) { $metrics.Path } else { $Path }
        Present = [bool]$metrics
    }
}

function Format-Cell {
    param(
        $Value,
        [int]$Decimals = 3,
        [switch]$Percent
    )

    if ($null -eq $Value) {
        return "N/A"
    }

    if ($Percent) {
        return ("{0:N$Decimals}%" -f $Value)
    }

    return ("{0:N$Decimals}" -f $Value)
}

function Escape-Xml {
    param([string]$Value)

    if ($null -eq $Value) {
        return ""
    }

    return [System.Security.SecurityElement]::Escape($Value)
}

$rows = @(
    New-Row -Section "Bisection (Core-HBM)" -Routing "baseline" -Path (Join-Path $BundleRoot "gpu_hbm_symmetric\Core_HBM_Symmetric_256MiB\Baseline\baseline_256MiB_ir0.6.txt")
    New-Row -Section "Bisection (Core-HBM)" -Routing "fixed_min" -Path (Join-Path $BundleRoot "gpu_hbm_symmetric\Core_HBM_Symmetric_256MiB\Fabric\fixed_min_256MiB_ir0.6.txt")
    New-Row -Section "Bisection (Core-HBM)" -Routing "min_oblivious" -Path (Join-Path $BundleRoot "gpu_hbm_symmetric\Core_HBM_Symmetric_256MiB\Fabric\min_oblivious_256MiB_ir0.6.txt")
    New-Row -Section "Bisection (Core-HBM)" -Routing "min_adaptive" -Path (Join-Path $BundleRoot "gpu_hbm_symmetric\Core_HBM_Symmetric_256MiB\Fabric\min_adaptive_256MiB_ir0.6.txt")
    New-Row -Section "Bisection (Core-HBM)" -Routing "near_min_1hop" -Path (Join-Path $BundleRoot "gpu_hbm_symmetric\Core_HBM_Symmetric_256MiB\Fabric\near_min_random(k=1)_256MiB_ir0.6.txt")
    New-Row -Section "Bisection (Core-HBM)" -Routing "near_min_2hop" -Path (Join-Path $BundleRoot "gpu_hbm_symmetric\Core_HBM_Symmetric_256MiB\Fabric\near_min_random(k=2)_256MiB_ir0.6.txt")

    New-Row -Section "Offloading (top_k = 2)" -Routing "baseline" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Baseline\baseline_k2_256MiB_ir0.3.txt")
    New-Row -Section "Offloading (top_k = 2)" -Routing "fixed_min" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\fixed_min_k2_256MiB_ir1.0.txt")
    New-Row -Section "Offloading (top_k = 2)" -Routing "min_oblivious" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\min_oblivious_k2_256MiB_ir1.0.txt")
    New-Row -Section "Offloading (top_k = 2)" -Routing "min_adaptive" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\min_adaptive_k2_256MiB_ir1.0.txt")
    New-Row -Section "Offloading (top_k = 2)" -Routing "near_min_1hop" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\near_min_random(k=1)_k2_256MiB_ir1.0.txt")
    New-Row -Section "Offloading (top_k = 2)" -Routing "near_min_2hop" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\near_min_random(k=2)_k2_256MiB_ir1.0.txt")

    New-Row -Section "Offloading (top_k = 16)" -Routing "baseline" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Baseline\baseline_k16_256MiB_ir0.3.txt")
    New-Row -Section "Offloading (top_k = 16)" -Routing "fixed_min" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\fixed_min_k16_256MiB_ir1.0.txt")
    New-Row -Section "Offloading (top_k = 16)" -Routing "min_oblivious" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\min_oblivious_k16_256MiB_ir1.0.txt")
    New-Row -Section "Offloading (top_k = 16)" -Routing "min_adaptive" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\min_adaptive_k16_256MiB_ir1.0.txt")
    New-Row -Section "Offloading (top_k = 16)" -Routing "near_min_1hop" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\near_min_random(k=1)_k16_256MiB_ir1.0.txt")
    New-Row -Section "Offloading (top_k = 16)" -Routing "near_min_2hop" -Path (Join-Path $BundleRoot "requested_moe\requested_moe\Offloading\near_min_random(k=2)_k16_256MiB_ir1.0.txt")
)

$outputDir = Join-Path $BundleRoot "analysis_outputs"
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null

$reportRows = foreach ($row in $rows) {
    [pscustomobject]@{
        Section = $row.Section
        Routing = $row.Routing
        TotalRunTime = if ($null -eq $row.RuntimeSec) { "" } else { "{0:N3}" -f $row.RuntimeSec }
        XbarXbar = if ($null -eq $row.XbarXbar) { "" } else { "{0:N3}" -f $row.XbarXbar }
        XbarMc = if ($null -eq $row.XbarMc) { "" } else { "{0:N3}" -f $row.XbarMc }
        McMc = if ($null -eq $row.McMc) { "" } else { "{0:N3}" -f $row.McMc }
        Source = $row.Source
        Present = $row.Present
    }
}

$csvPath = Join-Path $outputDir "parsed_metrics.csv"
$reportRows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8

$sections = @(
    "Bisection (Core-HBM)"
    "Offloading (top_k = 2)"
    "Offloading (top_k = 16)"
)

$tableSvgPath = Join-Path $outputDir "filled_table.svg"
$colWidths = @(240, 160, 150, 120, 120, 120)
$rowHeight = 34
$headerHeight = 64
$width = ($colWidths | Measure-Object -Sum).Sum
$height = $headerHeight + ($rows.Count * $rowHeight) + 20

$sectionSpans = @{
    "Bisection (Core-HBM)" = 6
    "Offloading (top_k = 2)" = 6
    "Offloading (top_k = 16)" = 6
}

$x = 0
$colX = @()
foreach ($w in $colWidths) {
    $colX += $x
    $x += $w
}

$tableSvg = New-Object System.Collections.Generic.List[string]
$tableSvg.Add('<?xml version="1.0" encoding="UTF-8"?>')
$tableSvg.Add("<svg xmlns='http://www.w3.org/2000/svg' width='$width' height='$height' viewBox='0 0 $width $height'>")
$tableSvg.Add("<style>text { font-family: Arial, sans-serif; fill: #1f2937; } .head { font-size: 18px; font-weight: 700; } .sub { font-size: 14px; font-weight: 600; } .cell { font-size: 14px; } .na { fill: #9ca3af; } .section { font-size: 15px; font-weight: 700; }</style>")
$tableSvg.Add("<rect x='0' y='0' width='$width' height='$height' fill='white'/>")
$tableSvg.Add("<rect x='0' y='0' width='$width' height='$headerHeight' fill='#f3f4f6'/>")

for ($i = 0; $i -le $colWidths.Count; $i++) {
    $lineX = if ($i -eq $colWidths.Count) { $width } else { $colX[$i] }
    $tableSvg.Add("<line x1='$lineX' y1='0' x2='$lineX' y2='$height' stroke='#d1d5db' stroke-width='1'/>")
}

$tableSvg.Add("<line x1='0' y1='0' x2='$width' y2='0' stroke='#d1d5db' stroke-width='1'/>")
$tableSvg.Add("<line x1='0' y1='$headerHeight' x2='$width' y2='$headerHeight' stroke='#d1d5db' stroke-width='1'/>")

$tableSvg.Add("<text x='$($colX[2] + ($colWidths[2] / 2))' y='28' text-anchor='middle' class='head'>Total run time</text>")
$tableSvg.Add("<text x='$($colX[3] + (($colWidths[3] + $colWidths[4] + $colWidths[5]) / 2))' y='28' text-anchor='middle' class='head'>Average Saturation</text>")
$tableSvg.Add("<text x='$($colX[3] + ($colWidths[3] / 2))' y='52' text-anchor='middle' class='sub'>Xbar-Xbar</text>")
$tableSvg.Add("<text x='$($colX[4] + ($colWidths[4] / 2))' y='52' text-anchor='middle' class='sub'>Xbar-MC</text>")
$tableSvg.Add("<text x='$($colX[5] + ($colWidths[5] / 2))' y='52' text-anchor='middle' class='sub'>MC-MC</text>")

$currentY = $headerHeight
foreach ($section in $sections) {
    $sectionRows = $rows | Where-Object Section -eq $section
    $spanHeight = $sectionRows.Count * $rowHeight
    $tableSvg.Add("<rect x='0' y='$currentY' width='$($colWidths[0])' height='$spanHeight' fill='#fafafa'/>")
    $tableSvg.Add("<text x='16' y='$($currentY + ($spanHeight / 2) + 6)' class='section'>$([string](Escape-Xml $section))</text>")

    foreach ($row in $sectionRows) {
        $tableSvg.Add("<line x1='0' y1='$currentY' x2='$width' y2='$currentY' stroke='#e5e7eb' stroke-width='1'/>")
        $tableSvg.Add("<text x='$($colX[1] + 12)' y='$($currentY + 22)' class='cell'>$([string](Escape-Xml $row.Routing))</text>")

        $runtimeClass = if ($null -eq $row.RuntimeSec) { "cell na" } else { "cell" }
        $satClass = if ($null -eq $row.XbarXbar) { "cell na" } else { "cell" }
        $tableSvg.Add("<text x='$($colX[2] + ($colWidths[2] / 2))' y='$($currentY + 22)' text-anchor='middle' class='$runtimeClass'>$(Format-Cell -Value $row.RuntimeSec)</text>")
        $tableSvg.Add("<text x='$($colX[3] + ($colWidths[3] / 2))' y='$($currentY + 22)' text-anchor='middle' class='$satClass'>$(Format-Cell -Value $row.XbarXbar)</text>")
        $tableSvg.Add("<text x='$($colX[4] + ($colWidths[4] / 2))' y='$($currentY + 22)' text-anchor='middle' class='$satClass'>$(Format-Cell -Value $row.XbarMc)</text>")
        $tableSvg.Add("<text x='$($colX[5] + ($colWidths[5] / 2))' y='$($currentY + 22)' text-anchor='middle' class='$satClass'>$(Format-Cell -Value $row.McMc)</text>")
        $currentY += $rowHeight
    }
}
$tableSvg.Add("<line x1='0' y1='$currentY' x2='$width' y2='$currentY' stroke='#d1d5db' stroke-width='1'/>")
$tableSvg.Add("</svg>")
[System.IO.File]::WriteAllLines($tableSvgPath, $tableSvg)

$tablePngPath = Join-Path $outputDir "filled_table.png"

$chartSvgPath = Join-Path $outputDir "normalized_performance.svg"
$chartWidth = 1180
$chartHeight = 560
$plotLeft = 90
$plotRight = 30
$plotTop = 60
$plotBottom = 110
$plotWidth = $chartWidth - $plotLeft - $plotRight
$plotHeight = $chartHeight - $plotTop - $plotBottom

$chartData = foreach ($section in $sections) {
    $sectionRows = $rows | Where-Object Section -eq $section
    $baseline = $sectionRows | Where-Object Routing -eq "baseline" | Select-Object -First 1
    foreach ($row in $sectionRows) {
        $norm = $null
        if ($baseline -and $baseline.RuntimeSec -and $row.RuntimeSec) {
            $norm = $baseline.RuntimeSec / $row.RuntimeSec
        }

        [pscustomobject]@{
            Section = $section
            Routing = $row.Routing
            Normalized = $norm
            Present = $row.Present
        }
    }
}

$valid = $chartData | Where-Object { $null -ne $_.Normalized }
$maxValue = if ($valid) { [Math]::Ceiling((($valid | Measure-Object -Property Normalized -Maximum).Maximum + 0.05) * 10) / 10 } else { 1.0 }
if ($maxValue -lt 1.2) { $maxValue = 1.2 }
$tickCount = 6
$barSlot = $plotWidth / $chartData.Count
$barWidth = [Math]::Min(42, $barSlot * 0.64)
$sectionColors = @{
    "Bisection (Core-HBM)" = "#2563eb"
    "Offloading (top_k = 2)" = "#059669"
    "Offloading (top_k = 16)" = "#d97706"
}

$chartSvg = New-Object System.Collections.Generic.List[string]
$chartSvg.Add('<?xml version="1.0" encoding="UTF-8"?>')
$chartSvg.Add("<svg xmlns='http://www.w3.org/2000/svg' width='$chartWidth' height='$chartHeight' viewBox='0 0 $chartWidth $chartHeight'>")
$chartSvg.Add("<style>text { font-family: Arial, sans-serif; fill: #1f2937; } .title { font-size: 24px; font-weight: 700; } .axis { font-size: 13px; } .label { font-size: 12px; } .legend { font-size: 13px; }</style>")
$chartSvg.Add("<rect x='0' y='0' width='$chartWidth' height='$chartHeight' fill='white'/>")
$chartSvg.Add("<text x='$plotLeft' y='34' class='title'>Normalized Performance vs baseline</text>")
$chartSvg.Add("<text x='$plotLeft' y='52' class='axis'>Metric: baseline runtime / runtime (higher is better)</text>")

for ($i = 0; $i -lt $tickCount; $i++) {
    $value = $i * ($maxValue / ($tickCount - 1))
    $y = $plotTop + $plotHeight - (($value / $maxValue) * $plotHeight)
    $chartSvg.Add("<line x1='$plotLeft' y1='$y' x2='$($plotLeft + $plotWidth)' y2='$y' stroke='#e5e7eb' stroke-width='1'/>")
    $chartSvg.Add("<text x='$($plotLeft - 10)' y='$($y + 4)' text-anchor='end' class='axis'>$("{0:N1}" -f $value)</text>")
}

$chartSvg.Add("<line x1='$plotLeft' y1='$plotTop' x2='$plotLeft' y2='$($plotTop + $plotHeight)' stroke='#374151' stroke-width='1.5'/>")
$chartSvg.Add("<line x1='$plotLeft' y1='$($plotTop + $plotHeight)' x2='$($plotLeft + $plotWidth)' y2='$($plotTop + $plotHeight)' stroke='#374151' stroke-width='1.5'/>")

for ($i = 0; $i -lt $chartData.Count; $i++) {
    $item = $chartData[$i]
    $centerX = $plotLeft + ($barSlot * $i) + ($barSlot / 2)
    $barHeight = if ($null -eq $item.Normalized) { 0 } else { ($item.Normalized / $maxValue) * $plotHeight }
    $barY = $plotTop + $plotHeight - $barHeight
    $fill = if ($item.Present) { $sectionColors[$item.Section] } else { "#d1d5db" }
    $opacity = if ($item.Routing -eq "baseline") { "0.55" } elseif ($item.Present) { "0.9" } else { "1.0" }
    $label = switch ($item.Routing) {
        "near_min_1hop" { "near1" }
        "near_min_2hop" { "near2" }
        default { $item.Routing }
    }

    if ($null -ne $item.Normalized) {
        $chartSvg.Add("<rect x='$($centerX - ($barWidth / 2))' y='$barY' width='$barWidth' height='$barHeight' rx='4' fill='$fill' fill-opacity='$opacity'/>")
        $chartSvg.Add("<text x='$centerX' y='$($barY - 8)' text-anchor='middle' class='label'>$("{0:N3}" -f $item.Normalized)</text>")
    } else {
        $chartSvg.Add("<rect x='$($centerX - ($barWidth / 2))' y='$($plotTop + $plotHeight - 2)' width='$barWidth' height='2' rx='1' fill='$fill'/>")
        $chartSvg.Add("<text x='$centerX' y='$($plotTop + $plotHeight - 10)' text-anchor='middle' class='label' fill='#9ca3af'>N/A</text>")
    }

    $chartSvg.Add("<text x='$centerX' y='$($plotTop + $plotHeight + 18)' text-anchor='end' transform='rotate(-35 $centerX $($plotTop + $plotHeight + 18))' class='label'>$([string](Escape-Xml $label))</text>")
}

$sectionNames = $sections
for ($i = 0; $i -lt $sectionNames.Count; $i++) {
    $sx = $plotLeft + 20 + ($i * 240)
    $sy = $chartHeight - 32
    $color = $sectionColors[$sectionNames[$i]]
    $chartSvg.Add("<rect x='$sx' y='$($sy - 12)' width='18' height='18' rx='3' fill='$color'/>")
    $chartSvg.Add("<text x='$($sx + 26)' y='$($sy + 2)' class='legend'>$([string](Escape-Xml $sectionNames[$i]))</text>")
}

$chartSvg.Add("</svg>")
[System.IO.File]::WriteAllLines($chartSvgPath, $chartSvg)

$chartPngPath = Join-Path $outputDir "normalized_performance.png"

$drawingAvailable = $true
try {
    Add-Type -AssemblyName System.Drawing
} catch {
    $drawingAvailable = $false
}

if ($drawingAvailable) {
    $tableBitmap = New-Object System.Drawing.Bitmap([int]$width, [int]$height)
    $g = [System.Drawing.Graphics]::FromImage($tableBitmap)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $white = [System.Drawing.Brushes]::White
    $headerBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#f3f4f6"))
    $sectionBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#fafafa"))
    $linePen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#d1d5db"))
    $rowPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#e5e7eb"))
    $textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#1f2937"))
    $naBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#9ca3af"))
    $headFont = New-Object System.Drawing.Font("Arial", 14, [System.Drawing.FontStyle]::Bold)
    $subFont = New-Object System.Drawing.Font("Arial", 11, [System.Drawing.FontStyle]::Bold)
    $cellFont = New-Object System.Drawing.Font("Arial", 10)
    $sectionFont = New-Object System.Drawing.Font("Arial", 10.5, [System.Drawing.FontStyle]::Bold)

    $fmtCenter = New-Object System.Drawing.StringFormat
    $fmtCenter.Alignment = [System.Drawing.StringAlignment]::Center
    $fmtCenter.LineAlignment = [System.Drawing.StringAlignment]::Center

    $fmtLeft = New-Object System.Drawing.StringFormat
    $fmtLeft.Alignment = [System.Drawing.StringAlignment]::Near
    $fmtLeft.LineAlignment = [System.Drawing.StringAlignment]::Center

    $g.FillRectangle($white, 0, 0, $width, $height)
    $g.FillRectangle($headerBrush, 0, 0, $width, $headerHeight)

    foreach ($lineX in @($colX + $width)) {
        $g.DrawLine($linePen, $lineX, 0, $lineX, $height)
    }
    $g.DrawLine($linePen, 0, 0, $width, 0)
    $g.DrawLine($linePen, 0, $headerHeight, $width, $headerHeight)

    $g.DrawString("Total run time", $headFont, $textBrush, [System.Drawing.RectangleF]::new($colX[2], 4, $colWidths[2], 28), $fmtCenter)
    $g.DrawString("Average Saturation", $headFont, $textBrush, [System.Drawing.RectangleF]::new($colX[3], 4, ($colWidths[3] + $colWidths[4] + $colWidths[5]), 28), $fmtCenter)
    $g.DrawString("Xbar-Xbar", $subFont, $textBrush, [System.Drawing.RectangleF]::new($colX[3], 30, $colWidths[3], 24), $fmtCenter)
    $g.DrawString("Xbar-MC", $subFont, $textBrush, [System.Drawing.RectangleF]::new($colX[4], 30, $colWidths[4], 24), $fmtCenter)
    $g.DrawString("MC-MC", $subFont, $textBrush, [System.Drawing.RectangleF]::new($colX[5], 30, $colWidths[5], 24), $fmtCenter)

    $currentY = $headerHeight
    foreach ($section in $sections) {
        $sectionRows = $rows | Where-Object Section -eq $section
        $spanHeight = $sectionRows.Count * $rowHeight
        $g.FillRectangle($sectionBrush, 0, $currentY, $colWidths[0], $spanHeight)
        $g.DrawString($section, $sectionFont, $textBrush, [System.Drawing.RectangleF]::new(10, $currentY, $colWidths[0] - 20, $spanHeight), $fmtLeft)

        foreach ($row in $sectionRows) {
            $g.DrawLine($rowPen, 0, $currentY, $width, $currentY)
            $g.DrawString($row.Routing, $cellFont, $textBrush, [System.Drawing.RectangleF]::new($colX[1] + 8, $currentY, $colWidths[1] - 16, $rowHeight), $fmtLeft)
            $g.DrawString((Format-Cell -Value $row.RuntimeSec), $cellFont, $(if ($null -eq $row.RuntimeSec) { $naBrush } else { $textBrush }), [System.Drawing.RectangleF]::new($colX[2], $currentY, $colWidths[2], $rowHeight), $fmtCenter)
            $g.DrawString((Format-Cell -Value $row.XbarXbar), $cellFont, $(if ($null -eq $row.XbarXbar) { $naBrush } else { $textBrush }), [System.Drawing.RectangleF]::new($colX[3], $currentY, $colWidths[3], $rowHeight), $fmtCenter)
            $g.DrawString((Format-Cell -Value $row.XbarMc), $cellFont, $(if ($null -eq $row.XbarMc) { $naBrush } else { $textBrush }), [System.Drawing.RectangleF]::new($colX[4], $currentY, $colWidths[4], $rowHeight), $fmtCenter)
            $g.DrawString((Format-Cell -Value $row.McMc), $cellFont, $(if ($null -eq $row.McMc) { $naBrush } else { $textBrush }), [System.Drawing.RectangleF]::new($colX[5], $currentY, $colWidths[5], $rowHeight), $fmtCenter)
            $currentY += $rowHeight
        }
    }
    $g.DrawLine($linePen, 0, $currentY, $width, $currentY)
    $tableBitmap.Save($tablePngPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose()
    $tableBitmap.Dispose()

    $chartBitmap = New-Object System.Drawing.Bitmap([int]$chartWidth, [int]$chartHeight)
    $g2 = [System.Drawing.Graphics]::FromImage($chartBitmap)
    $g2.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g2.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $g2.FillRectangle($white, 0, 0, $chartWidth, $chartHeight)

    $titleFont = New-Object System.Drawing.Font("Arial", 18, [System.Drawing.FontStyle]::Bold)
    $axisFont = New-Object System.Drawing.Font("Arial", 9.5)
    $labelFont = New-Object System.Drawing.Font("Arial", 8.5)
    $barBrushes = @{
        "Bisection (Core-HBM)" = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#2563eb"))
        "Offloading (top_k = 2)" = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#059669"))
        "Offloading (top_k = 16)" = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#d97706"))
    }
    $gridPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#e5e7eb"))
    $axisPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#374151"), 1.5)

    $g2.DrawString("Normalized Performance vs baseline", $titleFont, $textBrush, 90, 12)
    $g2.DrawString("Metric: baseline runtime / runtime (higher is better)", $axisFont, $textBrush, 90, 38)

    for ($i = 0; $i -lt $tickCount; $i++) {
        $value = $i * ($maxValue / ($tickCount - 1))
        $y = [int]($plotTop + $plotHeight - (($value / $maxValue) * $plotHeight))
        $g2.DrawLine($gridPen, $plotLeft, $y, ($plotLeft + $plotWidth), $y)
        $g2.DrawString(("{0:N1}" -f $value), $axisFont, $textBrush, 48, ($y - 8))
    }

    $g2.DrawLine($axisPen, $plotLeft, $plotTop, $plotLeft, ($plotTop + $plotHeight))
    $g2.DrawLine($axisPen, $plotLeft, ($plotTop + $plotHeight), ($plotLeft + $plotWidth), ($plotTop + $plotHeight))

    for ($i = 0; $i -lt $chartData.Count; $i++) {
        $item = $chartData[$i]
        $centerX = $plotLeft + ($barSlot * $i) + ($barSlot / 2)
        $x = [int]($centerX - ($barWidth / 2))
        $h = if ($null -eq $item.Normalized) { 2 } else { [int](($item.Normalized / $maxValue) * $plotHeight) }
        $y = if ($null -eq $item.Normalized) { $plotTop + $plotHeight - 2 } else { [int]($plotTop + $plotHeight - $h) }
        $brush = if ($item.Present) { $barBrushes[$item.Section] } else { $naBrush }
        $g2.FillRectangle($brush, $x, $y, [int]$barWidth, $h)
        $shortLabel = switch ($item.Routing) {
            "min_oblivious" { "min_obl" }
            "min_adaptive" { "min_adp" }
            "near_min_1hop" { "near1" }
            "near_min_2hop" { "near2" }
            default { $item.Routing }
        }
        $valueLabel = if ($null -eq $item.Normalized) { "N/A" } else { "{0:N3}" -f $item.Normalized }
        $g2.DrawString($valueLabel, $labelFont, $(if ($null -eq $item.Normalized) { $naBrush } else { $textBrush }), ($x - 6), ($y - 16))
        $g2.DrawString($shortLabel, $labelFont, $textBrush, ($x - 2), ($plotTop + $plotHeight + 8))
    }

    for ($i = 1; $i -lt $sections.Count; $i++) {
        $dividerX = [int]($plotLeft + ($barSlot * ($i * 6)))
        $g2.DrawLine($rowPen, $dividerX, $plotTop, $dividerX, ($plotTop + $plotHeight))
    }

    for ($i = 0; $i -lt $sectionNames.Count; $i++) {
        $sx = 110 + ($i * 240)
        $sy = $chartHeight - 42
        $g2.FillRectangle($barBrushes[$sectionNames[$i]], $sx, $sy, 18, 18)
        $g2.DrawString($sectionNames[$i], $axisFont, $textBrush, ($sx + 24), ($sy + 2))
    }

    $chartBitmap.Save($chartPngPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $g2.Dispose()
    $chartBitmap.Dispose()
}

$summaryPath = Join-Path $outputDir "summary.txt"
$summaryLines = New-Object System.Collections.Generic.List[string]
$summaryLines.Add("Generated: $(Get-Date -Format s)")
$summaryLines.Add("Bundle root: $BundleRoot")
$summaryLines.Add("")
$summaryLines.Add("Notes:")
$summaryLines.Add("- Average Saturation columns come from 'Miss link avg saturation' lines in each log.")
$summaryLines.Add("- Normalized performance is baseline runtime / runtime, so values > 1.0 mean faster than baseline.")
$summaryLines.Add("- Missing rows indicate that the expected log file was not found or did not contain a complete summary.")
$summaryLines.Add("- For requested_moe baseline rows, the available baseline logs are ir0.3; offloading routing logs are ir1.0 where present.")
[System.IO.File]::WriteAllLines($summaryPath, $summaryLines)

Write-Output "Wrote:"
Write-Output "  $csvPath"
Write-Output "  $tableSvgPath"
if ($drawingAvailable) { Write-Output "  $tablePngPath" }
Write-Output "  $chartSvgPath"
if ($drawingAvailable) { Write-Output "  $chartPngPath" }
Write-Output "  $summaryPath"
