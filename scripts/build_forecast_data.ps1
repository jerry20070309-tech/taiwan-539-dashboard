param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutJsonPath = "web/data/dashboard.json",
    [string]$OutJsPath = "web/data/dashboard.js",
    [int]$TrainWindow = 316
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $DataPath)) {
    throw "Data file not found: $DataPath"
}

$raw = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allDraws = @($raw | Sort-Object period)
$totalDraws = $allDraws.Count
if ($totalDraws -lt 60) { throw "Insufficient draws ($totalDraws)." }

$latest = $allDraws[$totalDraws - 1]
$latestDt = [datetime]::ParseExact($latest.date, "yyyy-MM-dd", $null)
$trainStartIdx = [Math]::Max(0, $totalDraws - $TrainWindow)
$trainDraws = @($allDraws[$trainStartIdx..($totalDraws - 1)])
$T = $trainDraws.Count

Write-Host "Building next-week forecast data from $totalDraws total draws (Training window: last $T draws, $($trainDraws[0].date) to $($latest.date))..."

# --- Compute Current Causal Gaps & Rolling-20 Freq as of Latest Draw ---
$lastSeen = New-Object 'int[]' 40
for ($n = 1; $n -le 39; $n++) { $lastSeen[$n] = -1 }
for ($i = 0; $i -lt $totalDraws; $i++) {
    foreach ($x in $allDraws[$i].nums) { $lastSeen[[int]$x] = $i }
}
$curGaps = New-Object 'double[]' 40
for ($n = 1; $n -le 39; $n++) {
    $curGaps[$n] = if ($lastSeen[$n] -lt 0) { 7.8 } else { [double]($totalDraws - $lastSeen[$n]) }
}
$curFreq20 = New-Object 'double[]' 40
$wStart = [Math]::Max(0, $totalDraws - 20)
for ($i = $wStart; $i -lt $totalDraws; $i++) {
    foreach ($x in $allDraws[$i].nums) { $curFreq20[[int]$x] += 1.0 }
}

# --- Fit Model A & Model B Probability Tables on Training Window ---
$slotCount     = New-Object 'double[,]' 5, 40
$slotWeekCount = New-Object 'double[,,]' 5, 5, 40
$slotDowCount  = New-Object 'double[,,]' 5, 7, 40
$slotLag1      = New-Object 'double[,,]' 5, 40, 40
$slotLag6      = New-Object 'double[,,]' 5, 40, 40

$ballCount     = New-Object 'double[]' 40
$ballWeekCount = New-Object 'double[,]' 5, 40
$ballDowCount  = New-Object 'double[,]' 7, 40
$ballLag1      = New-Object 'double[,]' 40, 40
$ballLag6      = New-Object 'double[,]' 40, 40
$pairCooccur   = New-Object 'double[,]' 40, 40

$weekT = New-Object 'double[]' 5
$dowT  = New-Object 'double[]' 7
$prev1Denom = New-Object 'double[]' 40
$prev6Denom = New-Object 'double[]' 40

for ($idx = $trainStartIdx; $idx -lt $totalDraws; $idx++) {
    $d = $allDraws[$idx]
    $w = [int]$d.weekOfMonth
    $dow = [int]$d.dayOfWeek
    $nums = $d.nums

    $weekT[$w] += 1.0
    if ($dow -ge 1 -and $dow -le 6) { $dowT[$dow] += 1.0 }

    for ($s = 0; $s -lt 5; $s++) {
        $n = [int]$nums[$s]
        $slotCount[$s, $n] += 1.0
        $slotWeekCount[$s, $w, $n] += 1.0
        if ($dow -ge 1 -and $dow -le 6) { $slotDowCount[$s, $dow, $n] += 1.0 }
        $ballCount[$n] += 1.0
        $ballWeekCount[$w, $n] += 1.0
        if ($dow -ge 1 -and $dow -le 6) { $ballDowCount[$dow, $n] += 1.0 }
    }

    for ($a = 0; $a -lt 5; $a++) {
        $na = [int]$nums[$a]
        for ($b = 0; $b -lt 5; $b++) {
            if ($a -ne $b) {
                $nb = [int]$nums[$b]
                $pairCooccur[$na, $nb] += 1.0
            }
        }
    }

    if (($idx - 1) -ge $trainStartIdx) {
        $p1 = $allDraws[$idx - 1].nums
        foreach ($pm in $p1) {
            $pmi = [int]$pm
            $prev1Denom[$pmi] += 1.0
            for ($s = 0; $s -lt 5; $s++) {
                $ci = [int]$nums[$s]
                $slotLag1[$s, $pmi, $ci] += 1.0
                $ballLag1[$pmi, $ci] += 1.0
            }
        }
    }
    if (($idx - 6) -ge $trainStartIdx) {
        $p6 = $allDraws[$idx - 6].nums
        foreach ($pm in $p6) {
            $pmi = [int]$pm
            $prev6Denom[$pmi] += 1.0
            for ($s = 0; $s -lt 5; $s++) {
                $ci = [int]$nums[$s]
                $slotLag6[$s, $pmi, $ci] += 1.0
                $ballLag6[$pmi, $ci] += 1.0
            }
        }
    }
}

$coLift = New-Object 'double[,]' 40, 40
$baseCond = 4.0 / 38.0
$kappaC = 20.0
for ($m = 1; $m -le 39; $m++) {
    $denom = $ballCount[$m] + $kappaC
    for ($n = 1; $n -le 39; $n++) {
        if ($n -eq $m) { $coLift[$m, $n] = 0.0 }
        else { $coLift[$m, $n] = (($pairCooccur[$m, $n] + $kappaC * $baseCond) / $denom) / $baseCond }
    }
}

function Get-Binom([int]$nVal, [int]$kVal) {
    if ($kVal -lt 0 -or $kVal -gt $nVal) { return 0.0 }
    if ($kVal -eq 0 -or $kVal -eq $nVal) { return 1.0 }
    $kUse = [Math]::Min($kVal, $nVal - $kVal)
    $res = 1.0
    for ($i = 1; $i -le $kUse; $i++) { $res = $res * ($nVal - $kUse + $i) / $i }
    return $res
}

$SLOT_PRIOR = New-Object 'double[,]' 5, 40
$TOTAL_COMB = Get-Binom 39 5
for ($s = 0; $s -lt 5; $s++) {
    $k = $s + 1
    for ($num = 1; $num -le 39; $num++) {
        $SLOT_PRIOR[$s, $num] = (Get-Binom ($num - 1) ($k - 1)) * (Get-Binom (39 - $num) (5 - $k)) / $TOTAL_COMB
    }
}

$COND_PRIOR = New-Object 'double[,,]' 5, 40, 40
for ($s = 0; $s -lt 5; $s++) {
    $k = $s + 1
    for ($pv = 0; $pv -le 39; $pv++) {
        $lo = $pv + 1
        $hi = 39 - (5 - $k)
        $den = Get-Binom (39 - $pv) (6 - $k)
        if ($den -gt 0.0) {
            for ($cn = $lo; $cn -le $hi; $cn++) {
                $COND_PRIOR[$s, $pv, $cn] = (Get-Binom (39 - $cn) (5 - $k)) / $den
            }
        }
    }
}

# --- Predict Helper Functions for Future Target Dates ---
function Invoke-PredictModelA([int]$w, [int]$dow, [int[]]$p1, [int[]]$p6, [double[]]$gaps, [double[]]$f20, [string]$feature) {
    $lifts = New-Object 'double[,]' 5, 40
    $kBase = 40.0
    $kSub  = 25.0
    for ($s = 0; $s -lt 5; $s++) {
        for ($n = 1; $n -le 39; $n++) {
            $pi = $SLOT_PRIOR[$s, $n]
            if ($pi -le 0.0) { $lifts[$s, $n] = 0.0; continue }

            $lBase = (($slotCount[$s, $n] + $kBase * $pi) / ($T + $kBase)) / $pi
            if ($feature -eq "Base") { $lifts[$s, $n] = $lBase; continue }

            $lW4 = (($slotWeekCount[$s, $w, $n] + $kSub * $pi) / ($weekT[$w] + $kSub)) / $pi
            if ($feature -eq "W4") { $lifts[$s, $n] = $lW4; continue }

            $lDow = if ($dow -ge 1 -and $dow -le 6 -and $dowT[$dow] -gt 0) {
                (($slotDowCount[$s, $dow, $n] + $kSub * $pi) / ($dowT[$dow] + $kSub)) / $pi
            } else { $lBase }
            if ($feature -eq "DOW") { $lifts[$s, $n] = $lDow; continue }

            $sumL1 = 0.0
            foreach ($m in $p1) {
                $mi = [int]$m
                $sumL1 += (($slotLag1[$s, $mi, $n] + $kSub * $pi) / ($prev1Denom[$mi] + $kSub)) / $pi
            }
            $lL1 = $sumL1 / 5.0
            if ($feature -eq "Lag1") { $lifts[$s, $n] = $lL1; continue }

            $sumL6 = 0.0
            foreach ($m in $p6) {
                $mi = [int]$m
                $sumL6 += (($slotLag6[$s, $mi, $n] + $kSub * $pi) / ($prev6Denom[$mi] + $kSub)) / $pi
            }
            $lL6 = $sumL6 / 5.0
            if ($feature -eq "Lag6") { $lifts[$s, $n] = $lL6; continue }

            $hotMult  = 1.0 + 0.35 * (($f20[$n] / (20.0 * 5.0 / 39.0)) - 1.0)
            if ($hotMult -lt 0.5) { $hotMult = 0.5 }
            $coldMult = 1.0 + 0.15 * ([Math]::Min($gaps[$n] / 7.8, 3.0) - 1.0)
            if ($coldMult -lt 0.7) { $coldMult = 0.7 }
            if ($feature -eq "HotMomentum")   { $lifts[$s, $n] = $lBase * $hotMult; continue }
            if ($feature -eq "ColdReversion") { $lifts[$s, $n] = $lBase * $coldMult; continue }

            $logVal = 0.20 * [Math]::Log($lBase) + 0.20 * [Math]::Log($lW4) +
                      0.15 * [Math]::Log($lDow) + 0.15 * [Math]::Log($lL1) +
                      0.15 * [Math]::Log($lL6) + 0.15 * [Math]::Log($lBase * $coldMult)
            $lifts[$s, $n] = [Math]::Exp($logVal)
        }
    }

    $picked = New-Object 'int[]' 5
    $steps = @()
    $prevPick = 0
    for ($s = 0; $s -lt 5; $s++) {
        $lo = $prevPick + 1
        $hi = 39 - (4 - $s)
        $rawW = New-Object 'double[]' 40
        $zSum = 0.0
        for ($n = $lo; $n -le $hi; $n++) {
            $cp = $COND_PRIOR[$s, $prevPick, $n]
            $lv = $lifts[$s, $n]
            $wv = $cp * $lv
            $rawW[$n] = $wv
            $zSum += $wv
        }

        $cands = @()
        $bestN = $lo; $bestP = -1.0
        for ($n = $lo; $n -le $hi; $n++) {
            $prob = $rawW[$n] / $zSum
            if ($prob -gt $bestP) { $bestP = $prob; $bestN = $n }
            $cands += [pscustomobject]@{ num = $n; prob = [Math]::Round($prob * 100.0, 2) }
        }
        $picked[$s] = $bestN
        $prevPick = $bestN
        $top5 = @($cands | Sort-Object -Property @{Expression="prob";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5)
        $steps += [pscustomobject]@{
            step       = $s + 1
            condition  = "區間 $lo～$hi"
            chosen     = $bestN
            chosenProb = [Math]::Round($bestP * 100.0, 2)
            top5       = $top5
        }
    }

    return [pscustomobject]@{
        picked = @($picked)
        steps  = $steps
    }
}

function Invoke-PredictModelB([int]$w, [int]$dow, [int[]]$p1, [int[]]$p6, [double[]]$gaps, [double[]]$f20, [string]$feature) {
    $marg = New-Object 'double[]' 40
    $aBase = 2.0
    $aSub  = 1.0
    $totBalls = $T * 5.0
    for ($n = 1; $n -le 39; $n++) {
        $pBase = ($ballCount[$n] + $aBase) / ($totBalls + 39.0 * $aBase)
        if ($feature -eq "Base") { $marg[$n] = $pBase; continue }

        $pW4 = ($ballWeekCount[$w, $n] + $aSub) / ($weekT[$w] * 5.0 + 39.0 * $aSub)
        if ($feature -eq "W4") { $marg[$n] = $pW4; continue }

        $pDow = if ($dow -ge 1 -and $dow -le 6 -and $dowT[$dow] -gt 0) {
            ($ballDowCount[$dow, $n] + $aSub) / ($dowT[$dow] * 5.0 + 39.0 * $aSub)
        } else { $pBase }
        if ($feature -eq "DOW") { $marg[$n] = $pDow; continue }

        $sumL1 = 0.0
        foreach ($m in $p1) {
            $mi = [int]$m
            $sumL1 += ($ballLag1[$mi, $n] + $aSub) / ($prev1Denom[$mi] * 5.0 + 39.0 * $aSub)
        }
        $pL1 = $sumL1 / 5.0
        if ($feature -eq "Lag1") { $marg[$n] = $pL1; continue }

        $sumL6 = 0.0
        foreach ($m in $p6) {
            $mi = [int]$m
            $sumL6 += ($ballLag6[$mi, $n] + $aSub) / ($prev6Denom[$mi] * 5.0 + 39.0 * $aSub)
        }
        $pL6 = $sumL6 / 5.0
        if ($feature -eq "Lag6") { $marg[$n] = $pL6; continue }

        $hotMult  = 1.0 + 0.50 * ($f20[$n] / (20.0 * 5.0 / 39.0))
        $coldMult = 1.0 + 0.25 * [Math]::Min($gaps[$n] / 7.8, 3.0)
        if ($feature -eq "HotMomentum")   { $marg[$n] = $pBase * $hotMult; continue }
        if ($feature -eq "ColdReversion") { $marg[$n] = $pBase * $coldMult; continue }

        $logVal = 0.20 * [Math]::Log($pBase) + 0.20 * [Math]::Log($pW4) +
                  0.15 * [Math]::Log($pDow) + 0.15 * [Math]::Log($pL1) +
                  0.15 * [Math]::Log($pL6) + 0.15 * [Math]::Log($pBase * $coldMult)
        $marg[$n] = [Math]::Exp($logVal)
    }

    $picked = New-Object 'int[]' 5
    $used = New-Object 'bool[]' 40
    $steps = @()

    for ($step = 0; $step -lt 5; $step++) {
        $stepScores = New-Object 'double[]' 40
        $zSum = 0.0
        for ($n = 1; $n -le 39; $n++) {
            if ($used[$n]) { continue }
            $sc = $marg[$n]
            if ($step -gt 0) {
                $logLift = 0.0
                for ($r = 0; $r -lt $step; $r++) {
                    $pr = [int]$picked[$r]
                    $lv = $coLift[$pr, $n]
                    if ($lv -lt 1e-6) { $lv = 1e-6 }
                    $logLift += [Math]::Log($lv)
                }
                $sc *= [Math]::Exp($logLift / $step)
            }
            $stepScores[$n] = $sc
            $zSum += $sc
        }

        $cands = @()
        $bestN = 1; $bestP = -1.0
        for ($n = 1; $n -le 39; $n++) {
            if ($used[$n]) { continue }
            $prob = $stepScores[$n] / $zSum
            if ($prob -gt $bestP) { $bestP = $prob; $bestN = $n }
            $cands += [pscustomobject]@{ num = $n; prob = [Math]::Round($prob * 100.0, 2) }
        }
        $picked[$step] = $bestN
        $used[$bestN] = $true

        $condText = if ($step -eq 0) { "起始第 1 球" } else { "已知 " + (($picked[0..($step-1)] | ForEach-Object { $_.ToString('00') }) -join ", ") }
        $top5 = @($cands | Sort-Object -Property @{Expression="prob";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5)
        $steps += [pscustomobject]@{
            step       = $step + 1
            condition  = $condText
            chosen     = $bestN
            chosenProb = [Math]::Round($bestP * 100.0, 2)
            top5       = $top5
        }
    }

    return [pscustomobject]@{
        picked    = @($picked | Sort-Object)
        pickOrder = @($picked)
        steps     = $steps
    }
}

# --- Generate Next 6 Upcoming Draw Dates (Next Week Mon-Sat) ---
$upcomingDates = @()
$probe = $latestDt.AddDays(1)
while ($upcomingDates.Count -lt 6) {
    if ($probe.DayOfWeek -ne [DayOfWeek]::Sunday) {
        $upcomingDates += $probe
    }
    $probe = $probe.AddDays(1)
}

$dowNames = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$features = @("Composite", "W4", "DOW", "Lag1", "Lag6", "ColdReversion", "HotMomentum", "Base")
$featureMeta = @(
    [pscustomobject]@{ id="Composite";     label="全因子複合平滑";   desc="整合 4 週週期、星期、Lag-1/Lag-6 拖牌與冷號回補之幾何加權平滑" }
    [pscustomobject]@{ id="W4";            label="每月4週 (W1–W4)";  desc="依每月第 1～4 週分區統計條件機率" }
    [pscustomobject]@{ id="DOW";           label="星期一～六";       desc="依週一至週六開獎日統計條件機率（2025 驗證 ROI 冠軍因子）" }
    [pscustomobject]@{ id="Lag1";          label="上期拖牌 (Lag-1)"; desc="依上一期 5 號之一階馬可夫轉移拖牌機率" }
    [pscustomobject]@{ id="Lag6";          label="上週同期 (Lag-6)"; desc="依 6 期前（上週同日）5 號之跨週轉移機率" }
    [pscustomobject]@{ id="ColdReversion"; label="遺漏冷號回補";     desc="依各號距上次開出之遺漏期數進行冷號加權" }
    [pscustomobject]@{ id="HotMomentum";   label="近20期熱號動能";   desc="依近 20 期出現頻率給予熱號動能加權" }
    [pscustomobject]@{ id="Base";          label="純歷史頻率基準";   desc="近一年訓練視窗之純拉普拉斯平滑頻率" }
)

# Build forecast map: forecasts[arch][feature] = array of 6 upcoming draw objects
$forecasts = @{
    ModelA = @{}
    ModelB = @{}
}

foreach ($arch in @("ModelA", "ModelB")) {
    foreach ($feat in $features) {
        $daysOut = @()
        # Simulate recursive state for multi-day next week (Lag-6 uses real draws from this week!)
        $simGaps = $curGaps.Clone()
        $simF20  = $curFreq20.Clone()
        $prevNums = @($latest.nums | ForEach-Object { [int]$_ })

        for ($dIdx = 0; $dIdx -lt 6; $dIdx++) {
            $dt = $upcomingDates[$dIdx]
            $dayNum = $dt.Day
            $w = if ($dayNum -le 7) { 1 } elseif ($dayNum -le 14) { 2 } elseif ($dayNum -le 21) { 3 } else { 4 }
            $dow = [int]$dt.DayOfWeek
            # Lag-6 uses actual historical draw from totalDraws - 6 + dIdx (all 6 are real!)
            $lag6Draw = $allDraws[$totalDraws - 6 + $dIdx]
            $p6Nums = @($lag6Draw.nums | ForEach-Object { [int]$_ })

            $res = if ($arch -eq "ModelA") {
                Invoke-PredictModelA $w $dow $prevNums $p6Nums $simGaps $simF20 $feat
            } else {
                Invoke-PredictModelB $w $dow $prevNums $p6Nums $simGaps $simF20 $feat
            }

            $daysOut += [pscustomobject]@{
                dayIndex     = $dIdx + 1
                date         = $dt.ToString("yyyy-MM-dd")
                weekday      = $dowNames[$dow]
                dayOfWeek    = $dow
                weekOfMonth  = $w
                weekLabel    = "W$w"
                lag1Source   = if ($dIdx -eq 0) { "實測上期 ($($latest.date))" } else { "遞推前日預測" }
                lag6Source   = "實測上週同期 ($($lag6Draw.date))"
                picked       = $res.picked
                steps        = $res.steps
            }

            # Advance causal state for next day in the 6-day forecast
            $prevNums = $res.picked
            for ($n = 1; $n -le 39; $n++) {
                if ($prevNums -contains $n) { $simGaps[$n] = 1.0 } else { $simGaps[$n] += 1.0 }
            }
        }
        $forecasts[$arch][$feat] = $daysOut
    }
}

# --- 39-Number Heatmap Summary (from Training Window) ---
$heatmap = @()
for ($n = 1; $n -le 39; $n++) {
    $heatmap += [pscustomobject]@{
        num    = $n
        total  = [int]$ballCount[$n]
        w1     = [int]$ballWeekCount[1, $n]
        w2     = [int]$ballWeekCount[2, $n]
        w3     = [int]$ballWeekCount[3, $n]
        w4     = [int]$ballWeekCount[4, $n]
        gap    = [int]$curGaps[$n]
        freq20 = [int]$curFreq20[$n]
    }
}

# --- Recent 12 Official Draws ---
$recentDraws = @()
$recStart = [Math]::Max(0, $totalDraws - 12)
for ($i = $totalDraws - 1; $i -ge $recStart; $i--) {
    $d = $allDraws[$i]
    $s = 0; $odd = 0
    foreach ($x in $d.nums) { $s += [int]$x; if (([int]$x % 2) -eq 1) { $odd++ } }
    $recentDraws += [pscustomobject]@{
        period      = $d.period
        date        = $d.date
        weekday     = $dowNames[[int]$d.dayOfWeek]
        weekLabel   = "W$($d.weekOfMonth)"
        nums        = @($d.nums | ForEach-Object { [int]$_ })
        sum         = $s
        oddEven     = "${odd}奇$(5-$odd)偶"
        jackpotWins = $d.jackpotWins
    }
}

# --- Dynamic Scientific Verification Scorecard (from data/verify_summary.json) ---
# Also note: multi-day forecasts feed the model's own predicted picks back as the next day's Lag-1 input
# (not a real draw), so days 2-6 are illustrative only and carry no extra predictive evidence.
$verifySumPath = "data/verify_summary.json"
$verifySum = if (Test-Path $verifySumPath) {
    Get-Content -Path $verifySumPath -Raw -Encoding UTF8 | ConvertFrom-Json
} else { $null }

$scorecard = [pscustomobject]@{
    source             = if ($verifySum) { "dynamic (verify_summary.json @ $($verifySum.generatedAt))" } else { "fallback" }
    verifiedAt         = if ($verifySum) { $verifySum.generatedAt } else { (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") }
    totalVerifiedDraws = if ($verifySum) { [int]$verifySum.totalVerifiedDraws } else { $totalDraws }
    dateRange          = if ($verifySum) { $verifySum.dateRange } else { "$($allDraws[0].date) ～ $($latest.date)" }
    h1UniformP         = if ($verifySum) { [double]$verifySum.h1UniformP } else { 0.6506 }
    h2FourWeekP        = if ($verifySum) { [double]$verifySum.h2FourWeekP } else { 0.9969 }
    h2FdrSig           = if ($verifySum) { [int]$verifySum.h2FdrSig } else { 0 }
    h4DowP             = if ($verifySum) { [double]$verifySum.h4DowP } else { 0.5690 }
    lag1Repeat         = if ($verifySum) { [double]$verifySum.lag1Repeat } else { 0.6497 }
    theoRepeat         = if ($verifySum) { [double]$verifySum.theoRepeat } else { 0.6410 }
    theoRtpPct         = 55.84
    theoUniformNll     = 13.2634
    blind2026Summary   = "2025 冠軍（算式 B × 星期一～六）在 2026 全年 316 期嚴格盲測中均命中 0.6297 球（p=0.7768）、ROI -89.24%；全 16 組逐球算式與 5 位子代理通過多重檢定校正及打敗均勻隨機基準者皆為 0。"
}

# --- Exact 575,757 Combo Structure Pre-Test Gate ---
$comboGateObj = $null
$gatePath = "data/combo_structure_gate.json"
if (Test-Path $gatePath) {
    try { $comboGateObj = Get-Content -Path $gatePath -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
}

# --- Compact 5-Year History Array for Zero-Latency In-Browser Simulator Lookback ---
$historyCompact = New-Object System.Collections.Generic.List[object]
for ($i = 0; $i -lt $totalDraws; $i++) {
    $d = $allDraws[$i]
    $historyCompact.Add(@($d.period, $d.date, @([int]$d.nums[0], [int]$d.nums[1], [int]$d.nums[2], [int]$d.nums[3], [int]$d.nums[4])))
}

# --- Optional Multi-Agent Ensemble Snapshot ---
$multiAgentObj = $null
$ensPath = "data/agent_results/ensemble.json"
if (Test-Path $ensPath) {
    try {
        $multiAgentObj = Get-Content -Path $ensPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-Warning "Could not load multi-agent ensemble: $($_.Exception.Message)"
    }
}

# --- Optional 13-Year 8-Model Advanced ML/Statistical Benchmark ---
$advancedModelsObj = $null
$advPath = "data/advanced_models.json"
if (Test-Path $advPath) {
    try {
        $advancedModelsObj = Get-Content -Path $advPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-Warning "Could not load advanced models JSON: $($_.Exception.Message)"
    }
}

# --- Optional 42-Strategy 13-Year Previous-Draw Backtest Suite ---
$prevSuiteObj = $null
$prevSuitePath = "results/goal_prev_draw_suite.json"
if (Test-Path $prevSuitePath) {
    try {
        $prevSuiteObj = Get-Content -Path $prevSuitePath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-Warning "Could not load prev-draw suite JSON: $($_.Exception.Message)"
    }
}

$payload = [pscustomobject]@{
    generatedAt    = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    totalDraws     = $totalDraws
    trainWindow    = $T
    trainRange     = "$($trainDraws[0].date) ～ $($latest.date)"
    latestDraw     = [pscustomobject]@{
        period    = $latest.period
        date      = $latest.date
        weekday   = $dowNames[[int]$latest.dayOfWeek]
        weekLabel = "W$($latest.weekOfMonth)"
        nums      = @($latest.nums | ForEach-Object { [int]$_ })
    }
    nextWeekRange  = "$($upcomingDates[0].ToString('yyyy-MM-dd')) ～ $($upcomingDates[5].ToString('yyyy-MM-dd'))"
    features       = $featureMeta
    forecasts      = $forecasts
    heatmap        = $heatmap
    recentDraws    = $recentDraws
    scorecard      = $scorecard
    comboGate      = $comboGateObj
    multiAgent     = $multiAgentObj
    advancedModels = $advancedModelsObj
    prevDrawSuite  = $prevSuiteObj
    historyCompact = $historyCompact.ToArray()
}

$outDir = Split-Path -Parent $OutJsonPath
if ($outDir -and -not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$jsonText = $payload | ConvertTo-Json -Depth 10 -Compress
$fullJson = if ([System.IO.Path]::IsPathRooted($OutJsonPath)) { $OutJsonPath } else { Join-Path (Get-Location) $OutJsonPath }
$fullJs   = if ([System.IO.Path]::IsPathRooted($OutJsPath)) { $OutJsPath } else { Join-Path (Get-Location) $OutJsPath }

[System.IO.File]::WriteAllText($fullJson, $jsonText, $utf8NoBom)
[System.IO.File]::WriteAllText($fullJs, "window.LOTTERY_539_DATA = $jsonText;", $utf8NoBom)

Write-Host "Forecast dashboard data generated!"
Write-Host "Latest draw: $($latest.period) ($($latest.date)) | Next week: $($payload.nextWeekRange)"
Write-Host "Saved: $OutJsonPath & $OutJsPath"
