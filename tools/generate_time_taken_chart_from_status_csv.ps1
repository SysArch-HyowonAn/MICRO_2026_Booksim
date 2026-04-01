param(
    [string]$CsvPath = "C:\Work\Codex\MICRO_Booksim\results\compare_256mib_bundle_20260401\compare_256mib_bundle_status.csv"
)

$ErrorActionPreference = "Stop"

function Escape-Xml {
    param([string]$Value)
    if ($null -eq $Value) { return "" }
    return [System.Security.SecurityElement]::Escape($Value)
}

if (-not (Test-Path -LiteralPath $CsvPath)) {
    throw "CSV not found: $CsvPath"
}

$rows = Import-Csv -LiteralPath $CsvPath
$bundleRoot = Split-Path -Parent $CsvPath
$outputDir = Join-Path $bundleRoot "analysis_outputs"
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null

$routingOrder = @("baseline", "fixed_min", "min_oblivious", "min_adaptive", "near_min_1hop", "near_min_2hop")
$routingLabelMap = @{
    "baseline" = "baseline"
    "fixed_min" = "fixed_min"
    "min_oblivious" = "min_obl"
    "min_adaptive" = "min_adp"
    "near_min_1hop" = "near1"
    "near_min_2hop" = "near2"
}
$routingColorMap = @{
    "baseline" = "#1f77b4"
    "fixed_min" = "#8c564b"
    "min_oblivious" = "#ff7f0e"
    "min_adaptive" = "#2ca02c"
    "near_min_1hop" = "#9467bd"
    "near_min_2hop" = "#7f7f7f"
}

function Normalize-Routing {
    param($routing, $nearMinK)
    if ($routing -eq "near_min_random") {
        if ([string]$nearMinK -eq "1") { return "near_min_1hop" }
        if ([string]$nearMinK -eq "2") { return "near_min_2hop" }
    }
    return $routing
}

function Get-DoneRow {
    param(
        [object[]]$Rows,
        [scriptblock]$Predicate
    )
    return $Rows | Where-Object {
        $rowStatus = if ($_.PSObject.Properties.Name -contains "status") { $_.status } else { "done" }
        $rowStatus -eq "done" -and (& $Predicate $_)
    } | Select-Object -First 1
}

function Get-AnyRow {
    param(
        [object[]]$Rows,
        [scriptblock]$Predicate
    )
    return $Rows | Where-Object { & $Predicate $_ } | Select-Object -First 1
}

$sections = @()

# Bisection section: keep the existing single-group representation.
$bisectionBaseline = Get-DoneRow -Rows $rows -Predicate {
    param($r)
    $r.bundle -eq "gpu_hbm_symmetric" -and
    $r.workload -eq "Core_HBM_Symmetric_256MiB" -and
    $r.scenario -eq "Baseline" -and
    $r.routing -eq "baseline"
}

$bisectionBars = @()
if ($bisectionBaseline) {
    $baselineTime = [double]$bisectionBaseline.time_taken
    foreach ($routingKey in $routingOrder) {
        $match = $null
        if ($routingKey -eq "baseline") {
            $match = $bisectionBaseline
        } else {
            $match = Get-DoneRow -Rows $rows -Predicate {
                param($r)
                $normalizedRouting = Normalize-Routing $r.routing $r.near_min_k
                $r.bundle -eq "gpu_hbm_symmetric" -and
                $r.workload -eq "Core_HBM_Symmetric_256MiB" -and
                $r.scenario -eq "Fabric" -and
                $normalizedRouting -eq $routingKey
            }
        }

        if ($match) {
            $timeTaken = [double]$match.time_taken
            $bisectionBars += [pscustomobject]@{
                Section = "Core-HBM (Bisection)"
                Group = ""
                Routing = $routingKey
                TimeTaken = $timeTaken
                Normalized = $baselineTime / $timeTaken
                ImprovementPct = (($baselineTime / $timeTaken) - 1.0) * 100.0
                Status = "done"
            }
        }
    }
}

$sections += [pscustomobject]@{
    Name = "Core-HBM (Bisection)"
    Groups = @(
        [pscustomobject]@{
            Name = ""
            Bars = $bisectionBars
        }
    )
}

foreach ($topk in @("2", "16")) {
    $baselineRow = Get-DoneRow -Rows $rows -Predicate {
        param($r)
        $r.bundle -eq "requested_moe" -and
        $r.topk -eq $topk -and
        $r.scenario -eq "Baseline" -and
        $r.routing -eq "baseline"
    }

    if (-not $baselineRow) { continue }
    $baselineTime = [double]$baselineRow.time_taken

    $groups = @()

    $baselineBars = @(
        [pscustomobject]@{
            Section = "HBM-HBM (top-k=$topk)"
            Group = "Baseline"
            Routing = "baseline"
            TimeTaken = $baselineTime
            Normalized = 1.0
            ImprovementPct = 0.0
            Status = "done"
        }
    )
    $groups += [pscustomobject]@{ Name = "Baseline"; Bars = $baselineBars }

    foreach ($scenarioName in @("Fabric", "Offloading")) {
        $scenarioBars = @()
        foreach ($routingKey in $routingOrder | Where-Object { $_ -ne "baseline" }) {
            $match = Get-DoneRow -Rows $rows -Predicate {
                param($r)
                $normalizedRouting = Normalize-Routing $r.routing $r.near_min_k
                $r.bundle -eq "requested_moe" -and
                $r.topk -eq $topk -and
                $r.scenario -eq $scenarioName -and
                $normalizedRouting -eq $routingKey
            }

            if ($match) {
                $timeTaken = [double]$match.time_taken
                $scenarioBars += [pscustomobject]@{
                    Section = "HBM-HBM (top-k=$topk)"
                    Group = $scenarioName
                    Routing = $routingKey
                    TimeTaken = $timeTaken
                    Normalized = $baselineTime / $timeTaken
                    ImprovementPct = (($baselineTime / $timeTaken) - 1.0) * 100.0
                    Status = "done"
                }
            } else {
                $anyRow = Get-AnyRow -Rows $rows -Predicate {
                    param($r)
                    $normalizedRouting = Normalize-Routing $r.routing $r.near_min_k
                    $r.bundle -eq "requested_moe" -and
                    $r.topk -eq $topk -and
                    $r.scenario -eq $scenarioName -and
                    $normalizedRouting -eq $routingKey
                }
                $scenarioBars += [pscustomobject]@{
                    Section = "HBM-HBM (top-k=$topk)"
                    Group = $scenarioName
                    Routing = $routingKey
                    TimeTaken = $null
                    Normalized = $null
                    ImprovementPct = $null
                    Status = if ($anyRow -and $anyRow.status) { $anyRow.status } else { "on_going" }
                }
            }
        }
        $groups += [pscustomobject]@{ Name = $scenarioName; Bars = $scenarioBars }
    }

    $sections += [pscustomobject]@{
        Name = "HBM-HBM (top-k=$topk)"
        Groups = $groups
    }
}

$flatBars = @()
foreach ($section in $sections) {
    foreach ($group in $section.Groups) {
        foreach ($bar in $group.Bars) {
            $flatBars += $bar
        }
    }
}

$inputName = [System.IO.Path]::GetFileNameWithoutExtension($CsvPath)
$fileStem = "${inputName}_normalized_performance_v1"
$chartDataCsvPath = Join-Path $outputDir "$fileStem.csv"
$flatBars | Select-Object Section, Group, Routing, TimeTaken, Normalized, ImprovementPct, Status | Export-Csv -LiteralPath $chartDataCsvPath -NoTypeInformation -Encoding UTF8

$chartSvgPath = Join-Path $outputDir "$fileStem.svg"
$chartPngPath = Join-Path $outputDir "$fileStem.png"
$summaryPath = Join-Path $outputDir "$fileStem.txt"

$chartWidth = 1420
$chartHeight = 640
$plotLeft = 90
$plotRight = 60
$plotTop = 60
$plotBottom = 170
$plotWidth = $chartWidth - $plotLeft - $plotRight
$plotHeight = $chartHeight - $plotTop - $plotBottom

$validBars = @($flatBars | Where-Object { $null -ne $_.Normalized })
$maxObserved = ($validBars | Measure-Object -Property Normalized -Maximum).Maximum
$yMin = 0.8
$yMaxMain = 1.65
$tickCount = 5

$barWidth = 34
$intraGap = 6
$groupGap = 24
$sectionGap = 60

$breakVisibleTop = 1.56
$brokenBars = @($flatBars | Where-Object { $null -ne $_.Normalized -and $_.Normalized -gt $yMaxMain })
$brokenValueMin = if ($brokenBars.Count -gt 0) { ($brokenBars | Measure-Object -Property Normalized -Minimum).Minimum } else { $yMaxMain }
$brokenValueMax = if ($brokenBars.Count -gt 0) { ($brokenBars | Measure-Object -Property Normalized -Maximum).Maximum } else { $yMaxMain + 0.2 }
if ($brokenValueMax -le $brokenValueMin) { $brokenValueMax = $brokenValueMin + 0.2 }
$upperStubTopY = $plotTop + 12
$upperStubBottomY = $plotTop + 64
$waveCenterY = $plotTop + 92


$sectionLayouts = @()
$currentX = $plotLeft
foreach ($section in $sections) {
    $sectionStart = $currentX
    $groupLayouts = @()
    foreach ($group in $section.Groups) {
        $bars = @($group.Bars)
        $groupWidth = ($bars.Count * $barWidth) + (([Math]::Max(0, $bars.Count - 1)) * $intraGap)
        $groupLayouts += [pscustomobject]@{
            Name = $group.Name
            Bars = $bars
            StartX = $currentX
            Width = $groupWidth
        }
        $currentX += $groupWidth + $groupGap
    }
    if ($groupLayouts.Count -gt 0) {
        $currentX -= $groupGap
    }
    $sectionEnd = $currentX
    $sectionWidth = $sectionEnd - $sectionStart
    $groupOffset = 0
    if ($section.Name -eq "Core-HBM (Bisection)") {
        if ($sectionWidth -lt 320) {
            $groupOffset = (320 - $sectionWidth) / 2
        } else {
            $groupOffset = 8
        }
    } else {
        $groupOffset = 10
    }
    if ($groupOffset -ne 0) {
        $shiftedGroups = @()
        foreach ($gl in $groupLayouts) {
            $shiftedGroups += [pscustomobject]@{
                Name = $gl.Name
                Bars = $gl.Bars
                StartX = $gl.StartX + $groupOffset
                Width = $gl.Width
            }
        }
        $groupLayouts = $shiftedGroups
        $sectionStart += $groupOffset
        $sectionEnd += $groupOffset
    }
    $sectionLayouts += [pscustomobject]@{
        Name = $section.Name
        StartX = $sectionStart
        EndX = $sectionEnd
        Groups = $groupLayouts
    }
    $currentX += $sectionGap
}
$usedPlotWidth = $currentX - $plotLeft - $sectionGap
$xOffset = ($plotWidth - $usedPlotWidth) / 2
if ($xOffset -lt 0) { $xOffset = 0 }

$svg = New-Object System.Collections.Generic.List[string]
$svg.Add('<?xml version="1.0" encoding="UTF-8"?>')
$svg.Add("<svg xmlns='http://www.w3.org/2000/svg' width='$chartWidth' height='$chartHeight' viewBox='0 0 $chartWidth $chartHeight'>")
$svg.Add("<style>text { font-family: Arial, sans-serif; fill: #1f2937; } .title { font-size: 24px; font-weight: 700; } .axis { font-size: 13px; } .label { font-size: 12px; } .annot { font-size: 15px; font-weight: 700; } .legend { font-size: 12px; } .group { font-size: 12px; font-weight: 700; } .section { font-size: 16px; font-weight: 700; }</style>")
$svg.Add("<rect x='0' y='0' width='$chartWidth' height='$chartHeight' fill='white'/>")
$svg.Add("<text x='$plotLeft' y='34' class='title'>Normalized Performance from status.csv (time_taken)</text>")
$svg.Add("<text x='$plotLeft' y='52' class='axis'>Metric: baseline time_taken / time_taken. Missing or not_started results are shown as N/A.</text>")

for ($i = 0; $i -lt $tickCount; $i++) {
    $value = $yMin + ($i * (($yMaxMain - $yMin) / ($tickCount - 1)))
    $y = $plotTop + $plotHeight - ((($value - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
    $svg.Add("<line x1='$plotLeft' y1='$y' x2='$($plotLeft + $plotWidth)' y2='$y' stroke='#e5e7eb' stroke-width='1'/>")
    $svg.Add("<text x='$($plotLeft - 10)' y='$($y + 4)' text-anchor='end' class='axis'>$("{0:N1}" -f $value)</text>")
}
$svg.Add("<line x1='$plotLeft' y1='$plotTop' x2='$plotLeft' y2='$($plotTop + $plotHeight)' stroke='#374151' stroke-width='1.5'/>")
$svg.Add("<line x1='$plotLeft' y1='$($plotTop + $plotHeight)' x2='$($plotLeft + $plotWidth)' y2='$($plotTop + $plotHeight)' stroke='#374151' stroke-width='1.5'/>")
$baselineY = $plotTop + $plotHeight - (((1.0 - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
$svg.Add("<line x1='$plotLeft' y1='$baselineY' x2='$($plotLeft + $plotWidth)' y2='$baselineY' stroke='#6b7280' stroke-width='1.5' stroke-dasharray='6 4'/>")

for ($si = 1; $si -lt $sectionLayouts.Count; $si++) {
    $dividerX = $sectionLayouts[$si].StartX + $xOffset - ($sectionGap / 2)
    $svg.Add("<line x1='$dividerX' y1='$plotTop' x2='$dividerX' y2='$($plotTop + $plotHeight + 118)' stroke='#dbe4f0' stroke-width='1'/>")
}

foreach ($sectionLayout in $sectionLayouts) {
    $sectionStart = $sectionLayout.StartX + $xOffset
    $sectionEnd = $sectionLayout.EndX + $xOffset
    foreach ($groupLayout in $sectionLayout.Groups) {
        $groupStart = $groupLayout.StartX + $xOffset
        $bars = @($groupLayout.Bars)
        for ($i = 0; $i -lt $bars.Count; $i++) {
            $bar = $bars[$i]
            $x = $groupStart + ($i * ($barWidth + $intraGap))
            if ($null -ne $bar.Normalized) {
                $fill = $routingColorMap[$bar.Routing]
                $opacity = if ($bar.Routing -eq "baseline") { "0.55" } else { "0.9" }
                $annot = if ($bar.Routing -eq "baseline") { "Ref" } else { "+$("{0:N1}" -f $bar.ImprovementPct)%" }
                if ($bar.Normalized -gt $yMaxMain) {
                    $lowerH = (($breakVisibleTop - $yMin) / ($yMaxMain - $yMin)) * $plotHeight
                    $lowerY = $plotTop + $plotHeight - $lowerH
                    $upperRatio = ($bar.Normalized - $brokenValueMin) / ($brokenValueMax - $brokenValueMin)
                    $upperRatio = [Math]::Max(0.0, [Math]::Min(1.0, $upperRatio))
                    $upperH = 34 + ($upperRatio * 42)
                    $upperY = $upperStubBottomY - $upperH
                    $svg.Add("<rect x='$x' y='$lowerY' width='$barWidth' height='$lowerH' rx='4' fill='$fill' fill-opacity='$opacity'/>")
                    $svg.Add("<rect x='$x' y='$upperY' width='$barWidth' height='$upperH' rx='4' fill='$fill' fill-opacity='$opacity'/>")
                    $svg.Add("<path d='M $($x - 4) $($waveCenterY - 10) C $($x + 7) $($waveCenterY - 1), $($x + 23) $($waveCenterY - 1), $($x + $barWidth + 4) $($waveCenterY - 10)' fill='none' stroke='white' stroke-width='10' stroke-linecap='round'/>")
                    $svg.Add("<path d='M $($x - 4) $($waveCenterY + 4) C $($x + 7) $($waveCenterY + 13), $($x + 23) $($waveCenterY + 13), $($x + $barWidth + 4) $($waveCenterY + 4)' fill='none' stroke='white' stroke-width='10' stroke-linecap='round'/>")
                    $svg.Add("<path d='M $($x - 4) $($waveCenterY - 10) C $($x + 7) $($waveCenterY - 1), $($x + 23) $($waveCenterY - 1), $($x + $barWidth + 4) $($waveCenterY - 10)' fill='none' stroke='#475569' stroke-width='1.6' stroke-linecap='round'/>")
                    $svg.Add("<path d='M $($x - 4) $($waveCenterY + 4) C $($x + 7) $($waveCenterY + 13), $($x + 23) $($waveCenterY + 13), $($x + $barWidth + 4) $($waveCenterY + 4)' fill='none' stroke='#475569' stroke-width='1.6' stroke-linecap='round'/>")
                    $svg.Add("<text x='$($x + ($barWidth / 2))' y='$($upperY - 10)' text-anchor='middle' class='annot'>$annot</text>")
                } else {
                    $h = (($bar.Normalized - $yMin) / ($yMaxMain - $yMin)) * $plotHeight
                    $y = $plotTop + $plotHeight - $h
                    $svg.Add("<rect x='$x' y='$y' width='$barWidth' height='$h' rx='4' fill='$fill' fill-opacity='$opacity'/>")
                    $svg.Add("<text x='$($x + ($barWidth / 2))' y='$($y - 10)' text-anchor='middle' class='annot'>$annot</text>")
                }
            } else {
                $svg.Add("<text x='$($x + ($barWidth / 2))' y='$($plotTop + $plotHeight - 8)' text-anchor='middle' class='label' style='font-weight:700; fill:#94a3b8;'>N/A</text>")
            }
            $labelX = $x + ($barWidth / 2)
            $labelY = $plotTop + $plotHeight + 46
            $svg.Add("<text x='$labelX' y='$labelY' text-anchor='middle' transform='rotate(-45 $labelX $labelY)' class='label'>$($routingLabelMap[$bar.Routing])</text>")
        }

        if ($groupLayout.Name) {
            $svg.Add("<text x='$($groupStart + ($groupLayout.Width / 2))' y='$($plotTop + $plotHeight + 82)' text-anchor='middle' class='group'>$([string](Escape-Xml $groupLayout.Name))</text>")
        }
    }
    $svg.Add("<text x='$($sectionStart + (($sectionEnd - $sectionStart) / 2))' y='$($plotTop + $plotHeight + 118)' text-anchor='middle' class='section'>$([string](Escape-Xml $sectionLayout.Name))</text>")
}

$legendItems = @(
    @{ label = "Baseline"; key = "baseline" }
    @{ label = "Fixed Min"; key = "fixed_min" }
    @{ label = "Min Oblivious"; key = "min_oblivious" }
    @{ label = "Min Adaptive"; key = "min_adaptive" }
    @{ label = "Near-Min 1hop"; key = "near_min_1hop" }
    @{ label = "Near-Min 2hop"; key = "near_min_2hop" }
)
$legendX = $plotLeft + 14
$legendY = $plotTop + 16
$legendWidth = 148
$legendHeight = 110
$svg.Add("<rect x='$legendX' y='$legendY' width='$legendWidth' height='$legendHeight' rx='8' fill='white' fill-opacity='0.92' stroke='#d1d5db' stroke-width='1'/>")
for ($i = 0; $i -lt $legendItems.Count; $i++) {
    $ly = $legendY + 17 + ($i * 15)
    $svg.Add("<rect x='$($legendX + 9)' y='$($ly - 8)' width='11' height='11' fill='$($routingColorMap[$legendItems[$i].key])'/>")
    $svg.Add("<text x='$($legendX + 28)' y='$ly' class='legend'>$([string](Escape-Xml $legendItems[$i].label))</text>")
}
$svg.Add("</svg>")
[System.IO.File]::WriteAllLines($chartSvgPath, $svg)

$drawingAvailable = $true
try {
    Add-Type -AssemblyName System.Drawing
} catch {
    $drawingAvailable = $false
}

if ($drawingAvailable) {
    $bitmap = New-Object System.Drawing.Bitmap([int]$chartWidth, [int]$chartHeight)
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $g.Clear([System.Drawing.Color]::White)

    $textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#1f2937"))
    $gridPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#e5e7eb"))
    $axisPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#374151"), 1.5)
    $dashPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#6b7280"), 1.5)
    $dashPen.DashPattern = @(6,4)
    $titleFont = New-Object System.Drawing.Font("Arial", 18, [System.Drawing.FontStyle]::Bold)
    $axisFont = New-Object System.Drawing.Font("Arial", 9.5)
    $labelFont = New-Object System.Drawing.Font("Arial", 8.5)
    $annotFont = New-Object System.Drawing.Font("Arial", 9.5, [System.Drawing.FontStyle]::Bold)
    $groupFont = New-Object System.Drawing.Font("Arial", 9.5, [System.Drawing.FontStyle]::Bold)
    $sectionFont = New-Object System.Drawing.Font("Arial", 11, [System.Drawing.FontStyle]::Bold)
    $fmtCenter = New-Object System.Drawing.StringFormat
    $fmtCenter.Alignment = [System.Drawing.StringAlignment]::Center
    $fmtCenter.LineAlignment = [System.Drawing.StringAlignment]::Center

    $brushes = @{}
    foreach ($key in $routingColorMap.Keys) {
        $brushes[$key] = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColorMap[$key]))
    }

    $g.DrawString("Normalized Performance from status.csv (time_taken)", $titleFont, $textBrush, 90, 12)
    $g.DrawString("Metric: baseline time_taken / time_taken. Missing or not_started results are shown as N/A.", $axisFont, $textBrush, 90, 38)
    $naBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#94a3b8"))

    for ($i = 0; $i -lt $tickCount; $i++) {
        $value = $yMin + ($i * (($yMaxMain - $yMin) / ($tickCount - 1)))
        $y = [int]($plotTop + $plotHeight - ((($value - $yMin) / ($yMaxMain - $yMin)) * $plotHeight))
        $g.DrawLine($gridPen, $plotLeft, $y, ($plotLeft + $plotWidth), $y)
        $g.DrawString(("{0:N1}" -f $value), $axisFont, $textBrush, 48, ($y - 8))
    }
    $g.DrawLine($axisPen, $plotLeft, $plotTop, $plotLeft, ($plotTop + $plotHeight))
    $g.DrawLine($axisPen, $plotLeft, ($plotTop + $plotHeight), ($plotLeft + $plotWidth), ($plotTop + $plotHeight))
    $baselineYInt = [int]$baselineY
    $g.DrawLine($dashPen, $plotLeft, $baselineYInt, ($plotLeft + $plotWidth), $baselineYInt)
    $dividerPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#dbe4f0"), 1)
    for ($si = 1; $si -lt $sectionLayouts.Count; $si++) {
        $dividerX = [int]($sectionLayouts[$si].StartX + $xOffset - ($sectionGap / 2))
        $g.DrawLine($dividerPen, $dividerX, $plotTop, $dividerX, ($plotTop + $plotHeight + 118))
    }

    foreach ($sectionLayout in $sectionLayouts) {
        $sectionStart = $sectionLayout.StartX + $xOffset
        $sectionEnd = $sectionLayout.EndX + $xOffset
        foreach ($groupLayout in $sectionLayout.Groups) {
            $groupStart = $groupLayout.StartX + $xOffset
            $bars = @($groupLayout.Bars)
            for ($i = 0; $i -lt $bars.Count; $i++) {
                $bar = $bars[$i]
                $x = [int]($groupStart + ($i * ($barWidth + $intraGap)))
                if ($null -ne $bar.Normalized) {
                    $annot = if ($bar.Routing -eq "baseline") { "Ref" } else { "+$("{0:N1}" -f $bar.ImprovementPct)%" }
                    if ($bar.Normalized -gt $yMaxMain) {
                        $lowerH = [int]((($breakVisibleTop - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
                        $lowerY = [int]($plotTop + $plotHeight - $lowerH)
                        $upperRatio = ($bar.Normalized - $brokenValueMin) / ($brokenValueMax - $brokenValueMin)
                        $upperRatio = [Math]::Max(0.0, [Math]::Min(1.0, $upperRatio))
                        $upperH = [int](34 + ($upperRatio * 42))
                        $upperY = [int]($upperStubBottomY - $upperH)
                        $g.FillRectangle($brushes[$bar.Routing], $x, $lowerY, [int]$barWidth, $lowerH)
                        $g.FillRectangle($brushes[$bar.Routing], $x, $upperY, [int]$barWidth, $upperH)
                        $wavePenWhite = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 10)
                        $wavePenGray = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#475569"), 1.6)
                        $g.DrawBezier($wavePenWhite, ($x - 4), ($waveCenterY - 10), ($x + 7), ($waveCenterY - 1), ($x + 23), ($waveCenterY - 1), ($x + $barWidth + 4), ($waveCenterY - 10))
                        $g.DrawBezier($wavePenWhite, ($x - 4), ($waveCenterY + 4), ($x + 7), ($waveCenterY + 13), ($x + 23), ($waveCenterY + 13), ($x + $barWidth + 4), ($waveCenterY + 4))
                        $g.DrawBezier($wavePenGray, ($x - 4), ($waveCenterY - 10), ($x + 7), ($waveCenterY - 1), ($x + 23), ($waveCenterY - 1), ($x + $barWidth + 4), ($waveCenterY - 10))
                        $g.DrawBezier($wavePenGray, ($x - 4), ($waveCenterY + 4), ($x + 7), ($waveCenterY + 13), ($x + 23), ($waveCenterY + 13), ($x + $barWidth + 4), ($waveCenterY + 4))
                        $g.DrawString($annot, $annotFont, $textBrush, [System.Drawing.RectangleF]::new($x - 20, $upperY - 18, [int]$barWidth + 40, 16), $fmtCenter)
                    } else {
                        $clampedValue = [Math]::Min($bar.Normalized, $yMaxMain)
                        $h = [int]((($clampedValue - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
                        $y = [int]($plotTop + $plotHeight - $h)
                        $g.FillRectangle($brushes[$bar.Routing], $x, $y, [int]$barWidth, $h)
                        $g.DrawString($annot, $annotFont, $textBrush, [System.Drawing.RectangleF]::new($x - 20, $y - 22, [int]$barWidth + 40, 16), $fmtCenter)
                    }
                } else {
                    $g.DrawString("N/A", $labelFont, $naBrush, [System.Drawing.RectangleF]::new($x - 6, ($plotTop + $plotHeight - 20), [int]$barWidth + 12, 14), $fmtCenter)
                }
                $state = $g.Save()
                $g.TranslateTransform(($x + ($barWidth / 2)), ($plotTop + $plotHeight + 48))
                $g.RotateTransform(-45)
                $labelFmt = New-Object System.Drawing.StringFormat
                $labelFmt.Alignment = [System.Drawing.StringAlignment]::Center
                $labelFmt.LineAlignment = [System.Drawing.StringAlignment]::Center
                $g.DrawString($routingLabelMap[$bar.Routing], $labelFont, $textBrush, [System.Drawing.RectangleF]::new(-18, -6, 36, 12), $labelFmt)
                $g.Restore($state)
            }
            if ($groupLayout.Name) {
                $g.DrawString($groupLayout.Name, $groupFont, $textBrush, [System.Drawing.RectangleF]::new($groupStart, ($plotTop + $plotHeight + 68), $groupLayout.Width, 16), $fmtCenter)
            }
        }
        $g.DrawString($sectionLayout.Name, $sectionFont, $textBrush, [System.Drawing.RectangleF]::new($sectionStart, ($plotTop + $plotHeight + 104), ($sectionEnd - $sectionStart), 20), $fmtCenter)
    }

    $legendRectBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(235, 255, 255, 255))
    $legendPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#d1d5db"))
    $g.FillRectangle($legendRectBrush, $legendX, $legendY, $legendWidth, $legendHeight)
    $g.DrawRectangle($legendPen, $legendX, $legendY, $legendWidth, $legendHeight)
    for ($i = 0; $i -lt $legendItems.Count; $i++) {
        $ly = $legendY + 11 + ($i * 15)
        $g.FillRectangle($brushes[$legendItems[$i].key], ($legendX + 9), $ly, 11, 11)
        $g.DrawString($legendItems[$i].label, $axisFont, $textBrush, ($legendX + 28), ($ly - 2))
    }

    $bitmap.Save($chartPngPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose()
    $bitmap.Dispose()
}

$summary = @(
    "Generated: $(Get-Date -Format s)"
    "Input CSV: $CsvPath"
    "Metric: normalized performance = baseline time_taken / row time_taken"
    "Core-HBM uses baseline + Fabric policies."
    "HBM-HBM sections use Baseline | Fabric | Offloading grouping."
    "Missing/not_started rows are shown as N/A."
    "Main axis is clipped at 1.65 and large gains are indicated with a split broken-bar style."
)
[System.IO.File]::WriteAllLines($summaryPath, $summary)

Write-Output "Wrote:"
Write-Output "  $chartDataCsvPath"
Write-Output "  $chartSvgPath"
if ($drawingAvailable) { Write-Output "  $chartPngPath" }
Write-Output "  $summaryPath"
