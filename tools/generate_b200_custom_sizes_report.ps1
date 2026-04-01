param(
    [string]$Root = "C:\Work\Codex\MICRO_Booksim\results\gpu_hbm_symmetric_b200_custom_sizes_ir03_20260401"
)

$ErrorActionPreference = "Stop"

function Escape-Xml {
    param([string]$Value)
    if ($null -eq $Value) { return "" }
    return [System.Security.SecurityElement]::Escape($Value)
}

function Get-LogMetrics {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $content = Get-Content -LiteralPath $Path -Raw

    $runtimeMatch = [regex]::Matches($content, 'Total run time\s+([0-9]+(?:\.[0-9]+)?)')
    $satMatch = [regex]::Matches($content, 'Miss link avg saturation:\s+XBAR_XBAR=([0-9]+(?:\.[0-9]+)?)%\s+XBAR_MC=([0-9]+(?:\.[0-9]+)?)%\s+MC_MC=([0-9]+(?:\.[0-9]+)?)%')

    if ($runtimeMatch.Count -eq 0 -or $satMatch.Count -eq 0) { return $null }

    $runtime = [double]$runtimeMatch[$runtimeMatch.Count - 1].Groups[1].Value
    $sat = $satMatch[$satMatch.Count - 1]
    [pscustomobject]@{
        RuntimeSec = $runtime
        XbarXbar = [double]$sat.Groups[1].Value
        XbarMc = [double]$sat.Groups[2].Value
        McMc = [double]$sat.Groups[3].Value
        Path = $Path
    }
}

function New-Entry {
    param(
        [string]$Size,
        [string]$Routing,
        [string]$Path
    )

    $m = Get-LogMetrics -Path $Path
    [pscustomobject]@{
        Size = $Size
        Routing = $Routing
        RuntimeSec = if ($m) { $m.RuntimeSec } else { $null }
        XbarXbar = if ($m) { $m.XbarXbar } else { $null }
        XbarMc = if ($m) { $m.XbarMc } else { $null }
        McMc = if ($m) { $m.McMc } else { $null }
        Source = if ($m) { $m.Path } else { $Path }
        Present = [bool]$m
    }
}

function Format-Num {
    param($Value, [int]$Decimals = 3)
    if ($null -eq $Value) { return "N/A" }
    return ("{0:N$Decimals}" -f $Value)
}

if (-not (Test-Path -LiteralPath $Root)) {
    throw "Root not found: $Root"
}

$sizes = @("2MiB","4MiB","8MiB","16MiB","32MiB")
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

$entries = @()
foreach ($size in $sizes) {
    $entries += New-Entry -Size $size -Routing "baseline" -Path (Join-Path $Root "$size\Baseline\baseline_ir0.3.txt")
    $entries += New-Entry -Size $size -Routing "fixed_min" -Path (Join-Path $Root "$size\Fabric\fixed_min_ir0.3.txt")
    $entries += New-Entry -Size $size -Routing "min_oblivious" -Path (Join-Path $Root "$size\Fabric\min_oblivious_ir0.3.txt")
    $entries += New-Entry -Size $size -Routing "min_adaptive" -Path (Join-Path $Root "$size\Fabric\min_adaptive_ir0.3.txt")
    $entries += New-Entry -Size $size -Routing "near_min_1hop" -Path (Join-Path $Root "$size\Fabric\near_min_random(k=1)_ir0.3.txt")
    $entries += New-Entry -Size $size -Routing "near_min_2hop" -Path (Join-Path $Root "$size\Fabric\near_min_random(k=2)_ir0.3.txt")
}

$outputDir = Join-Path $Root "analysis_outputs"
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
$stem = "b200_custom_sizes_summary_v1"

$csvPath = Join-Path $outputDir "$stem.csv"
$entries | Select-Object Size, Routing, RuntimeSec, XbarXbar, XbarMc, McMc, Present, Source | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8

# Table SVG
$tableSvgPath = Join-Path $outputDir "$stem`_table.svg"
$tablePngPath = Join-Path $outputDir "$stem`_table.png"
$colWidths = @(90, 160, 140, 120, 120, 120)
$rowHeight = 32
$headerHeight = 60
$tableWidth = ($colWidths | Measure-Object -Sum).Sum
$tableHeight = $headerHeight + ($entries.Count * $rowHeight) + 20
$colX = @()
$acc = 0
foreach ($w in $colWidths) { $colX += $acc; $acc += $w }

$svg = New-Object System.Collections.Generic.List[string]
$svg.Add('<?xml version="1.0" encoding="UTF-8"?>')
$svg.Add("<svg xmlns='http://www.w3.org/2000/svg' width='$tableWidth' height='$tableHeight' viewBox='0 0 $tableWidth $tableHeight'>")
$svg.Add("<style>text { font-family: Arial, sans-serif; fill: #1f2937; } .head { font-size: 16px; font-weight: 700; } .cell { font-size: 13px; } .size { font-size: 14px; font-weight: 700; } .na { fill: #94a3b8; }</style>")
$svg.Add("<rect x='0' y='0' width='$tableWidth' height='$tableHeight' fill='white'/>")
$svg.Add("<rect x='0' y='0' width='$tableWidth' height='$headerHeight' fill='#f3f4f6'/>")
for ($i=0; $i -le $colWidths.Count; $i++) {
    $x = if ($i -eq $colWidths.Count) { $tableWidth } else { $colX[$i] }
    $svg.Add("<line x1='$x' y1='0' x2='$x' y2='$tableHeight' stroke='#d1d5db' stroke-width='1'/>")
}
$svg.Add("<line x1='0' y1='0' x2='$tableWidth' y2='0' stroke='#d1d5db' stroke-width='1'/>")
$svg.Add("<line x1='0' y1='$headerHeight' x2='$tableWidth' y2='$headerHeight' stroke='#d1d5db' stroke-width='1'/>")
$headers = @("Size","Routing","Time taken","Xbar-Xbar","Xbar-MC","MC-MC")
for ($i=0; $i -lt $headers.Count; $i++) {
    $svg.Add("<text x='$($colX[$i] + ($colWidths[$i] / 2))' y='36' text-anchor='middle' class='head'>$($headers[$i])</text>")
}
$y = $headerHeight
foreach ($e in $entries) {
    $svg.Add("<line x1='0' y1='$y' x2='$tableWidth' y2='$y' stroke='#e5e7eb' stroke-width='1'/>")
    $sizeClass = "cell size"
    $cellClass = if ($e.Present) { "cell" } else { "cell na" }
    $svg.Add("<text x='$($colX[0] + ($colWidths[0] / 2))' y='$($y + 21)' text-anchor='middle' class='$sizeClass'>$($e.Size)</text>")
    $svg.Add("<text x='$($colX[1] + 8)' y='$($y + 21)' class='cell'>$([string](Escape-Xml $routingLabel[$e.Routing]))</text>")
    $svg.Add("<text x='$($colX[2] + ($colWidths[2] / 2))' y='$($y + 21)' text-anchor='middle' class='$cellClass'>$(Format-Num $e.RuntimeSec)</text>")
    $svg.Add("<text x='$($colX[3] + ($colWidths[3] / 2))' y='$($y + 21)' text-anchor='middle' class='$cellClass'>$(Format-Num $e.XbarXbar)</text>")
    $svg.Add("<text x='$($colX[4] + ($colWidths[4] / 2))' y='$($y + 21)' text-anchor='middle' class='$cellClass'>$(Format-Num $e.XbarMc)</text>")
    $svg.Add("<text x='$($colX[5] + ($colWidths[5] / 2))' y='$($y + 21)' text-anchor='middle' class='$cellClass'>$(Format-Num $e.McMc)</text>")
    $y += $rowHeight
}
$svg.Add("</svg>")
[System.IO.File]::WriteAllLines($tableSvgPath, $svg)

# Runtime normalized chart
$runtimeSvgPath = Join-Path $outputDir "$stem`_runtime.svg"
$runtimePngPath = Join-Path $outputDir "$stem`_runtime.png"
$satSvgPath = Join-Path $outputDir "$stem`_saturation.svg"
$satPngPath = Join-Path $outputDir "$stem`_saturation.png"

$runtimeData = @()
foreach ($size in $sizes) {
    $baseline = $entries | Where-Object { $_.Size -eq $size -and $_.Routing -eq "baseline" } | Select-Object -First 1
    foreach ($routing in $routingOrder) {
        $row = $entries | Where-Object { $_.Size -eq $size -and $_.Routing -eq $routing } | Select-Object -First 1
        $norm = $null
        if ($baseline -and $baseline.RuntimeSec -and $row.RuntimeSec) { $norm = $baseline.RuntimeSec / $row.RuntimeSec }
        $runtimeData += [pscustomobject]@{
            Size = $size
            Routing = $routing
            Normalized = $norm
            Present = $row.Present
        }
    }
}

function Write-GroupedBarSvg {
    param(
        [string]$Title,
        [string]$Subtitle,
        [array]$Data,
        [string]$ValueProp,
        [double]$YMin,
        [double]$YMax,
        [string]$SvgPath,
        [string]$SectionName
    )

    $width = 1420
    $height = 620
    $plotLeft = 90
    $plotRight = 50
    $plotTop = 60
    $plotBottom = 150
    $plotWidth = $width - $plotLeft - $plotRight
    $plotHeight = $height - $plotTop - $plotBottom
    $tickCount = 5
    $barWidth = 24
    $intraGap = 4
    $groupGap = 20
    $sectionGap = 36
    $itemPerSize = $routingOrder.Count
    $sectionWidth = ($itemPerSize * $barWidth) + (($itemPerSize - 1) * $intraGap)
    $totalWidth = ($sizes.Count * $sectionWidth) + (($sizes.Count - 1) * $sectionGap)
    $xOffset = ($plotWidth - $totalWidth) / 2
    if ($xOffset -lt 0) { $xOffset = 0 }

    $svg = New-Object System.Collections.Generic.List[string]
    $svg.Add('<?xml version="1.0" encoding="UTF-8"?>')
    $svg.Add("<svg xmlns='http://www.w3.org/2000/svg' width='$width' height='$height' viewBox='0 0 $width $height'>")
    $svg.Add("<style>text { font-family: Arial, sans-serif; fill: #1f2937; } .title { font-size: 24px; font-weight: 700; } .axis { font-size: 13px; } .label { font-size: 11px; } .group { font-size: 14px; font-weight: 700; } .legend { font-size: 12px; } .annot { font-size: 12px; font-weight: 700; }</style>")
    $svg.Add("<rect x='0' y='0' width='$width' height='$height' fill='white'/>")
    $svg.Add("<text x='$plotLeft' y='34' class='title'>$([string](Escape-Xml $Title))</text>")
    $svg.Add("<text x='$plotLeft' y='52' class='axis'>$([string](Escape-Xml $Subtitle))</text>")
    for ($i=0; $i -lt $tickCount; $i++) {
        $value = $YMin + ($i * (($YMax - $YMin) / ($tickCount - 1)))
        $y = $plotTop + $plotHeight - ((($value - $YMin) / ($YMax - $YMin)) * $plotHeight)
        $svg.Add("<line x1='$plotLeft' y1='$y' x2='$($plotLeft + $plotWidth)' y2='$y' stroke='#e5e7eb' stroke-width='1'/>")
        $svg.Add("<text x='$($plotLeft - 10)' y='$($y + 4)' text-anchor='end' class='axis'>$("{0:N2}" -f $value)</text>")
    }
    $svg.Add("<line x1='$plotLeft' y1='$plotTop' x2='$plotLeft' y2='$($plotTop + $plotHeight)' stroke='#374151' stroke-width='1.5'/>")
    $svg.Add("<line x1='$plotLeft' y1='$($plotTop + $plotHeight)' x2='$($plotLeft + $plotWidth)' y2='$($plotTop + $plotHeight)' stroke='#374151' stroke-width='1.5'/>")
    if ($SectionName -eq "runtime") {
        $refY = $plotTop + $plotHeight - (((1.0 - $YMin) / ($YMax - $YMin)) * $plotHeight)
        $svg.Add("<line x1='$plotLeft' y1='$refY' x2='$($plotLeft + $plotWidth)' y2='$refY' stroke='#6b7280' stroke-width='1.2' stroke-dasharray='6 4'/>")
    }

    for ($si=0; $si -lt $sizes.Count; $si++) {
        $size = $sizes[$si]
        $startX = $plotLeft + $xOffset + ($si * ($sectionWidth + $sectionGap))
        for ($ri=0; $ri -lt $routingOrder.Count; $ri++) {
            $routing = $routingOrder[$ri]
            $row = $Data | Where-Object { $_.Size -eq $size -and $_.Routing -eq $routing } | Select-Object -First 1
            $x = $startX + ($ri * ($barWidth + $intraGap))
            if ($null -ne $row.$ValueProp) {
                $val = [double]$row.$ValueProp
                $h = (($val - $YMin) / ($YMax - $YMin)) * $plotHeight
                $y = $plotTop + $plotHeight - $h
                $fill = $routingColor[$routing]
                $svg.Add("<rect x='$x' y='$y' width='$barWidth' height='$h' rx='3' fill='$fill' fill-opacity='0.9'/>")
                if ($SectionName -eq "runtime") {
                    $annot = if ($routing -eq "baseline") { "Ref" } else { "+$("{0:N1}" -f (($val - 1.0) * 100.0))%" }
                    $svg.Add("<text x='$($x + ($barWidth / 2))' y='$($y - 8)' text-anchor='middle' class='annot'>$annot</text>")
                }
            } else {
                $svg.Add("<text x='$($x + ($barWidth / 2))' y='$($plotTop + $plotHeight - 8)' text-anchor='middle' class='label' style='font-weight:700; fill:#94a3b8;'>N/A</text>")
            }
            $labelX = $x + ($barWidth / 2)
            $labelY = $plotTop + $plotHeight + 36
            $svg.Add("<text x='$labelX' y='$labelY' text-anchor='middle' transform='rotate(-45 $labelX $labelY)' class='label'>$($routingLabel[$routing])</text>")
        }
        $svg.Add("<text x='$($startX + ($sectionWidth / 2))' y='$($plotTop + $plotHeight + 92)' text-anchor='middle' class='group'>$size</text>")
        if ($si -gt 0) {
            $dividerX = $startX - ($sectionGap / 2)
            $svg.Add("<line x1='$dividerX' y1='$plotTop' x2='$dividerX' y2='$($plotTop + $plotHeight + 100)' stroke='#dbe4f0' stroke-width='1'/>")
        }
    }

    $legendX = $plotLeft + 14
    $legendY = $plotTop + 16
    $legendWidth = 148
    $legendHeight = 110
    $svg.Add("<rect x='$legendX' y='$legendY' width='$legendWidth' height='$legendHeight' rx='8' fill='white' fill-opacity='0.92' stroke='#d1d5db' stroke-width='1'/>")
    for ($i=0; $i -lt $routingOrder.Count; $i++) {
        $ly = $legendY + 17 + ($i * 15)
        $key = $routingOrder[$i]
        $svg.Add("<rect x='$($legendX + 9)' y='$($ly - 8)' width='11' height='11' fill='$($routingColor[$key])'/>")
        $svg.Add("<text x='$($legendX + 28)' y='$ly' class='legend'>$([string](Escape-Xml $routingLabel[$key]))</text>")
    }

    $svg.Add("</svg>")
    [System.IO.File]::WriteAllLines($SvgPath, $svg)
}

Write-GroupedBarSvg -Title "Normalized Runtime vs baseline" -Subtitle "Metric: baseline runtime / runtime. Higher is better." -Data $runtimeData -ValueProp "Normalized" -YMin 0.8 -YMax 1.3 -SvgPath $runtimeSvgPath -SectionName "runtime"

$satData = @()
foreach ($e in $entries) {
    $satData += [pscustomobject]@{ Size = $e.Size; Routing = $e.Routing; Metric = "Xbar-Xbar"; Value = $e.XbarXbar; Present = $e.Present }
    $satData += [pscustomobject]@{ Size = $e.Size; Routing = $e.Routing; Metric = "Xbar-MC"; Value = $e.XbarMc; Present = $e.Present }
    $satData += [pscustomobject]@{ Size = $e.Size; Routing = $e.Routing; Metric = "MC-MC"; Value = $e.McMc; Present = $e.Present }
}

function Write-SaturationSvg {
    param([array]$Data, [string]$SvgPath)
    $width = 1420
    $height = 860
    $panelHeight = 220
    $panelGap = 40
    $plotLeft = 90
    $plotRight = 40
    $plotTop = 60
    $plotWidth = $width - $plotLeft - $plotRight
    $metrics = @("Xbar-Xbar","Xbar-MC","MC-MC")
    $svg = New-Object System.Collections.Generic.List[string]
    $svg.Add('<?xml version="1.0" encoding="UTF-8"?>')
    $svg.Add("<svg xmlns='http://www.w3.org/2000/svg' width='$width' height='$height' viewBox='0 0 $width $height'>")
    $svg.Add("<style>text { font-family: Arial, sans-serif; fill: #1f2937; } .title { font-size: 24px; font-weight: 700; } .axis { font-size: 12px; } .legend { font-size: 12px; } .panel { font-size: 15px; font-weight: 700; }</style>")
    $svg.Add("<rect x='0' y='0' width='$width' height='$height' fill='white'/>")
    $svg.Add("<text x='$plotLeft' y='34' class='title'>Average Saturation by Link Type</text>")
    $svg.Add("<text x='$plotLeft' y='52' class='axis'>Completed logs only. Missing runs are skipped.</text>")
    $xPositions = @{}
    for ($i=0; $i -lt $sizes.Count; $i++) {
        $xPositions[$sizes[$i]] = $plotLeft + 70 + ($i * 220)
    }
    for ($mi=0; $mi -lt $metrics.Count; $mi++) {
        $metric = $metrics[$mi]
        $panelTop = $plotTop + ($mi * ($panelHeight + $panelGap))
        $panelBottom = $panelTop + $panelHeight
        $panelData = @($Data | Where-Object { $_.Metric -eq $metric -and $null -ne $_.Value })
        $maxVal = if ($panelData.Count -gt 0) { [Math]::Ceiling((($panelData | Measure-Object -Property Value -Maximum).Maximum + 2) / 5) * 5 } else { 5 }
        if ($maxVal -lt 5) { $maxVal = 5 }
        $svg.Add("<text x='$plotLeft' y='$($panelTop - 10)' class='panel'>$metric</text>")
        for ($t=0; $t -lt 5; $t++) {
            $value = $t * ($maxVal / 4)
            $y = $panelBottom - (($value / $maxVal) * $panelHeight)
            $svg.Add("<line x1='$plotLeft' y1='$y' x2='$($plotLeft + $plotWidth)' y2='$y' stroke='#e5e7eb' stroke-width='1'/>")
            $svg.Add("<text x='$($plotLeft - 10)' y='$($y + 4)' text-anchor='end' class='axis'>$("{0:N0}" -f $value)%</text>")
        }
        $svg.Add("<line x1='$plotLeft' y1='$panelTop' x2='$plotLeft' y2='$panelBottom' stroke='#374151' stroke-width='1.2'/>")
        $svg.Add("<line x1='$plotLeft' y1='$panelBottom' x2='$($plotLeft + $plotWidth)' y2='$panelBottom' stroke='#374151' stroke-width='1.2'/>")

        foreach ($routing in $routingOrder) {
            $points = @()
            foreach ($size in $sizes) {
                $row = $Data | Where-Object { $_.Metric -eq $metric -and $_.Routing -eq $routing -and $_.Size -eq $size } | Select-Object -First 1
                if ($row -and $null -ne $row.Value) {
                    $x = $xPositions[$size]
                    $y = $panelBottom - (([double]$row.Value / $maxVal) * $panelHeight)
                    $points += "$x,$y"
                }
            }
            if ($points.Count -ge 2) {
                $svg.Add("<polyline points='$($points -join " ")' fill='none' stroke='$($routingColor[$routing])' stroke-width='2.2'/>")
            }
            foreach ($size in $sizes) {
                $row = $Data | Where-Object { $_.Metric -eq $metric -and $_.Routing -eq $routing -and $_.Size -eq $size } | Select-Object -First 1
                if ($row -and $null -ne $row.Value) {
                    $x = $xPositions[$size]
                    $y = $panelBottom - (([double]$row.Value / $maxVal) * $panelHeight)
                    $svg.Add("<circle cx='$x' cy='$y' r='4' fill='$($routingColor[$routing])'/>")
                }
            }
        }
        foreach ($size in $sizes) {
            $svg.Add("<text x='$($xPositions[$size])' y='$($panelBottom + 20)' text-anchor='middle' class='axis'>$size</text>")
        }
    }
    $legendX = $plotLeft + $plotWidth - 150
    $legendY = $plotTop + 10
    $legendWidth = 140
    $legendHeight = 110
    $svg.Add("<rect x='$legendX' y='$legendY' width='$legendWidth' height='$legendHeight' rx='8' fill='white' fill-opacity='0.92' stroke='#d1d5db' stroke-width='1'/>")
    for ($i=0; $i -lt $routingOrder.Count; $i++) {
        $ly = $legendY + 17 + ($i * 15)
        $key = $routingOrder[$i]
        $svg.Add("<line x1='$($legendX + 10)' y1='$($ly - 3)' x2='$($legendX + 24)' y2='$($ly - 3)' stroke='$($routingColor[$key])' stroke-width='2.2'/>")
        $svg.Add("<circle cx='$($legendX + 17)' cy='$($ly - 3)' r='3' fill='$($routingColor[$key])'/>")
        $svg.Add("<text x='$($legendX + 32)' y='$ly' class='legend'>$([string](Escape-Xml $routingLabel[$key]))</text>")
    }
    $svg.Add("</svg>")
    [System.IO.File]::WriteAllLines($SvgPath, $svg)
}

Write-SaturationSvg -Data $satData -SvgPath $satSvgPath

$drawingAvailable = $true
try { Add-Type -AssemblyName System.Drawing } catch { $drawingAvailable = $false }

if ($drawingAvailable) {
    $textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#1f2937"))
    $naBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#94a3b8"))
    $gridPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#e5e7eb"))
    $linePen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#d1d5db"))
    $axisPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#374151"), 1.2)
    $refPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#6b7280"), 1.2)
    $refPen.DashPattern = @(6,4)
    $headFont = New-Object System.Drawing.Font("Arial", 12, [System.Drawing.FontStyle]::Bold)
    $cellFont = New-Object System.Drawing.Font("Arial", 9.5)
    $smallFont = New-Object System.Drawing.Font("Arial", 8.5)
    $titleFont = New-Object System.Drawing.Font("Arial", 18, [System.Drawing.FontStyle]::Bold)
    $subFont = New-Object System.Drawing.Font("Arial", 9.5)
    $annotFont = New-Object System.Drawing.Font("Arial", 8.8, [System.Drawing.FontStyle]::Bold)
    $groupFont = New-Object System.Drawing.Font("Arial", 10.5, [System.Drawing.FontStyle]::Bold)
    $fmtCenter = New-Object System.Drawing.StringFormat
    $fmtCenter.Alignment = [System.Drawing.StringAlignment]::Center
    $fmtCenter.LineAlignment = [System.Drawing.StringAlignment]::Center

    $tableBmp = New-Object System.Drawing.Bitmap([int]$tableWidth, [int]$tableHeight)
    $tg = [System.Drawing.Graphics]::FromImage($tableBmp)
    $tg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $tg.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $tg.Clear([System.Drawing.Color]::White)
    $tg.FillRectangle((New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#f3f4f6"))), 0, 0, $tableWidth, $headerHeight)
    for ($i=0; $i -le $colWidths.Count; $i++) {
        $x = if ($i -eq $colWidths.Count) { $tableWidth } else { $colX[$i] }
        $tg.DrawLine($linePen, $x, 0, $x, $tableHeight)
    }
    $tg.DrawLine($linePen, 0, 0, $tableWidth, 0)
    $tg.DrawLine($linePen, 0, $headerHeight, $tableWidth, $headerHeight)
    for ($i=0; $i -lt $headers.Count; $i++) {
        $tg.DrawString($headers[$i], $headFont, $textBrush, [System.Drawing.RectangleF]::new($colX[$i], 8, $colWidths[$i], 36), $fmtCenter)
    }
    $yy = $headerHeight
    foreach ($e in $entries) {
        $tg.DrawLine($gridPen, 0, $yy, $tableWidth, $yy)
        $tg.DrawString($e.Size, $cellFont, $textBrush, [System.Drawing.RectangleF]::new($colX[0], $yy, $colWidths[0], $rowHeight), $fmtCenter)
        $sf = New-Object System.Drawing.StringFormat
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $tg.DrawString($routingLabel[$e.Routing], $cellFont, $textBrush, [System.Drawing.RectangleF]::new($colX[1] + 6, $yy, $colWidths[1] - 12, $rowHeight), $sf)
        $brush = if ($e.Present) { $textBrush } else { $naBrush }
        $tg.DrawString((Format-Num $e.RuntimeSec), $cellFont, $brush, [System.Drawing.RectangleF]::new($colX[2], $yy, $colWidths[2], $rowHeight), $fmtCenter)
        $tg.DrawString((Format-Num $e.XbarXbar), $cellFont, $brush, [System.Drawing.RectangleF]::new($colX[3], $yy, $colWidths[3], $rowHeight), $fmtCenter)
        $tg.DrawString((Format-Num $e.XbarMc), $cellFont, $brush, [System.Drawing.RectangleF]::new($colX[4], $yy, $colWidths[4], $rowHeight), $fmtCenter)
        $tg.DrawString((Format-Num $e.McMc), $cellFont, $brush, [System.Drawing.RectangleF]::new($colX[5], $yy, $colWidths[5], $rowHeight), $fmtCenter)
        $yy += $rowHeight
    }
    $tableBmp.Save($tablePngPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $tg.Dispose(); $tableBmp.Dispose()

    $runtimeBmp = New-Object System.Drawing.Bitmap(1420, 620)
    $rg = [System.Drawing.Graphics]::FromImage($runtimeBmp)
    $rg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $rg.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $rg.Clear([System.Drawing.Color]::White)
    $plotLeft = 90; $plotRight = 50; $plotTop = 60; $plotBottom = 150
    $plotWidth = 1420 - $plotLeft - $plotRight; $plotHeight = 620 - $plotTop - $plotBottom
    $tickCount = 5; $barWidth = 24; $intraGap = 4; $sectionGap = 36
    $sectionWidth = ($routingOrder.Count * $barWidth) + (($routingOrder.Count - 1) * $intraGap)
    $totalWidth = ($sizes.Count * $sectionWidth) + (($sizes.Count - 1) * $sectionGap)
    $xOffset = ($plotWidth - $totalWidth) / 2; if ($xOffset -lt 0) { $xOffset = 0 }
    $rg.DrawString("Normalized Runtime vs baseline", $titleFont, $textBrush, 90, 12)
    $rg.DrawString("Metric: baseline runtime / runtime. Higher is better.", $subFont, $textBrush, 90, 38)
    for ($i=0; $i -lt $tickCount; $i++) {
        $value = 0.8 + ($i * ((1.3 - 0.8)/($tickCount - 1)))
        $y = $plotTop + $plotHeight - ((($value - 0.8) / 0.5) * $plotHeight)
        $rg.DrawLine($gridPen, $plotLeft, $y, ($plotLeft + $plotWidth), $y)
        $rg.DrawString(("{0:N2}" -f $value), $smallFont, $textBrush, 40, ($y - 8))
    }
    $rg.DrawLine($axisPen, $plotLeft, $plotTop, $plotLeft, ($plotTop + $plotHeight))
    $rg.DrawLine($axisPen, $plotLeft, ($plotTop + $plotHeight), ($plotLeft + $plotWidth), ($plotTop + $plotHeight))
    $refY = $plotTop + $plotHeight - (((1.0 - 0.8) / 0.5) * $plotHeight)
    $rg.DrawLine($refPen, $plotLeft, $refY, ($plotLeft + $plotWidth), $refY)
    for ($si=0; $si -lt $sizes.Count; $si++) {
        $startX = $plotLeft + $xOffset + ($si * ($sectionWidth + $sectionGap))
        for ($ri=0; $ri -lt $routingOrder.Count; $ri++) {
            $routing = $routingOrder[$ri]
            $row = $runtimeData | Where-Object { $_.Size -eq $sizes[$si] -and $_.Routing -eq $routing } | Select-Object -First 1
            $x = [int]($startX + ($ri * ($barWidth + $intraGap)))
            if ($null -ne $row.Normalized) {
                $val = [double]$row.Normalized
                $h = [int]((($val - 0.8) / 0.5) * $plotHeight)
                $y = [int]($plotTop + $plotHeight - $h)
                $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColor[$routing]))
                $rg.FillRectangle($brush, $x, $y, $barWidth, $h)
                $annot = if ($routing -eq "baseline") { "Ref" } else { "+$("{0:N1}" -f (($val - 1.0) * 100.0))%" }
                $rg.DrawString($annot, $annotFont, $textBrush, [System.Drawing.RectangleF]::new($x - 12, $y - 16, $barWidth + 24, 12), $fmtCenter)
            } else {
                $rg.DrawString("N/A", $smallFont, $naBrush, [System.Drawing.RectangleF]::new($x - 6, ($plotTop + $plotHeight - 18), $barWidth + 12, 12), $fmtCenter)
            }
            $state = $rg.Save()
            $rg.TranslateTransform(($x + ($barWidth / 2)), ($plotTop + $plotHeight + 34))
            $rg.RotateTransform(-45)
            $rg.DrawString($routingLabel[$routing], $smallFont, $textBrush, [System.Drawing.RectangleF]::new(-18, -6, 36, 12), $fmtCenter)
            $rg.Restore($state)
        }
        if ($si -gt 0) {
            $dividerX = [int]($startX - ($sectionGap / 2))
            $rg.DrawLine((New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#dbe4f0"),1)), $dividerX, $plotTop, $dividerX, ($plotTop + $plotHeight + 90))
        }
        $rg.DrawString($sizes[$si], $groupFont, $textBrush, [System.Drawing.RectangleF]::new($startX, ($plotTop + $plotHeight + 80), $sectionWidth, 18), $fmtCenter)
    }
    $runtimeBmp.Save($runtimePngPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $rg.Dispose(); $runtimeBmp.Dispose()

    $satBmp = New-Object System.Drawing.Bitmap(1420, 860)
    $sg = [System.Drawing.Graphics]::FromImage($satBmp)
    $sg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $sg.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $sg.Clear([System.Drawing.Color]::White)
    $panelHeight = 220; $panelGap = 40; $plotLeft = 90; $plotRight = 40; $plotTop = 60
    $plotWidth = 1420 - $plotLeft - $plotRight; $metrics = @("Xbar-Xbar","Xbar-MC","MC-MC")
    $sg.DrawString("Average Saturation by Link Type", $titleFont, $textBrush, 90, 12)
    $sg.DrawString("Completed logs only. Missing runs are skipped.", $subFont, $textBrush, 90, 38)
    $xPositions = @{}; for ($i=0; $i -lt $sizes.Count; $i++) { $xPositions[$sizes[$i]] = $plotLeft + 70 + ($i * 220) }
    for ($mi=0; $mi -lt $metrics.Count; $mi++) {
        $metric = $metrics[$mi]; $panelTop = $plotTop + ($mi * ($panelHeight + $panelGap)); $panelBottom = $panelTop + $panelHeight
        $panelData = @($satData | Where-Object { $_.Metric -eq $metric -and $null -ne $_.Value })
        $maxVal = if ($panelData.Count -gt 0) { [Math]::Ceiling((($panelData | Measure-Object -Property Value -Maximum).Maximum + 2) / 5) * 5 } else { 5 }
        if ($maxVal -lt 5) { $maxVal = 5 }
        $sg.DrawString($metric, $groupFont, $textBrush, 90, ($panelTop - 16))
        for ($t=0; $t -lt 5; $t++) {
            $value = $t * ($maxVal / 4)
            $y = $panelBottom - (($value / $maxVal) * $panelHeight)
            $sg.DrawLine($gridPen, $plotLeft, $y, ($plotLeft + $plotWidth), $y)
            $sg.DrawString((("{0:N0}" -f $value) + "%"), $smallFont, $textBrush, 34, ($y - 8))
        }
        $sg.DrawLine($axisPen, $plotLeft, $panelTop, $plotLeft, $panelBottom)
        $sg.DrawLine($axisPen, $plotLeft, $panelBottom, ($plotLeft + $plotWidth), $panelBottom)
        foreach ($routing in $routingOrder) {
            $points = New-Object System.Collections.Generic.List[System.Drawing.PointF]
            foreach ($size in $sizes) {
                $row = $satData | Where-Object { $_.Metric -eq $metric -and $_.Routing -eq $routing -and $_.Size -eq $size } | Select-Object -First 1
                if ($row -and $null -ne $row.Value) {
                    $points.Add([System.Drawing.PointF]::new([single]$xPositions[$size], [single]($panelBottom - (([double]$row.Value / $maxVal) * $panelHeight))))
                }
            }
            if ($points.Count -ge 2) {
                $pen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml($routingColor[$routing]), 2.2)
                $sg.DrawLines($pen, $points.ToArray())
            }
            foreach ($pt in $points) {
                $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColor[$routing]))
                $sg.FillEllipse($brush, ($pt.X - 4), ($pt.Y - 4), 8, 8)
            }
        }
        foreach ($size in $sizes) {
            $sg.DrawString($size, $smallFont, $textBrush, [System.Drawing.RectangleF]::new($xPositions[$size]-25, $panelBottom + 8, 50, 12), $fmtCenter)
        }
    }
    $satBmp.Save($satPngPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $sg.Dispose(); $satBmp.Dispose()
}

$summaryPath = Join-Path $outputDir "$stem.txt"
$summary = @(
    "Generated: $(Get-Date -Format s)"
    "Root: $Root"
    "Time taken and miss-link average saturation were parsed from log summaries."
    "32MiB has baseline/fixed_min/min_oblivious/min_adaptive available; near_min routings are marked N/A."
)
[System.IO.File]::WriteAllLines($summaryPath, $summary)

Write-Output "Wrote:"
Write-Output "  $csvPath"
Write-Output "  $tableSvgPath"
if ($drawingAvailable) { Write-Output "  $tablePngPath" }
Write-Output "  $runtimeSvgPath"
if ($drawingAvailable) { Write-Output "  $runtimePngPath" }
Write-Output "  $satSvgPath"
if ($drawingAvailable) { Write-Output "  $satPngPath" }
Write-Output "  $summaryPath"
