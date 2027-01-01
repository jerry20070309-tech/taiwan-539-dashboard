param(
    [string]$DataPath = "data/daily539.json",
    [string]$ReportPath = "reports/539-verification-report.md",
    [string]$SummaryJsonPath = "data/verify_summary.json",
    [int]$WarmupDraws = 300,
    [int]$MonteCarloRuns = 400
)

$ErrorActionPreference = "Stop"

# --- Mathematical / Statistical Helper Functions ---

function Get-LogGamma([double]$z) {
    $c = @(
        76.18009172947146, -86.50532032941677, 24.01409824083091,
        -1.231739572450155, 0.001208650973866179, -0.000005395239384953
    )
    $x = $z
    $y = $z
    $tmp = $x + 5.5
    $tmp -= ($x + 0.5) * [Math]::Log($tmp)
    $ser = 1.000000000190015
    for ($j = 0; $j -lt 6; $j++) {
        $y += 1.0
        $ser += $c[$j] / $y
    }
    return -$tmp + [Math]::Log(2.5066282746310005 * $ser / $x)
}

function Get-GammaQ([double]$a, [double]$x) {
    # Regularized upper incomplete gamma Q(a, x) = 1 - P(a, x)
    if ($x -le 0.0) { return 1.0 }
    $gln = Get-LogGamma $a
    if ($x -lt ($a + 1.0)) {
        # Series representation for P(a, x)
        $ap = $a
        $sum = 1.0 / $a
        $del = $sum
        for ($n = 1; $n -le 300; $n++) {
            $ap += 1.0
            $del *= $x / $ap
            $sum += $del
            if ([Math]::Abs($del) -lt ([Math]::Abs($sum) * 1e-12)) { break }
        }
        $p = $sum * [Math]::Exp(-$x + $a * [Math]::Log($x) - $gln)
        $q = 1.0 - $p
        if ($q -lt 0.0) { return 0.0 }
        if ($q -gt 1.0) { return 1.0 }
        return $q
    } else {
        # Continued fraction (Lentz's method) for Q(a, x)
        $b = $x + 1.0 - $a
        $c = 1e30
        $d = 1.0 / $b
        $h = $d
        for ($i = 1; $i -le 300; $i++) {
            $an = -$i * ($i - $a)
            $b += 2.0
            $d = $an * $d + $b
            if ([Math]::Abs($d) -lt 1e-30) { $d = 1e-30 }
            $c = $b + $an / $c
            if ([Math]::Abs($c) -lt 1e-30) { $c = 1e-30 }
            $d = 1.0 / $d
            $del = $d * $c
            $h *= $del
            if ([Math]::Abs($del - 1.0) -lt 1e-12) { break }
        }
        $q = [Math]::Exp(-$x + $a * [Math]::Log($x) - $gln) * $h
        if ($q -lt 0.0) { return 0.0 }
        if ($q -gt 1.0) { return 1.0 }
        return $q
    }
}

function Get-ChiSquarePValue([double]$chi2, [int]$df) {
    if ($chi2 -le 0.0) { return 1.0 }
    return Get-GammaQ ($df / 2.0) ($chi2 / 2.0)
}

function Get-Erfc([double]$x) {
    $z = [Math]::Abs($x)
    $t = 1.0 / (1.0 + 0.3275911 * $z)
    $poly = $t * (0.254829592 + $t * (-0.284496736 + $t * (1.421413741 + $t * (-1.453152027 + $t * 1.061405429))))
    $res = $poly * [Math]::Exp(-$z * $z)
    if ($x -lt 0) { return 2.0 - $res } else { return $res }
}

function Get-NormalTwoSidedP([double]$z) {
    return Get-Erfc ([Math]::Abs($z) / [Math]::Sqrt(2.0))
}

function Get-Prize([int]$hits) {
    switch ($hits) {
        5 { return 8000000 }
        4 { return 20000 }
        3 { return 300 }
        2 { return 50 }
        default { return 0 }
    }
}

# --- Load Data ---

if (-not (Test-Path $DataPath)) {
    throw "Data file not found: $DataPath. Run fetch_539.ps1 first."
}

$raw = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$draws = @($raw | Sort-Object period)
$N = $draws.Count
if ($N -lt 50) {
    throw "Not enough draws ($N) to run statistical tests."
}

$firstDate = $draws[0].date
$lastDate  = $draws[$N - 1].date
Write-Host "Loaded $N Daily 539 draws ($firstDate to $lastDate). Running statistical verification..."

# --- H1: Overall Uniformity (39 numbers, df=38) ---
$numCounts = New-Object 'int[]' 40
for ($i = 0; $i -lt $N; $i++) {
    foreach ($x in $draws[$i].nums) { $numCounts[[int]$x]++ }
}
$expectedPerNum = $N * 5.0 / 39.0
$h1Chi2 = 0.0
$numStats = @()
for ($num = 1; $num -le 39; $num++) {
    $obs = $numCounts[$num]
    $h1Chi2 += [Math]::Pow($obs - $expectedPerNum, 2) / $expectedPerNum
    $numStats += [pscustomobject]@{
        num = $num
        obs = $obs
        exp = $expectedPerNum
        diff = $obs - $expectedPerNum
    }
}
$h1P = Get-ChiSquarePValue $h1Chi2 38
$topHot  = @($numStats | Sort-Object -Property @{Expression="obs";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5)
$topCold = @($numStats | Sort-Object -Property @{Expression="obs";Ascending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5)

# --- H2: Monthly 4-Week Distribution (39 x 4 contingency, df=114) ---
$weekDrawCounts = New-Object 'int[]' 5   # index 1..4
$weekNumCounts  = New-Object 'int[,]' 40, 5
$weekSumTotals  = New-Object 'double[]' 5
$weekOddTotals  = New-Object 'double[]' 5
$weekTailCounts = New-Object 'int[,]' 10, 5  # tail 0..9 x week 1..4

for ($i = 0; $i -lt $N; $i++) {
    $w = [int]$draws[$i].weekOfMonth
    $weekDrawCounts[$w]++
    $s = 0
    $o = 0
    foreach ($x in $draws[$i].nums) {
        $xi = [int]$x
        $weekNumCounts[$xi, $w]++
        $weekTailCounts[($xi % 10), $w]++
        $s += $xi
        if (($xi % 2) -eq 1) { $o++ }
    }
    $weekSumTotals[$w] += $s
    $weekOddTotals[$w] += $o
}

$totalBalls = $N * 5.0
$h2Chi2 = 0.0
$cellList = New-Object System.Collections.Generic.List[object]

for ($num = 1; $num -le 39; $num++) {
    $rowTot = [double]$numCounts[$num]
    $pRow = $rowTot / $totalBalls
    for ($w = 1; $w -le 4; $w++) {
        $colTot = [double]($weekDrawCounts[$w] * 5)
        $pCol = $colTot / $totalBalls
        $exp = $rowTot * $colTot / $totalBalls
        $obs = [double]$weekNumCounts[$num, $w]
        $h2Chi2 += [Math]::Pow($obs - $exp, 2) / $exp
        $denom = [Math]::Sqrt($exp * (1.0 - $pRow) * (1.0 - $pCol))
        $z = if ($denom -gt 0) { ($obs - $exp) / $denom } else { 0.0 }
        $p = Get-NormalTwoSidedP $z
        $cellList.Add([pscustomobject]@{
            num = $num
            week = $w
            obs = [int]$obs
            exp = $exp
            z = $z
            p = $p
            q = 1.0
        })
    }
}
$h2P = Get-ChiSquarePValue $h2Chi2 114

# Benjamini-Hochberg FDR on 156 cells
$mCells = $cellList.Count
$sortedCells = @($cellList | Sort-Object p)
$minQ = 1.0
for ($idx = $mCells - 1; $idx -ge 0; $idx--) {
    $rank = $idx + 1
    $qVal = $sortedCells[$idx].p * $mCells / $rank
    if ($qVal -lt $minQ) { $minQ = $qVal }
    if ($minQ -gt 1.0) { $minQ = 1.0 }
    $sortedCells[$idx].q = $minQ
}
$rawSigCount  = @($sortedCells | Where-Object { $_.p -lt 0.05 }).Count
$bonfAlpha    = 0.05 / $mCells
$bonfSigCount = @($sortedCells | Where-Object { $_.p -lt $bonfAlpha }).Count
$fdrSigCount  = @($sortedCells | Where-Object { $_.q -lt 0.05 }).Count
$topCells     = @($sortedCells | Select-Object -First 8)

# Tail-digit (0..9) x 4 weeks contingency (df=27)
$tailRowTot = New-Object 'int[]' 10
for ($t = 0; $t -le 9; $t++) {
    for ($w = 1; $w -le 4; $w++) { $tailRowTot[$t] += $weekTailCounts[$t, $w] }
}
$h2TailChi2 = 0.0
for ($t = 0; $t -le 9; $t++) {
    for ($w = 1; $w -le 4; $w++) {
        $exp = [double]$tailRowTot[$t] * ($weekDrawCounts[$w] * 5.0) / $totalBalls
        $obs = [double]$weekTailCounts[$t, $w]
        $h2TailChi2 += [Math]::Pow($obs - $exp, 2) / $exp
    }
}
$h2TailP = Get-ChiSquarePValue $h2TailChi2 27

# --- H3: Within-Month Coverage & Concentration (Monte Carlo) ---
$byMonth = @{}
foreach ($d in $draws) {
    if (-not $byMonth.ContainsKey($d.yearMonth)) {
        $byMonth[$d.yearMonth] = New-Object System.Collections.Generic.List[object]
    }
    $byMonth[$d.yearMonth].Add($d)
}

$fullMonths = @($byMonth.GetEnumerator() | Where-Object { $_.Value.Count -ge 24 } | Sort-Object Name)
$obsDistinctSum = 0.0
$obsMaxFreqSum  = 0.0
$obsZeroCountSum = 0.0
$monthDrawSizes = @()

foreach ($mEntry in $fullMonths) {
    $mDraws = $mEntry.Value
    $monthDrawSizes += $mDraws.Count
    $mc = New-Object 'int[]' 40
    foreach ($md in $mDraws) {
        foreach ($x in $md.nums) { $mc[[int]$x]++ }
    }
    $dist = 0
    $maxF = 0
    for ($num = 1; $num -le 39; $num++) {
        if ($mc[$num] -gt 0) { $dist++ }
        if ($mc[$num] -gt $maxF) { $maxF = $mc[$num] }
    }
    $obsDistinctSum += $dist
    $obsMaxFreqSum  += $maxF
    $obsZeroCountSum += (39 - $dist)
}

$numFullMonths = $fullMonths.Count
$obsMeanDistinct = $obsDistinctSum / $numFullMonths
$obsMeanMaxFreq  = $obsMaxFreqSum / $numFullMonths
$obsMeanZero     = $obsZeroCountSum / $numFullMonths

# Monte Carlo simulation matching exact monthly draw counts
$rng = New-Object System.Random(20260101)
$simDistinctMeans = New-Object 'double[]' $MonteCarloRuns
$simMaxFreqMeans  = New-Object 'double[]' $MonteCarloRuns
$pool = New-Object 'int[]' 39
for ($k = 0; $k -lt 39; $k++) { $pool[$k] = $k + 1 }

for ($r = 0; $r -lt $MonteCarloRuns; $r++) {
    $dSum = 0.0
    $mSum = 0.0
    foreach ($mSize in $monthDrawSizes) {
        $mc = New-Object 'int[]' 40
        for ($t = 0; $t -lt $mSize; $t++) {
            # Partial Fisher-Yates for 5 draws
            for ($s = 0; $s -lt 5; $s++) {
                $j = $rng.Next($s, 39)
                $tmp = $pool[$s]
                $pool[$s] = $pool[$j]
                $pool[$j] = $tmp
                $mc[$pool[$s]]++
            }
        }
        $dist = 0
        $maxF = 0
        for ($num = 1; $num -le 39; $num++) {
            if ($mc[$num] -gt 0) { $dist++ }
            if ($mc[$num] -gt $maxF) { $maxF = $mc[$num] }
        }
        $dSum += $dist
        $mSum += $maxF
    }
    $simDistinctMeans[$r] = $dSum / $numFullMonths
    $simMaxFreqMeans[$r]  = $mSum / $numFullMonths
}

$simMeanDist = ($simDistinctMeans | Measure-Object -Average).Average
$simMeanMax  = ($simMaxFreqMeans | Measure-Object -Average).Average
$distExtremes = @($simDistinctMeans | Where-Object { [Math]::Abs($_ - $simMeanDist) -ge [Math]::Abs($obsMeanDistinct - $simMeanDist) }).Count
$maxExtremes  = @($simMaxFreqMeans | Where-Object { [Math]::Abs($_ - $simMeanMax) -ge [Math]::Abs($obsMeanMaxFreq - $simMeanMax) }).Count
$h3DistP = ($distExtremes + 1.0) / ($MonteCarloRuns + 1.0)
$h3MaxP  = ($maxExtremes + 1.0) / ($MonteCarloRuns + 1.0)

# --- H4: Weekday Effect (Mon-Sat, 39 x 6, df=190) & Lag-1 / Lag-6 Repeat ---
$dowDrawCounts = New-Object 'int[]' 7
$dowNumCounts  = New-Object 'int[,]' 40, 7
for ($i = 0; $i -lt $N; $i++) {
    $dow = [int]$draws[$i].dayOfWeek
    if ($dow -ge 1 -and $dow -le 6) {
        $dowDrawCounts[$dow]++
        foreach ($x in $draws[$i].nums) { $dowNumCounts[[int]$x, $dow]++ }
    }
}
$dowTotalBalls = 0.0
for ($d = 1; $d -le 6; $d++) { $dowTotalBalls += $dowDrawCounts[$d] * 5.0 }
$dowNumTot = New-Object 'int[]' 40
for ($num = 1; $num -le 39; $num++) {
    for ($d = 1; $d -le 6; $d++) { $dowNumTot[$num] += $dowNumCounts[$num, $d] }
}
$h4DowChi2 = 0.0
for ($num = 1; $num -le 39; $num++) {
    for ($d = 1; $d -le 6; $d++) {
        $exp = [double]$dowNumTot[$num] * ($dowDrawCounts[$d] * 5.0) / $dowTotalBalls
        $obs = [double]$dowNumCounts[$num, $d]
        if ($exp -gt 0) { $h4DowChi2 += [Math]::Pow($obs - $exp, 2) / $exp }
    }
}
$h4DowP = Get-ChiSquarePValue $h4DowChi2 190

# Theoretical Hypergeometric(39, 5, 5): mean = 25/39, var = 5*(5/39)*(34/39)*(34/38)
$theoMeanRepeat = 25.0 / 39.0
$theoVarRepeat  = 5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0)
$theoSdRepeat   = [Math]::Sqrt($theoVarRepeat)
$theoAtLeast1   = 1.0 - (34.0*33.0*32.0*31.0*30.0) / (39.0*38.0*37.0*36.0*35.0)

function Test-LagRepeat([int]$lag) {
    $pairs = $N - $lag
    $sumRep = 0
    $atLeast1 = 0
    for ($i = $lag; $i -lt $N; $i++) {
        $prev = $draws[$i - $lag].nums
        $curr = $draws[$i].nums
        $hits = 0
        foreach ($x in $curr) {
            if ($prev -contains $x) { $hits++ }
        }
        $sumRep += $hits
        if ($hits -ge 1) { $atLeast1++ }
    }
    $meanRep = $sumRep / [double]$pairs
    $z = ($meanRep - $theoMeanRepeat) / ($theoSdRepeat / [Math]::Sqrt($pairs))
    $p = Get-NormalTwoSidedP $z
    return [pscustomobject]@{
        lag = $lag
        pairs = $pairs
        mean = $meanRep
        atLeast1Pct = 100.0 * $atLeast1 / $pairs
        z = $z
        p = $p
    }
}

$lag1  = Test-LagRepeat 1
$lag6  = Test-LagRepeat 6
$lag26 = Test-LagRepeat 26  # ~1 month lag

# --- H5: Strict Walk-Forward Out-of-Sample Backtest ---
if ($WarmupDraws -ge ($N - 50)) { $WarmupDraws = [int]($N / 3) }
$evalCount = $N - $WarmupDraws

$histWeekNum = New-Object 'int[,]' 40, 5
for ($i = 0; $i -lt $WarmupDraws; $i++) {
    $w = [int]$draws[$i].weekOfMonth
    foreach ($x in $draws[$i].nums) { $histWeekNum[[int]$x, $w]++ }
}

$strategies = [ordered]@{
    "WeekHot5 (歷史同週次最熱5號)"    = @{ hits = (New-Object 'int[]' 6); totalHits = 0; prize = 0L }
    "WeekCold5 (歷史同週次最冷5號)"   = @{ hits = (New-Object 'int[]' 6); totalHits = 0; prize = 0L }
    "PrevWeekLag6 (上週同期6期前號碼)" = @{ hits = (New-Object 'int[]' 6); totalHits = 0; prize = 0L }
    "PrevDrawLag1 (上一期連莊策略)"    = @{ hits = (New-Object 'int[]' 6); totalHits = 0; prize = 0L }
    "FixedBaseline (固定對照號)"       = @{ hits = (New-Object 'int[]' 6); totalHits = 0; prize = 0L }
}
$fixedPick = @(1, 10, 20, 30, 39)

for ($i = $WarmupDraws; $i -lt $N; $i++) {
    $w = [int]$draws[$i].weekOfMonth
    $actual = $draws[$i].nums

    # Rank numbers strictly from past counts in week $w
    $rankArr = for ($num = 1; $num -le 39; $num++) {
        [pscustomobject]@{ num = $num; cnt = $histWeekNum[$num, $w] }
    }
    $hotPick  = @($rankArr | Sort-Object -Property @{Expression="cnt";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5 | ForEach-Object { $_.num })
    $coldPick = @($rankArr | Sort-Object -Property @{Expression="cnt";Ascending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5 | ForEach-Object { $_.num })
    $lag6Pick = $draws[$i - 6].nums
    $lag1Pick = $draws[$i - 1].nums

    $picks = @{
        "WeekHot5 (歷史同週次最熱5號)"    = $hotPick
        "WeekCold5 (歷史同週次最冷5號)"   = $coldPick
        "PrevWeekLag6 (上週同期6期前號碼)" = $lag6Pick
        "PrevDrawLag1 (上一期連莊策略)"    = $lag1Pick
        "FixedBaseline (固定對照號)"       = $fixedPick
    }

    foreach ($k in $strategies.Keys) {
        $pk = $picks[$k]
        $h = 0
        foreach ($x in $pk) {
            if ($actual -contains $x) { $h++ }
        }
        $strategies[$k].hits[$h]++
        $strategies[$k].totalHits += $h
        $strategies[$k].prize += (Get-Prize $h)
    }

    # Update history AFTER evaluating draw $i (no lookahead!)
    foreach ($x in $actual) { $histWeekNum[[int]$x, $w]++ }
}

# --- Generate Markdown Report ---
$reportDir = Split-Path -Parent $ReportPath
if ($reportDir -and -not (Test-Path $reportDir)) {
    New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
}

$sb = New-Object System.Text.StringBuilder
$bt = '`'
[void]$sb.AppendLine('# 今彩539「每月4週週期」與統計規律實證驗證報告')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **資料來源**：台灣彩券官方 API（${bt}Daily539Result${bt}）")
[void]$sb.AppendLine("- **分析期間**：$firstDate ～ $lastDate（共 **$N 期**，累計開出 **$($N * 5)** 顆球）")
[void]$sb.AppendLine('- **統計顯著水準**：α = 0.05（多重檢定採 Bonferroni 與 Benjamini-Hochberg FDR 校正）')
[void]$sb.AppendLine('')

# Executive summary
$h1Verdict = if ($h1P -lt 0.05) { "拒絕均勻假設（p = $([Math]::Round($h1P,4))）" } else { "**無法拒絕完全隨機**（p = $([Math]::Round($h1P,4))）" }
$h2Verdict = if ($h2P -lt 0.05) { "達顯著差異（p = $([Math]::Round($h2P,4))）" } else { "**無法拒絕獨立隨機**（p = $([Math]::Round($h2P,4))）" }
$h2FdrVerdict = if ($fdrSigCount -gt 0) { "有 $fdrSigCount 組通過 FDR 校正" } else { "**0 組**通過 Bonferroni 或 BH-FDR 校正" }
$h4DowVerdict = if ($h4DowP -lt 0.05) { "達顯著（p = $([Math]::Round($h4DowP,4))）" } else { "**無顯著星期效應**（p = $([Math]::Round($h4DowP,4))）" }

[void]$sb.AppendLine('## 核心結論總覽')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 檢定項目 | 檢定統計量 | p-value | 統計判讀 |')
[void]$sb.AppendLine('| :--- | :---: | :---: | :--- |')
[void]$sb.AppendLine("| **H1 全域 39 號均勻性** | χ² = $([Math]::Round($h1Chi2,2)) (df=38) | $([Math]::Round($h1P,4)) | $h1Verdict |")
[void]$sb.AppendLine("| **H2 每月 4 週 × 39 號分佈** | χ² = $([Math]::Round($h2Chi2,2)) (df=114) | $([Math]::Round($h2P,4)) | $h2Verdict；156 格個別檢定中 $h2FdrVerdict |")
[void]$sb.AppendLine("| **H2b 每月 4 週 × 尾數 (0–9)** | χ² = $([Math]::Round($h2TailChi2,2)) (df=27) | $([Math]::Round($h2TailP,4)) | $(if ($h2TailP -lt 0.05) { '達顯著差異' } else { '**無顯著尾數週期差異**' }) |")
[void]$sb.AppendLine("| **H3 單月覆蓋號碼數（蒙地卡羅）** | 實測 $([Math]::Round($obsMeanDistinct,2)) vs 模擬 $([Math]::Round($simMeanDist,2)) | $([Math]::Round($h3DistP,4)) | $(if ($h3DistP -lt 0.05) { '單月覆蓋數偏離隨機' } else { '**符合完全隨機月內覆蓋率**' }) |")
[void]$sb.AppendLine("| **H4a 星期一～六效應** | χ² = $([Math]::Round($h4DowChi2,2)) (df=190) | $([Math]::Round($h4DowP,4)) | $h4DowVerdict |")
[void]$sb.AppendLine("| **H4b 相鄰期連莊（Lag-1）** | 均重複 $([Math]::Round($lag1.mean,4))（z=$([Math]::Round($lag1.z,2))） | $([Math]::Round($lag1.p,4)) | $(if ($lag1.p -lt 0.05) { '偏離理論值' } else { '**與理論 0.6410 一致**' }) |")
[void]$sb.AppendLine("| **H4c 隔週同期重複（Lag-6）** | 均重複 $([Math]::Round($lag6.mean,4))（z=$([Math]::Round($lag6.z,2))） | $([Math]::Round($lag6.p,4)) | $(if ($lag6.p -lt 0.05) { '偏離理論值' } else { '**與理論 0.6410 一致**' }) |")
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 一、H1 全域號碼均勻性檢定')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- 每號理論期望出現次數：**$([Math]::Round($expectedPerNum, 2)) 次**")
[void]$sb.AppendLine("- 卡方統計量：χ² = $([Math]::Round($h1Chi2, 4))，自由度 df = 38，p = $([Math]::Round($h1P, 4))")
[void]$sb.AppendLine('')
[void]$sb.AppendLine("**最熱前 5 號**：" + (($topHot | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt} ($($_.obs)次)" }) -join "、"))
[void]$sb.AppendLine('')
[void]$sb.AppendLine("**最冷前 5 號**：" + (($topCold | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt} ($($_.obs)次)" }) -join "、"))
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 二、H2 每月 4 週（W1–W4）週期分佈檢定')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('將每月依日期切分為 4 個區段：W1（1–7日）、W2（8–14日）、W3（15–21日）、W4（22日–月底）。')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 月內週次 | 開獎期數 | 平均和值（理論 100.0） | 平均奇數顆數（理論 2.564） |')
[void]$sb.AppendLine('| :---: | :---: | :---: | :---: |')
for ($w = 1; $w -le 4; $w++) {
    $avgS = $weekSumTotals[$w] / $weekDrawCounts[$w]
    $avgO = $weekOddTotals[$w] / $weekDrawCounts[$w]
    [void]$sb.AppendLine("| **W$w** | $($weekDrawCounts[$w]) | $([Math]::Round($avgS, 2)) | $([Math]::Round($avgO, 3)) |")
}
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **整體 39 × 4 獨立性檢定**：χ² = $([Math]::Round($h2Chi2, 4))，df = 114，p = $([Math]::Round($h2P, 4))")
[void]$sb.AppendLine('- **156 組（39 號 × 4 週）多重檢定校正結果**：')
[void]$sb.AppendLine("  - 未校正 p < 0.05 組數：**$rawSigCount 組**（純隨機下期望約 **7.8 組**）")
[void]$sb.AppendLine("  - 通過 **Bonferroni 校正**（p < $([Math]::Round($bonfAlpha, 5))）：**$bonfSigCount 組**")
[void]$sb.AppendLine("  - 通過 **Benjamini-Hochberg FDR**（q < 0.05）：**$fdrSigCount 組**")
[void]$sb.AppendLine('')
[void]$sb.AppendLine('### 偏差最顯眼的前 8 組（號碼 × 月內週次）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 號碼 | 月內週次 | 實際次數 | 期望次數 | 標準化殘差 z | 原始 p-value | BH-FDR q-value |')
[void]$sb.AppendLine('| :---: | :---: | :---: | :---: | :---: | :---: | :---: |')
foreach ($c in $topCells) {
    [void]$sb.AppendLine("| ${bt}$($c.num.ToString('00'))${bt} | W$($c.week) | $($c.obs) | $([Math]::Round($c.exp, 2)) | $([Math]::Round($c.z, 2)) | $([Math]::Round($c.p, 4)) | $([Math]::Round($c.q, 4)) |")
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine("## 三、H3 單月 4 週覆蓋率與集中度（蒙地卡羅模擬 $MonteCarloRuns 次）")
[void]$sb.AppendLine('')
[void]$sb.AppendLine("針對資料內 **$numFullMonths 個完整月份**（單月 ≥ 24 期），檢驗一個月 4 週內是否「特別容易出滿 39 號」或「特定熱號異常霸榜」：")
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 單月指標 | 實測平均 | 隨機模擬平均 | 雙尾經驗 p-value |')
[void]$sb.AppendLine('| :--- | :---: | :---: | :---: |')
[void]$sb.AppendLine("| 單月至少開出 1 次的不重複號碼數（滿分 39） | $([Math]::Round($obsMeanDistinct, 2)) | $([Math]::Round($simMeanDist, 2)) | $([Math]::Round($h3DistP, 4)) |")
[void]$sb.AppendLine("| 單月完全未開出的「遺漏號」個數 | $([Math]::Round($obsMeanZero, 2)) | $([Math]::Round(39.0 - $simMeanDist, 2)) | $([Math]::Round($h3DistP, 4)) |")
[void]$sb.AppendLine("| 單月最旺號碼的最高開出次數 | $([Math]::Round($obsMeanMaxFreq, 2)) | $([Math]::Round($simMeanMax, 2)) | $([Math]::Round($h3MaxP, 4)) |")
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 四、H4 星期效應與跨期重複性（連莊 / 隔週同期 / 隔月同期）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **星期一～六 × 39 號獨立性檢定**：χ² = $([Math]::Round($h4DowChi2, 4))，df = 190，p = $([Math]::Round($h4DowP, 4))")
[void]$sb.AppendLine("- **理論基準**：任意兩期獨立開獎，平均重複球數為 **0.6410 顆**，至少重複 1 顆的機率為 **$([Math]::Round(100.0 * $theoAtLeast1, 2))%**。")
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 滯後期數（Lag） | 比較組數 | 實測平均重複球數 | 至少重複 1 球比例 | z-score | 雙尾 p-value |')
[void]$sb.AppendLine('| :--- | :---: | :---: | :---: | :---: | :---: |')
foreach ($lg in @($lag1, $lag6, $lag26)) {
    $lbl = switch ($lg.lag) {
        1  { 'Lag-1（相鄰期連莊）' }
        6  { 'Lag-6（約隔 1 週同期）' }
        26 { 'Lag-26（約隔 1 個月同期）' }
    }
    [void]$sb.AppendLine("| $lbl | $($lg.pairs) | $([Math]::Round($lg.mean, 4)) | $([Math]::Round($lg.atLeast1Pct, 2))% | $([Math]::Round($lg.z, 2)) | $([Math]::Round($lg.p, 4)) |")
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('## 五、H5 樣本外滾動回測（Walk-Forward Out-of-Sample Backtest）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **暖機期**：前 **$WarmupDraws 期**（僅供累積初始週次統計，不計入績效）")
[void]$sb.AppendLine("- **樣本外盲測期**：後 **$evalCount 期**（每期嚴格只用「當期之前」的歷史數據選 5 號，每期投注 1 注 NT`$50，總成本 NT`$$([string]::Format('{0:N0}', $evalCount * 50))）")
[void]$sb.AppendLine('- **理論隨機基準**：平均命中 **0.6410 球/期**，理論返還率 **55.84%**（ROI **-44.16%**）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 策略名稱 | 均命中球數 | z-score (p) | 2星 | 3星 | 4星 | 5星 | 總獎金 (NT$) | 返還率 RTP | 報酬率 ROI |')
[void]$sb.AppendLine('| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |')
$cost = $evalCount * 50.0
foreach ($k in $strategies.Keys) {
    $st = $strategies[$k]
    $avgH = $st.totalHits / [double]$evalCount
    $zH = ($avgH - $theoMeanRepeat) / ($theoSdRepeat / [Math]::Sqrt($evalCount))
    $pH = Get-NormalTwoSidedP $zH
    $rtp = 100.0 * $st.prize / $cost
    $roi = $rtp - 100.0
    [void]$sb.AppendLine("| $k | $([Math]::Round($avgH, 4)) | $([Math]::Round($zH, 2)) ($([Math]::Round($pH, 3))) | $($st.hits[2]) | $($st.hits[3]) | $($st.hits[4]) | $($st.hits[5]) | $([string]::Format('{0:N0}', $st.prize)) | $([Math]::Round($rtp, 2))% | $([Math]::Round($roi, 2))% |")
}
[void]$sb.AppendLine('')
[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("*本報告由 ${bt}.agents/skills/lottery-539-verifier/scripts/verify_539.ps1${bt} 自動產生，所有統計均基於台灣彩券官方歷史開獎資料，僅供學術與機率統計驗證參考，不構成任何投注建議。*")

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fullReportPath = if ([System.IO.Path]::IsPathRooted($ReportPath)) { $ReportPath } else { Join-Path (Get-Location) $ReportPath }
[System.IO.File]::WriteAllText($fullReportPath, $sb.ToString(), $utf8NoBom)

# Write dynamic structured summary JSON for dashboard scorecard
$summaryObj = [pscustomobject]@{
    generatedAt        = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    totalVerifiedDraws = $N
    dateRange          = "$firstDate ～ $lastDate"
    h1UniformP         = [Math]::Round($h1P, 4)
    h2FourWeekP        = [Math]::Round($h2P, 4)
    h2FdrSig           = $fdrSigCount
    h2TailP            = [Math]::Round($h2TailP, 4)
    h3DistinctMean     = [Math]::Round($obsMeanDistinct, 2)
    h3DistinctP        = [Math]::Round($h3DistP, 4)
    h4DowP             = [Math]::Round($h4DowP, 4)
    lag1Repeat         = [Math]::Round($lag1.mean, 4)
    lag1P              = [Math]::Round($lag1.p, 4)
    lag6Repeat         = [Math]::Round($lag6.mean, 4)
    lag6P              = [Math]::Round($lag6.p, 4)
    theoRepeat         = [Math]::Round($theoMeanRepeat, 4)
    theoRtpPct         = 55.84
    theoUniformNll     = 13.2634
}
$sumDir = Split-Path -Parent $SummaryJsonPath
if ($sumDir -and -not (Test-Path $sumDir)) { New-Item -ItemType Directory -Path $sumDir -Force | Out-Null }
$fullSumPath = if ([System.IO.Path]::IsPathRooted($SummaryJsonPath)) { $SummaryJsonPath } else { Join-Path (Get-Location) $SummaryJsonPath }
[System.IO.File]::WriteAllText($fullSumPath, ($summaryObj | ConvertTo-Json -Depth 4 -Compress), $utf8NoBom)

Write-Host "Verification complete! Report written to: $ReportPath | Summary JSON: $SummaryJsonPath"
Write-Host "Summary -> N=$N | H1 p=$([Math]::Round($h1P,4)) | H2(4-week) p=$([Math]::Round($h2P,4)) (FDR sig=$fdrSigCount) | H4(dow) p=$([Math]::Round($h4DowP,4)) | Lag1 p=$([Math]::Round($lag1.p,4)) | Lag6 p=$([Math]::Round($lag6.p,4))"
