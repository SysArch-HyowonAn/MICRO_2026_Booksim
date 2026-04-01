param(
    [string]$CsvPath = "C:\Work\Codex\MICRO_Booksim\results\b200_custom_ir1_2mib_bundle_20260401\b200_custom_ir1_2mib_bundle.csv"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $CsvPath)) {
    throw "CSV not found: $CsvPath"
}

Add-Type -AssemblyName System.Drawing

$rows = Import-Csv -LiteralPath $CsvPath
$outputDir = Join-Path (Split-Path -Parent $CsvPath) "analysis_outputs"
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null

function Normalize-Routing {
    param([string]$Routing, $NearMinK)
    if ($Routing -eq "near_min_random") {
        if ([string]$NearMinK -eq "1") { return "near_min_1hop" }
        if ([string]$NearMinK -eq "2") { return "near_min_2hop" }
    }
    return $Routing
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
$legendLabels = @{
    "baseline" = "Baseline"
    "fixed_min" = "Fixed Min"
    "min_oblivious" = "Min Oblivious"
    "min_adaptive" = "Min Adaptive"
    "near_min_1hop" = "Near-Min 1hop"
    "near_min_2hop" = "Near-Min 2hop"
}

function New-Bar {
    param(
        [string]$Section,
        [string]$Group,
        [string]$Routing,
        [double]$TimeTaken,
        [double]$Normalized
    )
    [pscustomobject]@{
        Section = $Section
        Group = $Group
        Routing = $Routing
        TimeTaken = $TimeTaken
        Normalized = $Normalized
        ImprovementPct = ($Normalized - 1.0) * 100.0
    }
}

function Build-CoreBisectionSection {
    param([array]$Rows)
    $sectionName = "Core-HBM (Bisection)"
    $symBase = Get-Row -Rows $Rows -Predicate {
        param($r)
        $r.workload -eq "symmetric" -and $r.scenario -eq "Baseline" -and $r.routing -eq "baseline"
    }
    if (-not $symBase) { return $null }
    $baseTime = [double]$symBase.time_taken
    $bars = @()
    foreach ($routing in $routingOrder) {
        $match = if ($routing -eq "baseline") {
            $symBase
        } else {
            Get-Row -Rows $Rows -Predicate {
                param($r)
                $r.workload -eq "symmetric" -and
                $r.scenario -eq "Fabric" -and
                (Normalize-Routing $r.routing $r.near_min_k) -eq $routing
            }
        }
        if ($match) {
            $time = [double]$match.time_taken
            $bars += New-Bar -Section $sectionName -Group "" -Routing $routing -TimeTaken $time -Normalized ($baseTime / $time)
        }
    }
    return [pscustomobject]@{
        Name = $sectionName
        Groups = @([pscustomobject]@{ Name = ""; Bars = $bars })
    }
}

function Build-HbmSection {
    param(
        [array]$Rows,
        [string]$TopK
    )
    $sectionName = "HBM-HBM (top-k=$TopK)"
    $base = Get-Row -Rows $Rows -Predicate {
        param($r)
        $r.workload -eq "moe" -and
        $r.scenario -eq "MoE_Baseline" -and
        $r.routing -eq "baseline" -and
        [string]$r.topk -eq $TopK
    }
    if (-not $base) { return $null }

    $baseTime = [double]$base.time_taken
    $groups = @()
    $groups += [pscustomobject]@{
        Name = "Bas"
        Bars = @((New-Bar -Section $sectionName -Group "Bas" -Routing "baseline" -TimeTaken $baseTime -Normalized 1.0))
    }

    foreach ($scenario in @(
        @{ Name = "Fabric"; Csv = "MoE_Fabric" },
        @{ Name = "Offloading"; Csv = "MoE_Offloading" }
    )) {
        $bars = @()
        foreach ($routing in $routingOrder | Where-Object { $_ -ne "baseline" }) {
            $match = Get-Row -Rows $Rows -Predicate {
                param($r)
                $r.workload -eq "moe" -and
                $r.scenario -eq $scenario.Csv -and
                [string]$r.topk -eq $TopK -and
                (Normalize-Routing $r.routing $r.near_min_k) -eq $routing
            }
            if ($match) {
                $time = [double]$match.time_taken
                $bars += New-Bar -Section $sectionName -Group $scenario.Name -Routing $routing -TimeTaken $time -Normalized ($baseTime / $time)
            }
        }
        $groups += [pscustomobject]@{
            Name = $scenario.Name
            Bars = $bars
        }
    }

    return [pscustomobject]@{
        Name = $sectionName
        Groups = $groups
    }
}

function Draw-NormalizedChart {
    param(
        [pscustomobject]$Section,
        [string]$OutputPath
    )

    $allBars = @()
    foreach ($group in $Section.Groups) {
        foreach ($bar in $group.Bars) { $allBars += $bar }
    }
    if ($allBars.Count -eq 0) { return }

    $w = 980
    $h = 660
    $plotLeft = 90
    $plotRight = 38
    $plotTop = 60
    $plotBottom = 180
    $plotWidth = $w - $plotLeft - $plotRight
    $plotHeight = $h - $plotTop - $plotBottom
    $yMin = 0.5
    $yMaxMain = if ($Section.Name -eq "HBM-HBM (top-k=16)") { 1.82 } else { 1.7 }
    $tickCount = 5
    $barWidth = 42
    $intraGap = 7
    $groupGap = 36
    $breakVisibleTop = if ($Section.Name -eq "HBM-HBM (top-k=16)") { 1.68 } else { 1.58 }

    $groupLayouts = @()
    $currentX = $plotLeft + 38
    foreach ($group in $Section.Groups) {
        $bars = @($group.Bars)
        $groupWidth = if ($bars.Count -gt 0) { ($bars.Count * $barWidth) + (($bars.Count - 1) * $intraGap) } else { $barWidth }
        $groupLayouts += [pscustomobject]@{
            Name = $group.Name
            Bars = $bars
            StartX = $currentX
            Width = $groupWidth
        }
        $currentX += $groupWidth + $groupGap
    }
    if ($groupLayouts.Count -gt 0) { $currentX -= $groupGap }
    $usedPlotWidth = $currentX - ($plotLeft + 38)
    $xOffset = [Math]::Max(0, ($plotWidth - 76 - $usedPlotWidth) / 2)

    $brokenBars = @($allBars | Where-Object { $_.Normalized -gt $yMaxMain })
    $brokenMin = if ($brokenBars.Count -gt 0) { [double](($brokenBars | Measure-Object -Property Normalized -Minimum).Minimum) } else { $yMaxMain }
    $brokenMax = if ($brokenBars.Count -gt 0) { [double](($brokenBars | Measure-Object -Property Normalized -Maximum).Maximum) } else { $yMaxMain + 0.25 }
    if ($brokenMax -le $brokenMin) { $brokenMax = $brokenMin + 0.25 }

    $upperStubBottomY = if ($Section.Name -eq "HBM-HBM (top-k=16)") { $plotTop + 88 } else { $plotTop + 78 }
    $waveCenterY = if ($Section.Name -eq "HBM-HBM (top-k=16)") { $plotTop + 122 } else { $plotTop + 112 }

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
    $titleFont = New-Object System.Drawing.Font("Arial", 18, [System.Drawing.FontStyle]::Bold)
    $subFont = New-Object System.Drawing.Font("Arial", 9.5)
    $labelFont = New-Object System.Drawing.Font("Arial", 9)
    $annotFont = New-Object System.Drawing.Font("Arial", 11, [System.Drawing.FontStyle]::Bold)
    $groupFont = New-Object System.Drawing.Font("Arial", 12, [System.Drawing.FontStyle]::Bold)
    $fmtCenter = New-Object System.Drawing.StringFormat
    $fmtCenter.Alignment = [System.Drawing.StringAlignment]::Center
    $fmtCenter.LineAlignment = [System.Drawing.StringAlignment]::Center

    $g.DrawString("Normalized Performance from CSV (time_taken)", $titleFont, $textBrush, 90, 12)
    $g.DrawString("Metric: baseline time_taken / time_taken. Higher is better.", $subFont, $textBrush, 90, 38)
    for ($i = 0; $i -lt $tickCount; $i++) {
        $value = $yMin + ($i * (($yMaxMain - $yMin) / ($tickCount - 1)))
        $y = $plotTop + $plotHeight - ((($value - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
        $g.DrawLine($gridPen, $plotLeft, $y, ($plotLeft + $plotWidth), $y)
        $g.DrawString(("{0:N1}" -f $value), $subFont, $textBrush, 46, ($y - 8))
    }

    $g.DrawLine($axisPen, $plotLeft, $plotTop, $plotLeft, ($plotTop + $plotHeight))
    $g.DrawLine($axisPen, $plotLeft, ($plotTop + $plotHeight), ($plotLeft + $plotWidth), ($plotTop + $plotHeight))
    $refY = $plotTop + $plotHeight - (((1.0 - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
    $g.DrawLine($refPen, $plotLeft, $refY, ($plotLeft + $plotWidth), $refY)

    foreach ($groupLayout in $groupLayouts) {
        $groupStart = $groupLayout.StartX + $xOffset
        $bars = @($groupLayout.Bars)
        for ($i = 0; $i -lt $bars.Count; $i++) {
            $bar = $bars[$i]
            $x = [int]($groupStart + ($i * ($barWidth + $intraGap)))
            $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColors[$bar.Routing]))
            if ($bar.Routing -eq "baseline") {
                $annot = "Ref"
            } else {
                $annotValue = "{0:N1}" -f [Math]::Abs($bar.ImprovementPct)
                $annot = if ($bar.ImprovementPct -ge 0) { "+$annotValue%" } else { "-$annotValue%" }
            }

            if ($bar.Normalized -gt $yMaxMain) {
                $lowerH = [int]((($breakVisibleTop - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
                $lowerY = [int]($plotTop + $plotHeight - $lowerH)
                $upperRatio = ($bar.Normalized - $brokenMin) / ($brokenMax - $brokenMin)
                $upperRatio = [Math]::Max(0.0, [Math]::Min(1.0, $upperRatio))
                $upperH = [int](52 + ($upperRatio * 58))
                $upperY = [int]($upperStubBottomY - $upperH)
                $g.FillRectangle($brush, $x, $lowerY, $barWidth, $lowerH)
                $g.FillRectangle($brush, $x, $upperY, $barWidth, $upperH)

                $wavePenWhite = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 12)
                $wavePenGray = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#475569"), 1.8)
                $g.DrawBezier($wavePenWhite, ($x - 6), ($waveCenterY - 12), ($x + 8), ($waveCenterY - 1), ($x + 30), ($waveCenterY - 1), ($x + $barWidth + 6), ($waveCenterY - 12))
                $g.DrawBezier($wavePenWhite, ($x - 6), ($waveCenterY + 7), ($x + 8), ($waveCenterY + 18), ($x + 30), ($waveCenterY + 18), ($x + $barWidth + 6), ($waveCenterY + 7))
                $g.DrawBezier($wavePenGray, ($x - 6), ($waveCenterY - 12), ($x + 8), ($waveCenterY - 1), ($x + 30), ($waveCenterY - 1), ($x + $barWidth + 6), ($waveCenterY - 12))
                $g.DrawBezier($wavePenGray, ($x - 6), ($waveCenterY + 7), ($x + 8), ($waveCenterY + 18), ($x + 30), ($waveCenterY + 18), ($x + $barWidth + 6), ($waveCenterY + 7))
                $g.DrawString($annot, $annotFont, $textBrush, [System.Drawing.RectangleF]::new($x - 20, $upperY - 20, $barWidth + 40, 18), $fmtCenter)
            } else {
                $hBar = [int]((($bar.Normalized - $yMin) / ($yMaxMain - $yMin)) * $plotHeight)
                $yBar = [int]($plotTop + $plotHeight - $hBar)
                $g.FillRectangle($brush, $x, $yBar, $barWidth, $hBar)
                $g.DrawString($annot, $annotFont, $textBrush, [System.Drawing.RectangleF]::new($x - 20, $yBar - 20, $barWidth + 40, 18), $fmtCenter)
            }

            $state = $g.Save()
            $g.TranslateTransform(($x + ($barWidth / 2)), ($plotTop + $plotHeight + 52))
            $g.RotateTransform(-45)
            $g.DrawString($routingLabels[$bar.Routing], $labelFont, $textBrush, [System.Drawing.RectangleF]::new(-28, -7, 56, 14), $fmtCenter)
            $g.Restore($state)
        }

        if ($groupLayout.Name) {
            $g.DrawString($groupLayout.Name, $groupFont, $textBrush, [System.Drawing.RectangleF]::new($groupStart, ($plotTop + $plotHeight + 92), $groupLayout.Width, 20), $fmtCenter)
        }
    }

    $sectionWidth = if ($groupLayouts.Count -gt 0) {
        (($groupLayouts[-1].StartX + $groupLayouts[-1].Width + $xOffset) - ($groupLayouts[0].StartX + $xOffset))
    } else {
        0
    }
    $sectionStart = if ($groupLayouts.Count -gt 0) { $groupLayouts[0].StartX + $xOffset } else { $plotLeft }
    $g.DrawString($Section.Name, $groupFont, $textBrush, [System.Drawing.RectangleF]::new($sectionStart, ($plotTop + $plotHeight + 132), $sectionWidth, 20), $fmtCenter)

    $legendX = $plotLeft + 14
    $legendY = $plotTop + 16
    $legendW = 190
    $legendH = 114
    $legendFill = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(235, 255, 255, 255))
    $legendPen = New-Object System.Drawing.Pen([System.Drawing.ColorTranslator]::FromHtml("#d1d5db"))
    $g.FillRectangle($legendFill, $legendX, $legendY, $legendW, $legendH)
    $g.DrawRectangle($legendPen, $legendX, $legendY, $legendW, $legendH)
    for ($i = 0; $i -lt $routingOrder.Count; $i++) {
        $key = $routingOrder[$i]
        $ly = $legendY + 16 + ($i * 15.5)
        $brush = New-Object System.Drawing.SolidBrush([System.Drawing.ColorTranslator]::FromHtml($routingColors[$key]))
        $g.FillRectangle($brush, ($legendX + 10), ($ly - 7), 12, 12)
        $sf = New-Object System.Drawing.StringFormat
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $g.DrawString($legendLabels[$key], $labelFont, $textBrush, [System.Drawing.RectangleF]::new(($legendX + 30), ($ly - 8), 150, 14), $sf)
    }

    $bmp.Save($OutputPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose()
    $bmp.Dispose()
}

$sections = @()
$core = Build-CoreBisectionSection -Rows $rows
if ($core) { $sections += $core }
foreach ($topK in @("1","2","16")) {
    $section = Build-HbmSection -Rows $rows -TopK $topK
    if ($section) { $sections += $section }
}

$flatBars = @()
foreach ($section in $sections) {
    foreach ($group in $section.Groups) {
        foreach ($bar in $group.Bars) { $flatBars += $bar }
    }
}
$csvOut = Join-Path $outputDir "b200_custom_ir1_2mib_bundle_split_normalized_performance_v3.csv"
$flatBars | Export-Csv -LiteralPath $csvOut -NoTypeInformation -Encoding UTF8

foreach ($section in $sections) {
    $slug = switch ($section.Name) {
        "Core-HBM (Bisection)" { "core_hbm_bisection" }
        "HBM-HBM (top-k=1)" { "hbm_hbm_topk1" }
        "HBM-HBM (top-k=2)" { "hbm_hbm_topk2" }
        "HBM-HBM (top-k=16)" { "hbm_hbm_topk16" }
        default { ($section.Name -replace '[^a-zA-Z0-9]+','_').Trim('_').ToLower() }
    }
    $pngOut = Join-Path $outputDir ("b200_custom_ir1_2mib_bundle_{0}_normalized_performance_v3.png" -f $slug)
    Draw-NormalizedChart -Section $section -OutputPath $pngOut
}

$summaryPath = Join-Path $outputDir "b200_custom_ir1_2mib_bundle_split_normalized_performance_v3.txt"
$summary = @(
    "Generated: $(Get-Date -Format s)"
    "Source CSV: $CsvPath"
    "Outputs:"
    "  - Core-HBM (Bisection)"
    "  - HBM-HBM (top-k=1)"
    "  - HBM-HBM (top-k=2)"
    "  - HBM-HBM (top-k=16)"
)
[System.IO.File]::WriteAllLines($summaryPath, $summary)

Write-Output "Wrote:"
Write-Output "  $csvOut"
Get-ChildItem -LiteralPath $outputDir -Filter "b200_custom_ir1_2mib_bundle_*_normalized_performance_v3.png" | Sort-Object Name | ForEach-Object {
    Write-Output "  $($_.FullName)"
}
Write-Output "  $summaryPath"
