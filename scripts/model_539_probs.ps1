param(
    [string]$DataPath = "data/daily539.json",
    [string]$ReportPath = "reports/539-ball-by-ball-report.md"
)

$ErrorActionPreference = "Stop"

# --- Statistical Helpers ---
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
        5 { return 8000000L }
        4 { return 20000L }
        3 { return 300L }
        2 { return 50L }
        default { return 0L }
    }
}

# Theoretical Hypergeometric(39, 5, 5) constants
$THEO_MEAN_HITS = 25.0 / 39.0
$THEO_SD_HITS   = [Math]::Sqrt(5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0))
$THEO_UNIF_NLL  = [Math]::Log(575757.0)  # ~13.26344
$LN_120         = [Math]::Log(120.0)

function Get-Binom([int]$nVal, [int]$kVal) {
    if ($kVal -lt 0 -or $kVal -gt $nVal) { return 0.0 }
    if ($kVal -eq 0 -or $kVal -eq $nVal) { return 1.0 }
    $kUse = [Math]::Min($kVal, $nVal - $kVal)
    $res = 1.0
    for ($i = 1; $i -le $kUse; $i++) {
        $res = $res * ($nVal - $kUse + $i) / $i
    }
    return $res
}

# Exact theoretical marginal order-statistic prior pi_k(n) = C(n-1, k-1)*C(39-n, 5-k) / C(39, 5)
# slot s in 0..4 corresponds to k = s + 1
$SLOT_PRIOR = New-Object 'double[,]' 5, 40
$TOTAL_COMB = Get-Binom 39 5
for ($s = 0; $s -lt 5; $s++) {
    $k = $s + 1
    for ($num = 1; $num -le 39; $num++) {
        $SLOT_PRIOR[$s, $num] = (Get-Binom ($num - 1) ($k - 1)) * (Get-Binom (39 - $num) (5 - $k)) / $TOTAL_COMB
    }
}

# Exact conditional order-statistic prior lookup table COND_PRIOR[s, prevVal, candNum]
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

# --- Load & Index Data ---
if (-not (Test-Path $DataPath)) {
    throw "Data file not found: $DataPath"
}

$raw = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allDraws = @($raw | Sort-Object period)
$totalN = $allDraws.Count

# Precompute strictly causal (past-only) gap and rolling-20 frequency for every draw index i
$gapsByIdx   = New-Object 'object[]' $totalN
$freq20ByIdx = New-Object 'object[]' $totalN

$lastSeen = New-Object 'int[]' 40
for ($n = 1; $n -le 39; $n++) { $lastSeen[$n] = -1 }

for ($i = 0; $i -lt $totalN; $i++) {
    $g = New-Object 'double[]' 40
    $f = New-Object 'double[]' 40
    for ($n = 1; $n -le 39; $n++) {
        if ($lastSeen[$n] -lt 0) { $g[$n] = 7.8 } else { $g[$n] = [double]($i - $lastSeen[$n]) }
    }
    $startWin = [Math]::Max(0, $i - 20)
    $winLen = $i - $startWin
    if ($winLen -gt 0) {
        for ($j = $startWin; $j -lt $i; $j++) {
            foreach ($x in $allDraws[$j].nums) { $f[[int]$x] += 1.0 }
        }
        $scale = 20.0 / $winLen
        for ($n = 1; $n -le 39; $n++) { $f[$n] *= $scale }
    } else {
        for ($n = 1; $n -le 39; $n++) { $f[$n] = 20.0 * 5.0 / 39.0 }
    }
    $gapsByIdx[$i]   = $g
    $freq20ByIdx[$i] = $f

    foreach ($x in $allDraws[$i].nums) { $lastSeen[[int]$x] = $i }
}

# Build index lists by year
$idx2024 = @()
$idx2025 = @()
$idx2026 = @()
for ($i = 0; $i -lt $totalN; $i++) {
    switch ([int]$allDraws[$i].year) {
        2024 { $idx2024 += $i }
        2025 { $idx2025 += $i }
        2026 { $idx2026 += $i }
    }
}

Write-Host "Loaded $totalN draws | 2024: $($idx2024.Count) | 2025: $($idx2025.Count) | 2026: $($idx2026.Count)"

# --- Fit Probability Tables strictly on a given training index list ---
function Fit-TrainingStats([int[]]$trainIndices) {
    $T = $trainIndices.Count

    # Slot-based counts (Model A): slot s in 0..4, num in 1..39
    $slotCount     = New-Object 'double[,]' 5, 40
    $slotWeekCount = New-Object 'double[,,]' 5, 5, 40   # slot, week(1..4), num
    $slotDowCount  = New-Object 'double[,,]' 5, 7, 40   # slot, dow(1..6), num
    $slotLag1      = New-Object 'double[,,]' 5, 40, 40  # slot, prevNum, currNum
    $slotLag6      = New-Object 'double[,,]' 5, 40, 40  # slot, prev6Num, currNum

    # Unordered ball counts (Model B)
    $ballCount     = New-Object 'double[]' 40
    $ballWeekCount = New-Object 'double[,]' 5, 40
    $ballDowCount  = New-Object 'double[,]' 7, 40
    $ballLag1      = New-Object 'double[,]' 40, 40      # prevNum, currNum
    $ballLag6      = New-Object 'double[,]' 40, 40      # prev6Num, currNum
    $pairCooccur   = New-Object 'double[,]' 40, 40      # a, b in same draw

    $weekT = New-Object 'double[]' 5
    $dowT  = New-Object 'double[]' 7
    $prev1Denom = New-Object 'double[]' 40
    $prev6Denom = New-Object 'double[]' 40

    $minTrainIdx = $trainIndices[0]

    foreach ($idx in $trainIndices) {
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

        # Within-draw pairwise co-occurrence
        for ($a = 0; $a -lt 5; $a++) {
            $na = [int]$nums[$a]
            for ($b = 0; $b -lt 5; $b++) {
                if ($a -ne $b) {
                    $nb = [int]$nums[$b]
                    $pairCooccur[$na, $nb] += 1.0
                }
            }
        }

        # Strictly within training window for Lag-1 & Lag-6
        if (($idx - 1) -ge $minTrainIdx) {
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
        if (($idx - 6) -ge $minTrainIdx) {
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

    # Precompute pairwise co-occurrence lift L(n|m) with exact Beta-Binomial prior toward p_co = 4/38
    $coLift = New-Object 'double[,]' 40, 40
    $baseCond = 4.0 / 38.0
    $kappaC = 20.0
    for ($m = 1; $m -le 39; $m++) {
        $denom = $ballCount[$m] + $kappaC
        for ($n = 1; $n -le 39; $n++) {
            if ($n -eq $m) {
                $coLift[$m, $n] = 0.0
            } else {
                $pCond = ($pairCooccur[$m, $n] + $kappaC * $baseCond) / $denom
                $coLift[$m, $n] = $pCond / $baseCond
            }
        }
    }

    return [pscustomobject]@{
        T             = [double]$T
        weekT         = $weekT
        dowT          = $dowT
        prev1Denom    = $prev1Denom
        prev6Denom    = $prev6Denom
        slotCount     = $slotCount
        slotWeekCount = $slotWeekCount
        slotDowCount  = $slotDowCount
        slotLag1      = $slotLag1
        slotLag6      = $slotLag6
        ballCount     = $ballCount
        ballWeekCount = $ballWeekCount
        ballDowCount  = $ballDowCount
        ballLag1      = $ballLag1
        ballLag6      = $ballLag6
        coLift        = $coLift
    }
}

# --- Model A: Order-Statistic 5-Slot Step-by-Step Scoring (Exact Hypergeometric Prior Lift) ---
function Get-ModelASlotLifts($stats, [int]$drawIdx, [string]$feature) {
    $d = $allDraws[$drawIdx]
    $w = [int]$d.weekOfMonth
    $dow = [int]$d.dayOfWeek
    $p1 = $allDraws[$drawIdx - 1].nums
    $p6 = $allDraws[$drawIdx - 6].nums
    $gaps = $gapsByIdx[$drawIdx]
    $f20  = $freq20ByIdx[$drawIdx]

    # Return 5x40 lift matrix Lift_k(n | c_t) = S_k(n | c_t) / pi_k(n)
    $lifts = New-Object 'double[,]' 5, 40
    $kBase = 40.0
    $kSub  = 25.0

    for ($s = 0; $s -lt 5; $s++) {
        for ($n = 1; $n -le 39; $n++) {
            $pi = $SLOT_PRIOR[$s, $n]
            if ($pi -le 0.0) { $lifts[$s, $n] = 0.0; continue }

            $pBase = ($stats.slotCount[$s, $n] + $kBase * $pi) / ($stats.T + $kBase)
            $lBase = $pBase / $pi
            if ($feature -eq "Base") { $lifts[$s, $n] = $lBase; continue }

            $pW4 = ($stats.slotWeekCount[$s, $w, $n] + $kSub * $pi) / ($stats.weekT[$w] + $kSub)
            $lW4 = $pW4 / $pi
            if ($feature -eq "W4") { $lifts[$s, $n] = $lW4; continue }

            $lDow = if ($dow -ge 1 -and $dow -le 6 -and $stats.dowT[$dow] -gt 0) {
                (($stats.slotDowCount[$s, $dow, $n] + $kSub * $pi) / ($stats.dowT[$dow] + $kSub)) / $pi
            } else { $lBase }
            if ($feature -eq "DOW") { $lifts[$s, $n] = $lDow; continue }

            $sumL1 = 0.0
            foreach ($m in $p1) {
                $mi = [int]$m
                $sumL1 += (($stats.slotLag1[$s, $mi, $n] + $kSub * $pi) / ($stats.prev1Denom[$mi] + $kSub)) / $pi
            }
            $lL1 = $sumL1 / 5.0
            if ($feature -eq "Lag1") { $lifts[$s, $n] = $lL1; continue }

            $sumL6 = 0.0
            foreach ($m in $p6) {
                $mi = [int]$m
                $sumL6 += (($stats.slotLag6[$s, $mi, $n] + $kSub * $pi) / ($stats.prev6Denom[$mi] + $kSub)) / $pi
            }
            $lL6 = $sumL6 / 5.0
            if ($feature -eq "Lag6") { $lifts[$s, $n] = $lL6; continue }

            $hotMult  = 1.0 + 0.35 * (($f20[$n] / (20.0 * 5.0 / 39.0)) - 1.0)
            if ($hotMult -lt 0.5) { $hotMult = 0.5 }
            $coldMult = 1.0 + 0.15 * ([Math]::Min($gaps[$n] / 7.8, 3.0) - 1.0)
            if ($coldMult -lt 0.7) { $coldMult = 0.7 }
            if ($feature -eq "HotMomentum")   { $lifts[$s, $n] = $lBase * $hotMult; continue }
            if ($feature -eq "ColdReversion") { $lifts[$s, $n] = $lBase * $coldMult; continue }

            # Composite: log-linear geometric combination of lifts
            $logVal = 0.20 * [Math]::Log($lBase) +
                      0.20 * [Math]::Log($lW4) +
                      0.15 * [Math]::Log($lDow) +
                      0.15 * [Math]::Log($lL1) +
                      0.15 * [Math]::Log($lL6) +
                      0.15 * [Math]::Log($lBase * $coldMult)
            $lifts[$s, $n] = [Math]::Exp($logVal)
        }
    }
    return ,$lifts
}

function Invoke-ModelAPredict($stats, [int]$drawIdx, [string]$feature, [switch]$ReturnTrace) {
    $lifts = Get-ModelASlotLifts $stats $drawIdx $feature
    $actual = $allDraws[$drawIdx].nums

    # 1) Greedy sequential pick: X1 < X2 < X3 < X4 < X5 using exact conditional order-statistic prior * Lift
    $picked = New-Object 'int[]' 5
    $trace = @()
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

        $bestN = $lo
        $bestP = -1.0
        $cands = @()
        for ($n = $lo; $n -le $hi; $n++) {
            $prob = $rawW[$n] / $zSum
            if ($prob -gt $bestP) {
                $bestP = $prob
                $bestN = $n
            }
            if ($ReturnTrace) {
                $cands += [pscustomobject]@{ num = $n; prob = $prob }
            }
        }
        $picked[$s] = $bestN
        $prevPick = $bestN

        if ($ReturnTrace) {
            $top5 = @($cands | Sort-Object -Property @{Expression="prob";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5)
            $trace += [pscustomobject]@{
                step = $s + 1
                range = "$lo..$hi"
                chosen = $bestN
                chosenProb = $bestP
                top5 = $top5
            }
        }
    }

    # 2) True draw exact sequential NLL (conditioning on actual X_{k-1})
    $nll = 0.0
    $prevAct = 0
    for ($s = 0; $s -lt 5; $s++) {
        $lo = $prevAct + 1
        $hi = 39 - (4 - $s)
        $zSum = 0.0
        $actW = 0.0
        $actN = [int]$actual[$s]
        for ($n = $lo; $n -le $hi; $n++) {
            $cp = $COND_PRIOR[$s, $prevAct, $n]
            $lv = $lifts[$s, $n]
            $wv = $cp * $lv
            $zSum += $wv
            if ($n -eq $actN) { $actW = $wv }
        }
        $pAct = $actW / $zSum
        $nll -= [Math]::Log([Math]::Max($pAct, 1e-12))
        $prevAct = $actN
    }

    return [pscustomobject]@{
        picked = $picked
        nll    = $nll
        trace  = $trace
    }
}

# --- Model B: Chain-Rule Conditional Co-occurrence Step-by-Step Scoring ---
function Get-ModelBMarginalScores($stats, [int]$drawIdx, [string]$feature) {
    $d = $allDraws[$drawIdx]
    $w = [int]$d.weekOfMonth
    $dow = [int]$d.dayOfWeek
    $p1 = $allDraws[$drawIdx - 1].nums
    $p6 = $allDraws[$drawIdx - 6].nums
    $gaps = $gapsByIdx[$drawIdx]
    $f20  = $freq20ByIdx[$drawIdx]

    $scores = New-Object 'double[]' 40
    $aBase = 2.0
    $aSub  = 1.0
    $totBalls = $stats.T * 5.0

    for ($n = 1; $n -le 39; $n++) {
        $pBase = ($stats.ballCount[$n] + $aBase) / ($totBalls + 39.0 * $aBase)
        if ($feature -eq "Base") { $scores[$n] = $pBase; continue }

        $pW4 = ($stats.ballWeekCount[$w, $n] + $aSub) / ($stats.weekT[$w] * 5.0 + 39.0 * $aSub)
        if ($feature -eq "W4") { $scores[$n] = $pW4; continue }

        $pDow = if ($dow -ge 1 -and $dow -le 6 -and $stats.dowT[$dow] -gt 0) {
            ($stats.ballDowCount[$dow, $n] + $aSub) / ($stats.dowT[$dow] * 5.0 + 39.0 * $aSub)
        } else { $pBase }
        if ($feature -eq "DOW") { $scores[$n] = $pDow; continue }

        $sumL1 = 0.0
        foreach ($m in $p1) {
            $mi = [int]$m
            $sumL1 += ($stats.ballLag1[$mi, $n] + $aSub) / ($stats.prev1Denom[$mi] * 5.0 + 39.0 * $aSub)
        }
        $pL1 = $sumL1 / 5.0
        if ($feature -eq "Lag1") { $scores[$n] = $pL1; continue }

        $sumL6 = 0.0
        foreach ($m in $p6) {
            $mi = [int]$m
            $sumL6 += ($stats.ballLag6[$mi, $n] + $aSub) / ($stats.prev6Denom[$mi] * 5.0 + 39.0 * $aSub)
        }
        $pL6 = $sumL6 / 5.0
        if ($feature -eq "Lag6") { $scores[$n] = $pL6; continue }

        $hotMult  = 1.0 + 0.50 * ($f20[$n] / (20.0 * 5.0 / 39.0))
        $coldMult = 1.0 + 0.25 * [Math]::Min($gaps[$n] / 7.8, 3.0)
        if ($feature -eq "HotMomentum")   { $scores[$n] = $pBase * $hotMult; continue }
        if ($feature -eq "ColdReversion") { $scores[$n] = $pBase * $coldMult; continue }

        $logVal = 0.20 * [Math]::Log($pBase) +
                  0.20 * [Math]::Log($pW4) +
                  0.15 * [Math]::Log($pDow) +
                  0.15 * [Math]::Log($pL1) +
                  0.15 * [Math]::Log($pL6) +
                  0.15 * [Math]::Log($pBase * $coldMult)
        $scores[$n] = [Math]::Exp($logVal)
    }
    return ,$scores
}

function Invoke-ModelBPredict($stats, [int]$drawIdx, [string]$feature, [switch]$ReturnTrace) {
    $marg = Get-ModelBMarginalScores $stats $drawIdx $feature
    $coLift = $stats.coLift
    $actual = $allDraws[$drawIdx].nums

    # 1) Chain-rule greedy sequential pick: B1 -> B2|B1 -> ... -> B5|B1..B4
    $picked = New-Object 'int[]' 5
    $used = New-Object 'bool[]' 40
    $trace = @()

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

        $bestN = 1
        $bestP = -1.0
        $cands = @()
        for ($n = 1; $n -le 39; $n++) {
            if ($used[$n]) { continue }
            $prob = $stepScores[$n] / $zSum
            if ($prob -gt $bestP) {
                $bestP = $prob
                $bestN = $n
            }
            if ($ReturnTrace) {
                $cands += [pscustomobject]@{ num = $n; prob = $prob }
            }
        }
        $picked[$step] = $bestN
        $used[$bestN] = $true

        if ($ReturnTrace) {
            $condDesc = if ($step -eq 0) { "無前置球" } else { "已知 " + (($picked[0..($step-1)] | ForEach-Object { $_.ToString('00') }) -join ",") }
            $top5 = @($cands | Sort-Object -Property @{Expression="prob";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5)
            $trace += [pscustomobject]@{
                step = $step + 1
                cond = $condDesc
                chosen = $bestN
                chosenProb = $bestP
                top5 = $top5
            }
        }
    }

    # 2) True draw set NLL: -sum(ln P(a_k | a_1..a_{k-1})) - ln(5!)
    $usedAct = New-Object 'bool[]' 40
    $seqNll = 0.0
    for ($step = 0; $step -lt 5; $step++) {
        $zSum = 0.0
        $actScore = 0.0
        $actN = [int]$actual[$step]
        for ($n = 1; $n -le 39; $n++) {
            if ($usedAct[$n]) { continue }
            $sc = $marg[$n]
            if ($step -gt 0) {
                $logLift = 0.0
                for ($r = 0; $r -lt $step; $r++) {
                    $ar = [int]$actual[$r]
                    $lv = $coLift[$ar, $n]
                    if ($lv -lt 1e-6) { $lv = 1e-6 }
                    $logLift += [Math]::Log($lv)
                }
                $sc *= [Math]::Exp($logLift / $step)
            }
            $zSum += $sc
            if ($n -eq $actN) { $actScore = $sc }
        }
        $pAct = $actScore / $zSum
        $seqNll -= [Math]::Log([Math]::Max($pAct, 1e-12))
        $usedAct[$actN] = $true
    }
    $setNll = $seqNll - $LN_120

    return [pscustomobject]@{
        picked = ($picked | Sort-Object)
        pickOrder = $picked
        nll    = $setNll
        trace  = $trace
    }
}

# --- Evaluate All 16 Models on a (Train -> Eval) Pair ---
$features = @("Base", "W4", "DOW", "Lag1", "Lag6", "HotMomentum", "ColdReversion", "Composite")
$featureLabels = @{
    "Base"          = "純歷史頻率"
    "W4"            = "每月4週(W1–W4)"
    "DOW"           = "星期一～六"
    "Lag1"          = "上期拖牌(Lag-1)"
    "Lag6"          = "上週同期(Lag-6)"
    "HotMomentum"   = "近20期熱號動能"
    "ColdReversion" = "遺漏期數冷號回補"
    "Composite"     = "全因子複合平滑"
}

function Invoke-EvaluateSuite([int[]]$trainIdx, [int[]]$evalIdx, [string]$stageName) {
    Write-Host "Running $stageName (Train=$($trainIdx.Count), Eval=$($evalIdx.Count))..."
    $stats = Fit-TrainingStats $trainIdx
    $evalN = $evalIdx.Count
    $cost  = $evalN * 50.0
    $results = New-Object System.Collections.Generic.List[object]

    foreach ($arch in @("ModelA", "ModelB")) {
        foreach ($feat in $features) {
            $hitsHist = New-Object 'int[]' 6
            $totalHits = 0
            $totalPrize = 0L
            $totalNll = 0.0

            foreach ($idx in $evalIdx) {
                $res = if ($arch -eq "ModelA") {
                    Invoke-ModelAPredict $stats $idx $feat
                } else {
                    Invoke-ModelBPredict $stats $idx $feat
                }
                $actual = $allDraws[$idx].nums
                $h = 0
                foreach ($x in $res.picked) {
                    if ($actual -contains $x) { $h++ }
                }
                $hitsHist[$h]++
                $totalHits += $h
                $totalPrize += (Get-Prize $h)
                $totalNll += $res.nll
            }

            $avgHits = $totalHits / [double]$evalN
            $avgNll  = $totalNll / [double]$evalN
            $zHits   = ($avgHits - $THEO_MEAN_HITS) / ($THEO_SD_HITS / [Math]::Sqrt($evalN))
            $pHits   = Get-NormalTwoSidedP $zHits
            $rtp     = 100.0 * $totalPrize / $cost
            $roi     = $rtp - 100.0
            $archLabel = if ($arch -eq "ModelA") { "A-大小排序5格" } else { "B-條件共現接龍" }

            $results.Add([pscustomobject]@{
                id        = "${arch}_${feat}"
                arch      = $arch
                archLabel = $archLabel
                feature   = $feat
                featLabel = $featureLabels[$feat]
                evalN     = $evalN
                avgHits   = $avgHits
                zHits     = $zHits
                pHits     = $pHits
                qHits     = 1.0
                avgNll    = $avgNll
                nllDiff   = $avgNll - $THEO_UNIF_NLL
                h2        = $hitsHist[2]
                h3        = $hitsHist[3]
                h4        = $hitsHist[4]
                h5        = $hitsHist[5]
                prize     = $totalPrize
                cost      = [int64]$cost
                rtp       = $rtp
                roi       = $roi
            })
        }
    }

    # Benjamini-Hochberg FDR across all 16 models
    $m = $results.Count
    $byP = @($results | Sort-Object pHits)
    $minQ = 1.0
    for ($k = $m - 1; $k -ge 0; $k--) {
        $rank = $k + 1
        $q = $byP[$k].pHits * $m / $rank
        if ($q -lt $minQ) { $minQ = $q }
        if ($minQ -gt 1.0) { $minQ = 1.0 }
        $byP[$k].qHits = $minQ
    }

    return [pscustomobject]@{
        stats   = $stats
        results = $results
    }
}

# --- Execute Stage 1 (2024 -> 2025) and Stage 2 (2025 -> 2026) ---
$stage1 = Invoke-EvaluateSuite $idx2024 $idx2025 "Stage 1 (2024 Train -> 2025 Validation)"
$stage2 = Invoke-EvaluateSuite $idx2025 $idx2026 "Stage 2 (2025 Train -> 2026 Blind Test)"

# Lock single champion strictly by 2025 ROI (tie-break by avgHits, then avgNll)
$s1Ranked = @($stage1.results | Sort-Object -Property @{Expression="prize";Descending=$true}, @{Expression="avgHits";Descending=$true}, @{Expression="avgNll";Ascending=$true})
$championS1 = $s1Ranked[0]
$championS2 = @($stage2.results | Where-Object { $_.id -eq $championS1.id })[0]

$s2RankedByRoi  = @($stage2.results | Sort-Object -Property @{Expression="prize";Descending=$true}, @{Expression="avgHits";Descending=$true})
$s2RankedByHits = @($stage2.results | Sort-Object -Property @{Expression="avgHits";Descending=$true})
$s2RankedByNll  = @($stage2.results | Sort-Object -Property @{Expression="avgNll";Ascending=$true})

$bonfAlpha = 0.05 / 16.0
$s2RawSig  = @($stage2.results | Where-Object { $_.pHits -lt 0.05 }).Count
$s2BonfSig = @($stage2.results | Where-Object { $_.pHits -lt $bonfAlpha }).Count
$s2FdrSig  = @($stage2.results | Where-Object { $_.qHits -lt 0.05 }).Count
$s2BeatNll = @($stage2.results | Where-Object { $_.avgNll -lt $THEO_UNIF_NLL }).Count

# Generate concrete 5-ball step-by-step trace on the last draw of 2026 (using 2025 trained stats)
$sampleIdx = $idx2026[$idx2026.Count - 1]
$sampleDraw = $allDraws[$sampleIdx]
$sampleTraceA = Invoke-ModelAPredict $stage2.stats $sampleIdx $championS1.feature -ReturnTrace
$sampleTraceB = Invoke-ModelBPredict $stage2.stats $sampleIdx $championS1.feature -ReturnTrace

# --- Write Markdown Report ---
$reportDir = Split-Path -Parent $ReportPath
if ($reportDir -and -not (Test-Path $reportDir)) {
    New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
}

$bt = '`'
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('# 今彩539「5球逐顆條件機率算式」與兩階段（2024→2025→2026）盲測報告')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('- **資料來源**：台灣彩券官方 API（' + $bt + 'data/daily539.json' + $bt + '）')
[void]$sb.AppendLine("- **階段一（全因子探索與冠軍鎖定）**：2024 全年（$($idx2024.Count) 期）訓練 → **2025 全年（$($idx2025.Count) 期）驗證**，依「純報酬導向（總獎金 / ROI 最高）」鎖定唯一冠軍算式")
[void]$sb.AppendLine("- **階段二（最終樣本外盲測）**：2025 全年（$($idx2025.Count) 期）重訓 → **2026 全年（$($idx2026.Count) 期）盲測**（每期 1 注 NT`$50，總成本 NT`$$([string]::Format('{0:N0}', $idx2026.Count * 50))）")
[void]$sb.AppendLine("- **理論隨機基準**：平均命中 **0.6410 球/期**、理論返還率 **55.84%**（ROI **-44.16%**）、均勻分佈對數損失（NLL）基準 **$([Math]::Round($THEO_UNIF_NLL, 4))**（越低代表機率校準越準）")
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 一、兩套逐球機率算式數學定義')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('### 算式 A：大小排序 5 格逐球條件機率（Exact Hypergeometric Order-Statistic Prior × Lift）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('將開獎號碼依大小排為 $X_1 < X_2 < X_3 < X_4 < X_5$。對第 $k \in \{1..5\}$ 球，精確理論邊際先驗為 $\pi_k(n) = \frac{\binom{n-1}{k-1}\binom{39-n}{5-k}}{\binom{39}{5}}$，在已知前一球 $X_{k-1}=x$ 下的精確條件次序先驗為 $\pi_k(n \mid x) = \frac{\binom{39-n}{5-k}}{\binom{39-x}{6-k}}$。先以 Dirichlet 先驗平滑估計各因子相對倍率 $\text{Lift}_k(n \mid c_t) = \frac{C_k(n) + \kappa \pi_k(n)}{(T + \kappa)\pi_k(n)}$，再逐格正規化：')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('$$P_A(X_k = n \mid X_{k-1} = x_{k-1}^*, c_t) = \frac{\pi_k(n \mid x_{k-1}^*) \cdot \text{Lift}_k(n \mid c_t)}{\sum_{j=x_{k-1}^*+1}^{39-(5-k)} \pi_k(j \mid x_{k-1}^*) \cdot \text{Lift}_k(j \mid c_t)}, \quad x_k^* = \arg\max_{n} P_A(X_k = n \mid x_{k-1}^*, c_t)$$')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('（當開獎完全隨機 $\text{Lift}_k \equiv 1$ 時，5 步連乘精確等於 $1/\binom{39}{5}$，NLL 精確收斂至理論基準 13.2634。）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('### 算式 B：無序條件共現接龍（Chain-Rule + Beta-Binomial Co-occurrence Lift）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('不限大小位置，先依邊際條件機率 $P_0(n \mid c_t)$ 選出第 1 球 $b_1^*$，接著對第 $k = 2 \dots 5$ 球結合 Beta-Binomial 無偏共現提升率 $L(n \mid m) = \frac{(C_{\text{pair}}(m,n) + 20 \cdot \frac{4}{38})/(C(m)+20)}{4/38}$ 逐球展開（完全隨機下精確滿足 $L(n \mid m) = 1.0$）：')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('$$P_B(B_k = n \mid b_1^*, \dots, b_{k-1}^*, c_t) \propto P_0(n \mid c_t) \cdot \left(\prod_{r=1}^{k-1} L(n \mid b_r^*)\right)^{\frac{1}{k-1}}, \quad n \notin \{b_1^*,\dots,b_{k-1}^*\}$$')
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 二、冠軍鎖定與 2026 最終盲測核心判決')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("| 階段 | 鎖定冠軍算式 | 均命中球數（理論 0.6410） | z-score (p) | 2星 | 3星 | 4星 | 5星 | 總獎金 (NT$) | 返還率 RTP | 報酬率 ROI | 機率損失 NLL（隨機 13.2634） |")
[void]$sb.AppendLine('| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |')
[void]$sb.AppendLine("| **階段一（2025 驗證選拔）** | **$($championS1.archLabel) × $($championS1.featLabel)** | $([Math]::Round($championS1.avgHits, 4)) | $([Math]::Round($championS1.zHits, 2)) ($([Math]::Round($championS1.pHits, 4))) | $($championS1.h2) | $($championS1.h3) | $($championS1.h4) | $($championS1.h5) | $([string]::Format('{0:N0}', $championS1.prize)) | $([Math]::Round($championS1.rtp, 2))% | $([Math]::Round($championS1.roi, 2))% | $([Math]::Round($championS1.avgNll, 4)) |")
[void]$sb.AppendLine("| **階段二（2026 嚴格盲測）** | **$($championS2.archLabel) × $($championS2.featLabel)** | $([Math]::Round($championS2.avgHits, 4)) | $([Math]::Round($championS2.zHits, 2)) ($([Math]::Round($championS2.pHits, 4))) | $($championS2.h2) | $($championS2.h3) | $($championS2.h4) | $($championS2.h5) | $([string]::Format('{0:N0}', $championS2.prize)) | $([Math]::Round($championS2.rtp, 2))% | $([Math]::Round($championS2.roi, 2))% | $([Math]::Round($championS2.avgNll, 4)) |")
[void]$sb.AppendLine('')

$champVerdict = if ($championS2.pHits -lt 0.05 -and $championS2.avgHits -gt $THEO_MEAN_HITS) {
    "鎖定冠軍在 2026 盲測達到單次顯著（p = $([Math]::Round($championS2.pHits, 4))）"
} else {
    "**鎖定冠軍在 2026 盲測未達統計顯著（p = $([Math]::Round($championS2.pHits, 4))），且 NLL = $([Math]::Round($championS2.avgNll, 4)) 並未優於完全均勻隨機基準 $([Math]::Round($THEO_UNIF_NLL, 4))**。"
}
[void]$sb.AppendLine("- **冠軍盲測判讀**：$champVerdict")
[void]$sb.AppendLine('- **NLL 口徑說明**：算式 A 的 NLL 為「由小到大排序之有序序列」機率，與集合機率一一對應（可與均勻基準 ln(575757) 直接比較）；算式 B 的 NLL 以「排序序列機率 × 5!」近似集合機率（未窮舉 120 種排列），僅為近似值，不可視為精確校準指標。命中數的 z 檢定（超幾何 SD）不受此近似影響。')
[void]$sb.AppendLine("- **16 組候選模型在 2026 盲測之多重檢定總結**：")
[void]$sb.AppendLine("  - 未校正 p < 0.05 組數：**$s2RawSig / 16 組**")
[void]$sb.AppendLine("  - 通過 **Bonferroni 校正**（p < $([Math]::Round($bonfAlpha, 5))）：**$s2BonfSig / 16 組**")
[void]$sb.AppendLine("  - 通過 **Benjamini-Hochberg FDR**（q < 0.05）：**$s2FdrSig / 16 組**")
[void]$sb.AppendLine("  - 機率校準 NLL 優於均勻隨機（< $([Math]::Round($THEO_UNIF_NLL, 4))）組數：**$s2BeatNll / 16 組**")
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 三、階段一完整榜單（2024 訓練 → 2025 驗證，316 期，依總獎金 / ROI 排序）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 排名 | 算式架構 | 條件因子 | 均命中 | z (p) | 2星 | 3星 | 4星 | 5星 | 總獎金 (NT$) | ROI | NLL |')
[void]$sb.AppendLine('| :---: | :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |')
$rk = 1
foreach ($r in $s1Ranked) {
    $mark = if ($rk -eq 1) { '👑 1' } else { "$rk" }
    [void]$sb.AppendLine("| $mark | $($r.archLabel) | $($r.featLabel) | $([Math]::Round($r.avgHits, 4)) | $([Math]::Round($r.zHits, 2)) ($([Math]::Round($r.pHits, 3))) | $($r.h2) | $($r.h3) | $($r.h4) | $($r.h5) | $([string]::Format('{0:N0}', $r.prize)) | $([Math]::Round($r.roi, 2))% | $([Math]::Round($r.avgNll, 4)) |")
    $rk++
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 四、階段二完整榜單（2025 訓練 → 2026 盲測，316 期，含多重檢定校正）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 排名(ROI) | 算式架構 | 條件因子 | 均命中 | z (原始 p) | BH-FDR q | 2星 | 3星 | 4星 | 5星 | 總獎金 (NT$) | ROI | NLL（vs 13.2634） |')
[void]$sb.AppendLine('| :---: | :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |')
$rk = 1
foreach ($r in $s2RankedByRoi) {
    $tag = if ($r.id -eq $championS1.id) { "$rk (🔒2025冠軍)" } else { "$rk" }
    $ndiff = if ($r.nllDiff -ge 0) { "+$([Math]::Round($r.nllDiff, 4))" } else { "$([Math]::Round($r.nllDiff, 4))" }
    [void]$sb.AppendLine("| $tag | $($r.archLabel) | $($r.featLabel) | $([Math]::Round($r.avgHits, 4)) | $([Math]::Round($r.zHits, 2)) ($([Math]::Round($r.pHits, 3))) | $([Math]::Round($r.qHits, 3)) | $($r.h2) | $($r.h3) | $($r.h4) | $($r.h5) | $([string]::Format('{0:N0}', $r.prize)) | $([Math]::Round($r.roi, 2))% | $([Math]::Round($r.avgNll, 4)) ($ndiff) |")
    $rk++
}
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("## 五、單期「5 球逐顆對應機率」計算範例（期別 $($sampleDraw.period) / $($sampleDraw.date)）")
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **檢驗當期條件**：2025 全年訓練參數，當期為 **W$($sampleDraw.weekOfMonth)**（星期 $($sampleDraw.dayOfWeek)），使用冠軍條件因子 **「$($championS1.featLabel)」**。")
[void]$sb.AppendLine("- **當期實際開獎號碼**：" + (($sampleDraw.nums | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、"))
[void]$sb.AppendLine('')

[void]$sb.AppendLine('### 算式 A（大小排序 5 格逐球展開）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 步驟 | 合法區間 | 選出號碼 | 該格條件機率 | 該格前 5 高機率候選球（號碼: 機率） |')
[void]$sb.AppendLine('| :---: | :---: | :---: | :---: | :--- |')
foreach ($tr in $sampleTraceA.trace) {
    $t5 = ($tr.top5 | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt}: $([Math]::Round(100.0 * $_.prob, 2))%" }) -join "、"
    [void]$sb.AppendLine("| 第 $($tr.step) 球 | $($tr.range) | **${bt}$($tr.chosen.ToString('00'))${bt}** | **$([Math]::Round(100.0 * $tr.chosenProb, 2))%** | $t5 |")
}
$hitA = 0; foreach ($x in $sampleTraceA.picked) { if ($sampleDraw.nums -contains $x) { $hitA++ } }
[void]$sb.AppendLine('')
[void]$sb.AppendLine("→ 算式 A 逐球結果：" + (($sampleTraceA.picked | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、") + "（當期實測命中 **$hitA 球**）")
[void]$sb.AppendLine('')

[void]$sb.AppendLine('### 算式 B（無序條件共現接龍逐球展開）')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 步驟 | 條件狀態 | 選出號碼 | 條件機率 | 該步前 5 高機率候選球（號碼: 機率） |')
[void]$sb.AppendLine('| :---: | :--- | :---: | :---: | :--- |')
foreach ($tr in $sampleTraceB.trace) {
    $t5 = ($tr.top5 | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt}: $([Math]::Round(100.0 * $_.prob, 2))%" }) -join "、"
    [void]$sb.AppendLine("| 第 $($tr.step) 球 | $($tr.cond) | **${bt}$($tr.chosen.ToString('00'))${bt}** | **$([Math]::Round(100.0 * $tr.chosenProb, 2))%** | $t5 |")
}
$hitB = 0; foreach ($x in $sampleTraceB.picked) { if ($sampleDraw.nums -contains $x) { $hitB++ } }
[void]$sb.AppendLine('')
[void]$sb.AppendLine("→ 算式 B 逐球結果：" + (($sampleTraceB.picked | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、") + "（當期實測命中 **$hitB 球**）")
[void]$sb.AppendLine('')
[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("*本報告由 ${bt}scripts/model_539_probs.ps1${bt} 自動產生，嚴格遵守無未來資料洩漏原則與多重檢定校正規範，僅供機率統計與量化回測研究使用，不構成任何投注建議。*")

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fullReportPath = if ([System.IO.Path]::IsPathRooted($ReportPath)) { $ReportPath } else { Join-Path (Get-Location) $ReportPath }
[System.IO.File]::WriteAllText($fullReportPath, $sb.ToString(), $utf8NoBom)

Write-Host "Done! Report written to: $ReportPath"
Write-Host "2025 ROI Champion: $($championS1.id) | 2025 Prize=$($championS1.prize) (ROI=$([Math]::Round($championS1.roi,2))%) -> 2026 Blind Prize=$($championS2.prize) (ROI=$([Math]::Round($championS2.roi,2))%, AvgHits=$([Math]::Round($championS2.avgHits,4)), p=$([Math]::Round($championS2.pHits,4)), NLL=$([Math]::Round($championS2.avgNll,4)))"
Write-Host "2026 All-16 Check: rawSig=$s2RawSig | bonfSig=$s2BonfSig | fdrSig=$s2FdrSig | beatUniformNLL=$s2BeatNll / 16"
