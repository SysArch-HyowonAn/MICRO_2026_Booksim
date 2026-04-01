param(
    [string]$CsvPath = "C:\Work\Codex\MICRO_Booksim\results\b200_custom_ir1_2mib_bundle_20260401\b200_custom_ir1_2mib_bundle.csv"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $CsvPath)) {
    throw "CSV not found: $CsvPath"
}

$rows = Import-Csv -LiteralPath $CsvPath
$outputDir = Join-Path (Split-Path -Parent $CsvPath) "analysis_outputs"
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null

function Normalize-Routing {
    param($routing, $nearMinK)
    if ($routing -eq "near_min_random") {
        if ([string]$nearMinK -eq "1") { return "near_min_1hop" }
        if ([string]$nearMinK -eq "2") { return "near_min_2hop" }
    }
    return $routing
}

function Get-Row {
    param(
        [array]$Rows,
        [scriptblock]$Predicate
    )
    return $Rows | Where-Object { & $Predicate $_ } | Select-Object -First 1
}

$routingOrder = @("baseline","fixed_min","min_oblivious","min_adaptive","near_min_1hop","near_min_2hop")
$routingColors = @{
    "baseline" = "#1f77b4"
    "fixed_min" = "#8c564b"
    "min_oblivious" = "#ff7f0e"
    "min_adaptive" = "#2ca02c"
    "near_min_1hop" = "#9467bd"
    "near_min_2hop" = "#7f7f7f"
}
$routingLabels = @{
    "baseline" = "baseline"
    "fixed_min" = "fixed_min"
    "min_oblivious" = "min_obl"
    "min_adaptive" = "min_adp"
    "near_min_1hop" = "near1"
    "near_min_2hop" = "near2"
}

$sections = @()

# Core-HBM Bisection
$symBase = Get-Row -Rows $rows -Predicate { param($r) $r.workload -eq "symmetric" -and $r.scenario -eq "Baseline" -and $r.routing -eq "baseline" }
$bisectionBars = @()
if ($symBase) {
    $baseTime = [double]$symBase.time_taken
    foreach ($routing in $routingOrder) {
        $match = if ($routing -eq "baseline") {
            $symBase
        } else {
            Get-Row -Rows $rows -Predicate {
                param($r)
                $r.workload -eq "symmetric" -and
                $r.scenario -eq "Fabric" -and
                (Normalize-Routing $r.routing $r.near_min_k) -eq $routing
            }
        }
        if ($match) {
            $time = [double]$match.time_taken
            $bisectionBars += [pscustomobject]@{
                Section = "Core-HBM (Bisection)"
                Group = ""
                Routing = $routing
                TimeTaken = $time
                Normalized = $baseTime / $time
                ImprovementPct = (($baseTime / $time) - 1.0) * 100.0
            }
        }
    }
}
$sections += [pscustomobject]@{
    Name = "Core-HBM (Bisection)"
    Groups = @([pscustomobject]@{ Name = ""; Bars = $bisectionBars })
}

foreach ($topk in @("1","2","16")) {
    $base = Get-Row -Rows $rows -Predicate {
        param($r)
        $r.workload -eq "moe" -and
        $r.scenario -eq "MoE_Baseline" -and
        $r.routing -eq "baseline" -and
        [string]$r.topk -eq $topk
    }
    if (-not $base) { continue }
    $baseTime = [double]$base.time_taken
    $groups = @()
    $groups += [pscustomobject]@{
        Name = "Bas"
        Bars = @([pscustomobject]@{
            Section = "HBM-HBM (top-k=$topk)"
            Group = "Bas"
            Routing = "baseline"
            TimeTaken = $baseTime
            Normalized = 1.0
            ImprovementPct = 0.0
        })
    }
    foreach ($scenario in @(
        @{ name = "Fabric"; csv = "MoE_Fabric" },
        @{ name = "Offloading"; csv = "MoE_Offloading" }
    )) {
        $bars = @()
        foreach ($routing in $routingOrder | Where-Object { $_ -ne "baseline" }) {
            $match = Get-Row -Rows $rows -Predicate {
                param($r)
                $r.workload -eq "moe" -and
                $r.scenario -eq $scenario.csv -and
                [string]$r.topk -eq $topk -and
                (Normalize-Routing $r.routing $r.near_min_k) -eq $routing
            }
            if ($match) {
                $time = [double]$match.time_taken
                $bars += [pscustomobject]@{
                    Section = "HBM-HBM (top-k=$topk)"
                    Group = $scenario.name
                    Routing = $routing
                    TimeTaken = $time
                    Normalized = $baseTime / $time
                    ImprovementPct = (($baseTime / $time) - 1.0) * 100.0
                }
            }
        }
        $groups += [pscustomobject]@{ Name = $scenario.name; Bars = $bars }
    }
    $sections += [pscustomobject]@{
        Name = "HBM-HBM (top-k=$topk)"
        Groups = $groups
    }
}

$flatBars = @()
foreach ($section in $sections) {
    foreach ($group in $section.Groups) {
        foreach ($bar in $group.Bars) { $flatBars += $bar }
    }
}

$csvOut = Join-Path $outputDir "b200_custom_ir1_2mib_bundle_normalized_performance_v1.csv"
$flatBars | Export-Csv -LiteralPath $csvOut -NoTypeInformation -Encoding UTF8

Add-Type -AssemblyName System.Drawing
$w = 1720; $h = 660
$plotLeft = 90; $plotRight = 90; $plotTop = 60; $plotBottom = 180
$plotWidth = $w - $plotLeft - $plotRight
$plotHeight = $h - $plotTop - $plotBottom
$yMin = 0.8; $yMaxMain = 1.7; $tickCount = 5
$barWidth = 32; $intraGap = 5; $groupGap = 20; $sectionGap = 58
$breakVisibleTop = 1.56
$brokenBars = @($flatBars | Where-Object { $_.Normalized -gt $yMaxMain })
$brokenMin = if ($brokenBars.Count -gt 0) { ($brokenBars | Measure-Object -Property Normalized -Minimum).Minimum } else { $yMaxMain }
$brokenMax = if ($brokenBars.Count -gt 0) { ($brokenBars | Measure-Object -Property Normalized -Maximum).Maximum } else { $yMaxMain + 0.2 }
if ($brokenMax -le $brokenMin) { $brokenMax = $brokenMin + 0.2 }
$upperStubBottomY = $plotTop + 64
$waveCenterY = $plotTop + 92

$sectionLayouts = @()
$currentX = $plotLeft
foreach ($section in $sections) {
    $sectionStart = $currentX
    $groupLayouts = @()
    foreach ($group in $section.Groups) {
        $bars = @($group.Bars)
        $groupWidth = if ($bars.Count -gt 0) { ($bars.Count * $barWidth) + (($bars.Count - 1) * $intraGap) } else { $barWidth * 2 }
        $groupLayouts += [pscustomobject]@{
            Name = $group.Name
            Bars = $bars
            StartX = $currentX
            Width = $groupWidth
        }
        $currentX += $groupWidth + $groupGap
    }
    if ($groupLayouts.Count -gt 0) { $currentX -= $groupGap }
    $sectionEnd = $currentX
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

$bmp = New-Object System.Drawing.Bitmap($w, $h)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
$g.Clear([System.Drawing.Color]::White)

$textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml("#1f2937"))
$gridPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#e5e7eb"))
$axisPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#374151"), 1.4)
$refPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#6b7280"), 1.4)
$refPen.DashPattern = @(6,4)
$dividerPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#dbe4f0"), 1)
$titleFont = New-Object System.Drawing.Font("Arial", 18, [System.Drawing.FontStyle]::Bold)
$subFont = New-Object System.Drawing.Font("Arial", 9.5)
$labelFont = New-Object System.Drawing.Font("Arial", 8.5)
$annotFont = New-Object System.Drawing.Font("Arial", 9.5, [System.Drawing.FontStyle]::Bold)
$groupFont = New-Object System.Drawing.Font("Arial", 9.5, [System.Drawing.FontStyle]::Bold)
$sectionFont = New-Object System.Drawing.Font("Arial", 11, [System.Drawing.FontStyle]::Bold)
$fmtCenter = New-Object System.Drawing.StringFormat
$fmtCenter.Alignment = [System.Drawing.StringAlignment]::Center
$fmtCenter.LineAlignment = [System.Drawing.StringAlignment]::Center

$g.DrawString("Normalized Performance from CSV (time_taken)", $titleFont, $textBrush, 90, 12)
$g.DrawString("Metric: baseline time_taken / time_taken. Higher is better.", $subFont, $textBrush, 90, 38)
for ($i=0; $i -lt $tickCount; $i++) {
    $value = $yMin + ($i * (($yMaxMain - $yMin) / ($tickCount - 1)))
    $y = $plotTop + $plotHeight - ((($value - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
    $g.DrawLine($gridPen, $plotLeft, $y, ($plotLeft + $plotWidth), $y)
    $g.DrawString(("{0:N1}" -f $value), $subFont, $textBrush, 46, ($y - 8))
}
$g.DrawLine($axisPen, $plotLeft, $plotTop, $plotLeft, ($plotTop + $plotHeight))
$g.DrawLine($axisPen, $plotLeft, ($plotTop + $plotHeight), ($plotLeft + $plotWidth), ($plotTop + $plotHeight))
$refY = $plotTop + $plotHeight - (((1.0 - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
$g.DrawLine($refPen, $plotLeft, $refY, ($plotLeft + $plotWidth), $refY)

for ($si=1; $si -lt $sectionLayouts.Count; $si++) {
    $dx = [int]($sectionLayouts[$si].StartX + $xOffset - ($sectionGap / 2))
    $g.DrawLine($dividerPen, $dx, $plotTop, $dx, ($plotTop + $plotHeight + 118))
}

foreach ($sectionLayout in $sectionLayouts) {
    $sectionStart = $sectionLayout.StartX + $xOffset
    $sectionEnd = $sectionLayout.EndX + $xOffset
    foreach ($groupLayout in $sectionLayout.Groups) {
        $groupStart = $groupLayout.StartX + $xOffset
        $bars = @($groupLayout.Bars)
        for ($i=0; $i -lt $bars.Count; $i++) {
            $bar = $bars[$i]
            $x = [int]($groupStart + ($i * ($barWidth + $intraGap)))
            $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColors[$bar.Routing]))
            $annot = if ($bar.Routing -eq "baseline") { "Ref" } else { "+$("{0:N1}" -f $bar.ImprovementPct)%" }
            if ($bar.Normalized -gt $yMaxMain) {
                $lowerH = [int]((($breakVisibleTop - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
                $lowerY = [int]($plotTop + $plotHeight - $lowerH)
                $upperRatio = ($bar.Normalized - $brokenMin) / ($brokenMax - $brokenMin)
                $upperRatio = [Math]::Max(0.0, [Math]::Min(1.0, $upperRatio))
                $upperH = [int](34 + ($upperRatio * 42))
                $upperY = [int]($upperStubBottomY - $upperH)
                $g.FillRectangle($brush, $x, $lowerY, $barWidth, $lowerH)
                $g.FillRectangle($brush, $x, $upperY, $barWidth, $upperH)
                $wavePenWhite = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 10)
                $wavePenGray = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#475569"), 1.6)
                $g.DrawBezier($wavePenWhite, ($x - 4), ($waveCenterY - 10), ($x + 7), ($waveCenterY - 1), ($x + 23), ($waveCenterY - 1), ($x + $barWidth + 4), ($waveCenterY - 10))
                $g.DrawBezier($wavePenWhite, ($x - 4), ($waveCenterY + 4), ($x + 7), ($waveCenterY + 13), ($x + 23), ($waveCenterY + 13), ($x + $barWidth + 4), ($waveCenterY + 4))
                $g.DrawBezier($wavePenGray, ($x - 4), ($waveCenterY - 10), ($x + 7), ($waveCenterY - 1), ($x + 23), ($waveCenterY - 1), ($x + $barWidth + 4), ($waveCenterY - 10))
                $g.DrawBezier($wavePenGray, ($x - 4), ($waveCenterY + 4), ($x + 7), ($waveCenterY + 13), ($x + 23), ($waveCenterY + 13), ($x + $barWidth + 4), ($waveCenterY + 4))
                $g.DrawString($annot, $annotFont, $textBrush, [System.Drawing.RectangleF]::new($x - 18, $upperY - 18, $barWidth + 36, 16), $fmtCenter)
            } else {
                $hBar = [int]((($bar.Normalized - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
                $yBar = [int]($plotTop + $plotHeight - $hBar)
                $g.FillRectangle($brush, $x, $yBar, $barWidth, $hBar)
                $g.DrawString($annot, $annotFont, $textBrush, [System.Drawing.RectangleF]::new($x - 18, $yBar - 18, $barWidth + 36, 16), $fmtCenter)
            }
            $state = $g.Save()
            $g.TranslateTransform(($x + ($barWidth / 2)), ($plotTop + $plotHeight + 46))
            $g.RotateTransform(-45)
            $g.DrawString($routingLabels[$bar.Routing], $labelFont, $textBrush, [System.Drawing.RectangleF]::new(-22, -6, 44, 12), $fmtCenter)
            $g.Restore($state)
        }
        if ($groupLayout.Name) {
            $g.DrawString($groupLayout.Name, $groupFont, $textBrush, [System.Drawing.RectangleF]::new($groupStart, ($plotTop + $plotHeight + 82), $groupLayout.Width, 16), $fmtCenter)
        }
    }
    $g.DrawString($sectionLayout.Name, $sectionFont, $textBrush, [System.Drawing.RectangleF]::new($sectionStart, ($plotTop + $plotHeight + 118), ($sectionEnd - $sectionStart), 18), $fmtCenter)
}

$legendX = $plotLeft + 14; $legendY = $plotTop + 16
$legendW = 172; $legendH = 110
$g.FillRectangle((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(235,255,255,255))), $legendX, $legendY, $legendW, $legendH)
$g.DrawRectangle((New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#d1d5db"))), $legendX, $legendY, $legendW, $legendH)
for ($i=0; $i -lt $routingOrder.Count; $i++) {
    $ly = $legendY + 17 + ($i * 15)
    $key = $routingOrder[$i]
    $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColors[$key]))
    $g.FillRectangle($brush, ($legendX + 9), ($ly - 8), 11, 11)
    $sf = New-Object System.Drawing.StringFormat
    $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
    $g.DrawString(($routingLabels[$key] -replace "_"," "), $labelFont, $textBrush, [System.Drawing.RectangleF]::new(($legendX + 28), ($ly - 9), 136, 12), $sf)
}

$pngPath = Join-Path $outputDir "b200_custom_ir1_2mib_bundle_normalized_performance_v1.png"
$bmp.Save($pngPath, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()

$summaryPath = Join-Path $outputDir "b200_custom_ir1_2mib_bundle_normalized_performance_v1.txt"
$summary = @(
    "Generated: $(Get-Date -Format s)"
    "Source CSV: $CsvPath"
    "Graph includes Core-HBM (Bisection) and HBM-HBM top-k=1/2/16 sections."
)
[System.IO.File]::WriteAllLines($summaryPath, $summary)

Write-Output "Wrote:"
Write-Output "  $csvOut"
Write-Output "  $pngPath"
Write-Output "  $summaryPath"
