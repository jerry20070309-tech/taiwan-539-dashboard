param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutPath  = "data/agent_results/agent2.json"
)

$ErrorActionPreference = "Stop"

# ==============================================================================
# Agent 2: Monthly 4-Week Cycle & Cross-Month Rotation Expert
# Strictly causal expanding walk-forward evaluation on 2026 (316 draws)
# and 6-day forecast for 2027-01-01 .. 2027-01-07 (all W1).
# Windows PowerShell 5.1 native, zero external dependencies.
# ==============================================================================

function Get-Erfc([double]$val) {
    $absZ = [Math]::Abs($val)
    $tVar = 1.0 / (1.0 + 0.3275911 * $absZ)
    $poly = $tVar * (0.254829592 + $tVar * (-0.284496736 + $tVar * (1.421413741 + $tVar * (-1.453152027 + $tVar * 1.061405429))))
    $res = $poly * [Math]::Exp(-$absZ * $absZ)
    if ($val -lt 0.0) { return (2.0 - $res) } else { return $res }
}

function Get-NormalTwoSidedP([double]$zVal) {
    return (Get-Erfc ([Math]::Abs($zVal) / [Math]::Sqrt(2.0)))
}

function Get-Prize([int]$hitCount) {
    switch ($hitCount) {
        5 { return 8000000L }
        4 { return 20000L }
        3 { return 300L }
        2 { return 50L }
        default { return 0L }
    }
}

function Get-BucketIdx([int]$cnt) {
    if ($cnt -le 0) { return 0 }
    elseif ($cnt -eq 1) { return 1 }
    else { return 2 }
}

# --- Load & Sort Official Historical Data ---
if (-not (Test-Path $DataPath)) {
    throw "Data file not found: $DataPath"
}

$allDrawsRaw = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allDraws = @($allDrawsRaw | Sort-Object period)
$totalDraws = $allDraws.Count
if ($totalDraws -lt 500) {
    throw "Insufficient historical draws: $totalDraws"
}

$UNIF_P = 1.0 / 39.0
$BASE_HIT_RATE = 5.0 / 39.0
$THEO_MEAN_HITS = 25.0 / 39.0
$THEO_SD_HITS = [Math]::Sqrt(5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0))

# Pre-registered Bayesian smoothing & pooling hyperparameters (NOT tuned on 2026)
$ALPHA_WEEK  = 39.0
$ALPHA_MONTH = 39.0
$ALPHA_TRANS = 39.0
$ALPHA_CARRY = 100.0
$ALPHA_MTD   = 100.0

$BASE_W_WEEK  = 0.30
$BASE_W_MONTH = 0.20
$BASE_W_CROSS = 0.22
$BASE_W_LAG6  = 0.13
$BASE_W_MTD   = 0.15

# --- Causal Running Accumulators (Strictly Draws < current index) ---
$weekBallCount  = New-Object 'double[,]' 5, 40     # [week 1..4, ball 1..39]
$weekDrawCount  = New-Object 'double[]' 5

$monthBallCount = New-Object 'double[,]' 13, 40    # [month 1..12, ball 1..39]
$monthDrawCount = New-Object 'double[]' 13

# Cross-month W4 -> W1 transition matrix & carryover buckets (0 / 1 / 2+ times in prev W4)
$w4ToW1Trans    = New-Object 'double[,]' 40, 40    # [prevW4Ball, currW1Ball]
$w4ToW1Denom    = New-Object 'double[]' 40
$w4CarryHit     = New-Object 'double[]' 3
$w4CarryOpp     = New-Object 'double[]' 3

# Intra-month previous-week -> current-week transition (for W2, W3, W4)
$intraTrans     = New-Object 'double[,,]' 5, 40, 40 # [targetWeek 2..4, prevWeekBall, currBall]
$intraDenom     = New-Object 'double[,]' 5, 40
$intraCarryHit  = New-Object 'double[,]' 5, 3
$intraCarryOpp  = New-Object 'double[,]' 5, 3

# Cross-week same-weekday Lag-6 transition matrix (for W1, Lag-6 is previous month W4 same weekday)
$lag6Trans      = New-Object 'double[,]' 40, 40
$lag6Denom      = New-Object 'double[]' 40

# Month-to-date appearance bucket hit rates (per week 1..4, bucket 0/1/2+)
$mtdHit         = New-Object 'double[,]' 5, 3
$mtdOpp         = New-Object 'double[,]' 5, 3

# Active-month tracking state (strictly draws < current index)
$activeYm             = ""
$activeMonthMtd       = New-Object 'int[]' 40
$activeMonthWeekFreq  = New-Object 'int[,]' 5, 40
$activeMonthWeekDraws = New-Object 'int[]' 5

$prevMonthW4Freq      = New-Object 'int[]' 40
$hasPrevMonthW4       = $false

$lastSeenWeek         = 0
$drawNumInCurWeek     = 0

# --- Core Prediction Function (Strictly Uses Causal Tables Passed In / Scoped) ---
function Invoke-Agent2Predict {
    param(
        [int]$targetWeek,
        [int]$targetMonth,
        [int]$drawPosInWeek,
        [int[]]$prevW4FreqRef,
        [bool]$usePrevW4,
        [int[]]$prevIntraFreqRef,
        [bool]$usePrevIntra,
        [int[]]$lag6Nums,
        [double[]]$mtdProbB0,
        [double[]]$mtdProbB1,
        [double[]]$mtdProbB2
    )

    # 1. Monthly 4-Week conditional distribution P_week(k | w)
    $pWeek = New-Object 'double[]' 40
    $denomW = (5.0 * $weekDrawCount[$targetWeek]) + $ALPHA_WEEK
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $cVal = $weekBallCount[$targetWeek, $bNum]
        $pWeek[$bNum] = ($cVal + ($ALPHA_WEEK * $UNIF_P)) / $denomW
    }

    # 2. Same-month seasonal distribution P_month(k | m)
    $pMonth = New-Object 'double[]' 40
    $denomM = (5.0 * $monthDrawCount[$targetMonth]) + $ALPHA_MONTH
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $cVal = $monthBallCount[$targetMonth, $bNum]
        $pMonth[$bNum] = ($cVal + ($ALPHA_MONTH * $UNIF_P)) / $denomM
    }

    # 3. Cross-month W4->W1 (if W1) or Intra-month prev-week rotation (if W2..W4)
    $pCross = New-Object 'double[]' 40
    for ($bNum = 1; $bNum -le 39; $bNum++) { $pCross[$bNum] = $UNIF_P }

    if ($targetWeek -eq 1 -and $usePrevW4) {
        $transScore = New-Object 'double[]' 40
        $activePrevCount = 0.0
        for ($prevA = 1; $prevA -le 39; $prevA++) {
            $freqA = $prevW4FreqRef[$prevA]
            if ($freqA -gt 0) {
                $activePrevCount += 1.0
                $denA = (5.0 * $w4ToW1Denom[$prevA]) + $ALPHA_TRANS
                for ($candB = 1; $candB -le 39; $candB++) {
                    $tVal = $w4ToW1Trans[$prevA, $candB]
                    $condAB = ($tVal + ($ALPHA_TRANS * $UNIF_P)) / $denA
                    $transScore[$candB] += $condAB
                }
            }
        }
        $carryRate = New-Object 'double[]' 3
        for ($bk = 0; $bk -lt 3; $bk++) {
            $carryRate[$bk] = ($w4CarryHit[$bk] + ($ALPHA_CARRY * $BASE_HIT_RATE)) / ($w4CarryOpp[$bk] + $ALPHA_CARRY)
        }

        $sumCross = 0.0
        for ($bNum = 1; $bNum -le 39; $bNum++) {
            $baseTrans = if ($activePrevCount -gt 0.0) { $transScore[$bNum] / $activePrevCount } else { $UNIF_P }
            $bkIdx = Get-BucketIdx $prevW4FreqRef[$bNum]
            $carryMult = $carryRate[$bkIdx] / $BASE_HIT_RATE
            $combined = $baseTrans * $carryMult
            $pCross[$bNum] = $combined
            $sumCross += $combined
        }
        if ($sumCross -gt 0.0) {
            for ($bNum = 1; $bNum -le 39; $bNum++) { $pCross[$bNum] /= $sumCross }
        }
    } elseif ($targetWeek -ge 2 -and $usePrevIntra) {
        $transScore = New-Object 'double[]' 40
        $activePrevCount = 0.0
        for ($prevA = 1; $prevA -le 39; $prevA++) {
            $freqA = $prevIntraFreqRef[$prevA]
            if ($freqA -gt 0) {
                $activePrevCount += 1.0
                $denAVal = $intraDenom[$targetWeek, $prevA]
                $denA = (5.0 * $denAVal) + $ALPHA_TRANS
                for ($candB = 1; $candB -le 39; $candB++) {
                    $tVal = $intraTrans[$targetWeek, $prevA, $candB]
                    $condAB = ($tVal + ($ALPHA_TRANS * $UNIF_P)) / $denA
                    $transScore[$candB] += $condAB
                }
            }
        }
        $carryRate = New-Object 'double[]' 3
        for ($bk = 0; $bk -lt 3; $bk++) {
            $cHit = $intraCarryHit[$targetWeek, $bk]
            $cOpp = $intraCarryOpp[$targetWeek, $bk]
            $carryRate[$bk] = ($cHit + ($ALPHA_CARRY * $BASE_HIT_RATE)) / ($cOpp + $ALPHA_CARRY)
        }

        $sumCross = 0.0
        for ($bNum = 1; $bNum -le 39; $bNum++) {
            $baseTrans = if ($activePrevCount -gt 0.0) { $transScore[$bNum] / $activePrevCount } else { $UNIF_P }
            $bkIdx = Get-BucketIdx $prevIntraFreqRef[$bNum]
            $carryMult = $carryRate[$bkIdx] / $BASE_HIT_RATE
            $combined = $baseTrans * $carryMult
            $pCross[$bNum] = $combined
            $sumCross += $combined
        }
        if ($sumCross -gt 0.0) {
            for ($bNum = 1; $bNum -le 39; $bNum++) { $pCross[$bNum] /= $sumCross }
        }
    }

    # 4. Cross-week same-weekday Lag-6 transition P_lag6(k | lag6Nums)
    $pLag6 = New-Object 'double[]' 40
    if ($null -ne $lag6Nums -and $lag6Nums.Count -eq 5) {
        $sumL6 = 0.0
        for ($candB = 1; $candB -le 39; $candB++) {
            $accL6 = 0.0
            foreach ($p6Ball in $lag6Nums) {
                $p6Int = [int]$p6Ball
                $denL6 = (5.0 * $lag6Denom[$p6Int]) + $ALPHA_TRANS
                $tL6Val = $lag6Trans[$p6Int, $candB]
                $accL6 += ($tL6Val + ($ALPHA_TRANS * $UNIF_P)) / $denL6
            }
            $avgL6 = $accL6 / 5.0
            $pLag6[$candB] = $avgL6
            $sumL6 += $avgL6
        }
        if ($sumL6 -gt 0.0) {
            for ($bNum = 1; $bNum -le 39; $bNum++) { $pLag6[$bNum] /= $sumL6 }
        }
    } else {
        for ($bNum = 1; $bNum -le 39; $bNum++) { $pLag6[$bNum] = $UNIF_P }
    }

    # 5. Month-to-date unseen/seen coverage dynamic P_mtd(k | mtd state, week)
    $mtdRate = New-Object 'double[]' 3
    for ($bk = 0; $bk -lt 3; $bk++) {
        $mHitVal = $mtdHit[$targetWeek, $bk]
        $mOppVal = $mtdOpp[$targetWeek, $bk]
        $mtdRate[$bk] = ($mHitVal + ($ALPHA_MTD * $BASE_HIT_RATE)) / ($mOppVal + $ALPHA_MTD)
    }

    $pMtd = New-Object 'double[]' 40
    $sumMtd = 0.0
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $expRate = ($mtdProbB0[$bNum] * $mtdRate[0]) + ($mtdProbB1[$bNum] * $mtdRate[1]) + ($mtdProbB2[$bNum] * $mtdRate[2])
        $pMtd[$bNum] = $expRate
        $sumMtd += $expRate
    }
    if ($sumMtd -gt 0.0) {
        for ($bNum = 1; $bNum -le 39; $bNum++) { $pMtd[$bNum] /= $sumMtd }
    } else {
        for ($bNum = 1; $bNum -le 39; $bNum++) { $pMtd[$bNum] = $UNIF_P }
    }

    # Effective weights: gentle decay of cross-week freshness across draws 1..6 within the week,
    # transferring weight smoothly to intra-month MTD coverage as the month unfolds.
    $posOffset = [Math]::Max(0, [Math]::Min(8, $drawPosInWeek - 1))
    $wCrossEff = $BASE_W_CROSS * [Math]::Pow(0.94, $posOffset)
    $wMtdEff   = $BASE_W_MTD + ($BASE_W_CROSS - $wCrossEff)

    # Log-linear pooling with log-sum-exp numerical stability
    $logScores = New-Object 'double[]' 40
    $maxLog = [double]::NegativeInfinity
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $vWeek  = [Math]::Max(1e-12, $pWeek[$bNum])
        $vMonth = [Math]::Max(1e-12, $pMonth[$bNum])
        $vCross = [Math]::Max(1e-12, $pCross[$bNum])
        $vLag6  = [Math]::Max(1e-12, $pLag6[$bNum])
        $vMtd   = [Math]::Max(1e-12, $pMtd[$bNum])

        $ls = ($BASE_W_WEEK  * [Math]::Log($vWeek))  +
              ($BASE_W_MONTH * [Math]::Log($vMonth)) +
              ($wCrossEff    * [Math]::Log($vCross)) +
              ($BASE_W_LAG6  * [Math]::Log($vLag6))  +
              ($wMtdEff      * [Math]::Log($vMtd))

        $logScores[$bNum] = $ls
        if ($ls -gt $maxLog) { $maxLog = $ls }
    }

    $probs = New-Object 'double[]' 39
    $sumExp = 0.0
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $eVal = [Math]::Exp($logScores[$bNum] - $maxLog)
        $probs[$bNum - 1] = $eVal
        $sumExp += $eVal
    }
    for ($idx = 0; $idx -lt 39; $idx++) {
        $probs[$idx] = $probs[$idx] / $sumExp
    }

    return $probs
}

# --- Main Strictly Causal Expanding Walk-Forward Loop (2022 .. 2026) ---
$blindDraws = 0
$blindTotalHits = 0
$blindHits2 = 0
$blindHits3 = 0
$blindHits4 = 0
$blindHits5 = 0
$blindTotalPrize = 0L
$blindTrueProbSum = 0.0

for ($drawIdx = 0; $drawIdx -lt $totalDraws; $drawIdx++) {
    $curDraw  = $allDraws[$drawIdx]
    $curYear  = [int]$curDraw.year
    $curMonth = [int]$curDraw.month
    $curWeek  = [int]$curDraw.weekOfMonth
    $curYm    = [string]$curDraw.yearMonth
    $curNums  = @($curDraw.nums | ForEach-Object { [int]$_ })

    # Step A: Handle month & week boundary transitions BEFORE observing curDraw
    if ($curYm -ne $activeYm) {
        if ($activeYm -ne "") {
            for ($bNum = 1; $bNum -le 39; $bNum++) {
                $prevMonthW4Freq[$bNum] = $activeMonthWeekFreq[4, $bNum]
            }
            $hasPrevMonthW4 = ($activeMonthWeekDraws[4] -gt 0)
        }
        $activeYm = $curYm
        $activeMonthMtd       = New-Object 'int[]' 40
        $activeMonthWeekFreq  = New-Object 'int[,]' 5, 40
        $activeMonthWeekDraws = New-Object 'int[]' 5
        $lastSeenWeek         = 0
        $drawNumInCurWeek     = 0
    }

    if ($curWeek -ne $lastSeenWeek) {
        $lastSeenWeek = $curWeek
        $drawNumInCurWeek = 1
    } else {
        $drawNumInCurWeek += 1
    }

    # Build strictly causal prev-intra-week vector if curWeek in 2..4
    $prevIntraArr = New-Object 'int[]' 40
    $hasPrevIntra = $false
    if ($curWeek -ge 2) {
        $prevWIdx = $curWeek - 1
        if ($activeMonthWeekDraws[$prevWIdx] -gt 0) {
            $hasPrevIntra = $true
            for ($bNum = 1; $bNum -le 39; $bNum++) {
                $prevIntraArr[$bNum] = $activeMonthWeekFreq[$prevWIdx, $bNum]
            }
        }
    }

    # Step B: Strictly Out-of-Sample Blind Prediction for 2026
    if ($curYear -eq 2026) {
        $mtdB0 = New-Object 'double[]' 40
        $mtdB1 = New-Object 'double[]' 40
        $mtdB2 = New-Object 'double[]' 40
        for ($bNum = 1; $bNum -le 39; $bNum++) {
            $mCnt = $activeMonthMtd[$bNum]
            if ($mCnt -le 0) { $mtdB0[$bNum] = 1.0 }
            elseif ($mCnt -eq 1) { $mtdB1[$bNum] = 1.0 }
            else { $mtdB2[$bNum] = 1.0 }
        }

        $l6Nums = $null
        if ($drawIdx -ge 6) {
            $l6Nums = @($allDraws[$drawIdx - 6].nums | ForEach-Object { [int]$_ })
        }

        $predProbs = Invoke-Agent2Predict `
            -targetWeek $curWeek `
            -targetMonth $curMonth `
            -drawPosInWeek $drawNumInCurWeek `
            -prevW4FreqRef $prevMonthW4Freq `
            -usePrevW4 $hasPrevMonthW4 `
            -prevIntraFreqRef $prevIntraArr `
            -usePrevIntra $hasPrevIntra `
            -lag6Nums $l6Nums `
            -mtdProbB0 $mtdB0 `
            -mtdProbB1 $mtdB1 `
            -mtdProbB2 $mtdB2

        # Pick Top-5 highest probability balls (deterministic tie-break by ball number)
        $ranked = @()
        for ($bNum = 1; $bNum -le 39; $bNum++) {
            $ranked += [pscustomobject]@{ Num = $bNum; Prob = $predProbs[$bNum - 1] }
        }
        $top5Nums = @($ranked | Sort-Object @{Expression = { $_.Prob }; Descending = $true }, @{Expression = { $_.Num }; Ascending = $true } | Select-Object -First 5 | ForEach-Object { [int]$_.Num })

        $hitCount = 0
        foreach ($actualBall in $curNums) {
            if ($top5Nums -contains $actualBall) { $hitCount++ }
            $blindTrueProbSum += $predProbs[$actualBall - 1]
        }

        $blindDraws++
        $blindTotalHits += $hitCount
        if ($hitCount -eq 2) { $blindHits2++ }
        elseif ($hitCount -eq 3) { $blindHits3++ }
        elseif ($hitCount -eq 4) { $blindHits4++ }
        elseif ($hitCount -eq 5) { $blindHits5++ }
        $blindTotalPrize += (Get-Prize $hitCount)
    }

    # Step C: Update Causal Accumulators AFTER Prediction
    $inDraw = New-Object 'bool[]' 40
    foreach ($actualBall in $curNums) { $inDraw[$actualBall] = $true }

    # 1. Update MTD bucket opportunity & hit stats (using pre-draw activeMonthMtd)
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $bkIdx = Get-BucketIdx $activeMonthMtd[$bNum]
        $mtdOpp[$curWeek, $bkIdx] += 1.0
        if ($inDraw[$bNum]) { $mtdHit[$curWeek, $bkIdx] += 1.0 }
    }

    # 2. Update Cross-Month W4->W1 or Intra-Month prev-week stats
    if ($curWeek -eq 1 -and $hasPrevMonthW4) {
        for ($prevA = 1; $prevA -le 39; $prevA++) {
            if ($prevMonthW4Freq[$prevA] -gt 0) {
                $w4ToW1Denom[$prevA] += 1.0
                foreach ($actualBall in $curNums) {
                    $w4ToW1Trans[$prevA, $actualBall] += 1.0
                }
            }
            $bkIdx = Get-BucketIdx $prevMonthW4Freq[$prevA]
            $w4CarryOpp[$bkIdx] += 1.0
            if ($inDraw[$prevA]) { $w4CarryHit[$bkIdx] += 1.0 }
        }
    } elseif ($curWeek -ge 2 -and $hasPrevIntra) {
        for ($prevA = 1; $prevA -le 39; $prevA++) {
            if ($prevIntraArr[$prevA] -gt 0) {
                $intraDenom[$curWeek, $prevA] += 1.0
                foreach ($actualBall in $curNums) {
                    $intraTrans[$curWeek, $prevA, $actualBall] += 1.0
                }
            }
            $bkIdx = Get-BucketIdx $prevIntraArr[$prevA]
            $intraCarryOpp[$curWeek, $bkIdx] += 1.0
            if ($inDraw[$prevA]) { $intraCarryHit[$curWeek, $bkIdx] += 1.0 }
        }
    }

    # 3. Update Lag-6 transition stats
    if ($drawIdx -ge 6) {
        $prev6Nums = @($allDraws[$drawIdx - 6].nums | ForEach-Object { [int]$_ })
        foreach ($p6Ball in $prev6Nums) {
            $lag6Denom[$p6Ball] += 1.0
            foreach ($actualBall in $curNums) {
                $lag6Trans[$p6Ball, $actualBall] += 1.0
            }
        }
    }

    # 4. Update Week & Month frequency tables
    $weekDrawCount[$curWeek] += 1.0
    $monthDrawCount[$curMonth] += 1.0
    foreach ($actualBall in $curNums) {
        $weekBallCount[$curWeek, $actualBall] += 1.0
        $monthBallCount[$curMonth, $actualBall] += 1.0
        $activeMonthMtd[$actualBall] += 1
        $activeMonthWeekFreq[$curWeek, $actualBall] += 1
    }
    $activeMonthWeekDraws[$curWeek] += 1
}

# --- Compute 2026 Blind Test Metrics ---
$avgHits2026 = $blindTotalHits / [double]$blindDraws
$seHits2026  = $THEO_SD_HITS / [Math]::Sqrt([double]$blindDraws)
$zScore2026  = ($avgHits2026 - $THEO_MEAN_HITS) / $seHits2026
$pValue2026  = Get-NormalTwoSidedP $zScore2026
$cost2026    = $blindDraws * 50
$roiPct2026  = (($blindTotalPrize - $cost2026) / [double]$cost2026) * 100.0
$avgTrueProbPct2026 = ($blindTrueProbSum / ([double]$blindDraws * 5.0)) * 100.0

Write-Host "=== Agent 2: 2026 Blind Test ($blindDraws draws) ==="
Write-Host ("AvgHits: {0:F4} (Theo: {1:F4}) | z={2:F4} | p={3:F4}" -f $avgHits2026, $THEO_MEAN_HITS, $zScore2026, $pValue2026)
Write-Host ("Hits 2/3/4/5: {0}/{1}/{2}/{3} | Prize: NT`${4} | Cost: NT`${5} | ROI: {6:F2}%" -f $blindHits2, $blindHits3, $blindHits4, $blindHits5, $blindTotalPrize, $cost2026, $roiPct2026)
Write-Host ("Avg True Ball Pred Prob: {0:F4}% (Uniform: {1:F4}%)" -f $avgTrueProbPct2026, ($UNIF_P * 100.0))

# --- Full-Data Diagnostics for Honest Scientific Reporting (1,571 draws) ---
Write-Host "`n=== Empirical Monthly-Cycle Diagnostics (All $totalDraws Draws) ==="
for ($bk = 0; $bk -lt 3; $bk++) {
    $totH = 0.0; $totO = 0.0
    for ($wk = 1; $wk -le 4; $wk++) { $totH += $mtdHit[$wk, $bk]; $totO += $mtdOpp[$wk, $bk] }
    $ratePct = if ($totO -gt 0) { ($totH / $totO) * 100.0 } else { 0.0 }
    Write-Host ("MTD Bucket {0} (0/1/2+): hitRate={1:F3}% (n_opp={2:F0}, theo=12.821%)" -f $bk, $ratePct, $totO)
}
for ($bk = 0; $bk -lt 3; $bk++) {
    $cRatePct = if ($w4CarryOpp[$bk] -gt 0) { ($w4CarryHit[$bk] / $w4CarryOpp[$bk]) * 100.0 } else { 0.0 }
    Write-Host ("Prev-Month W4->W1 Bucket {0}: hitRate={1:F3}% (n_opp={2:F0}, theo=12.821%)" -f $bk, $cRatePct, $w4CarryOpp[$bk])
}

# --- Dynamically Forecast Next 6 Non-Sunday Draws After Latest Real Draw ---
$dowNamesDyn = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$latestDrawDt = [datetime]::ParseExact($allDraws[$totalDraws - 1].date, "yyyy-MM-dd", $null)
$nextWeekSchedule = @()
$probeDt = $latestDrawDt.AddDays(1)
while ($nextWeekSchedule.Count -lt 6) {
    if ($probeDt.DayOfWeek -ne [DayOfWeek]::Sunday) {
        $wNum = if ($probeDt.Day -le 7) { 1 } elseif ($probeDt.Day -le 14) { 2 } elseif ($probeDt.Day -le 21) { 3 } else { 4 }
        $nextWeekSchedule += @{
            date      = $probeDt.ToString("yyyy-MM-dd")
            yearMonth = $probeDt.ToString("yyyy-MM")
            weekday   = $dowNamesDyn[[int]$probeDt.DayOfWeek]
            weekLabel = "W$wNum"
            weekNum   = $wNum
            monthNum  = $probeDt.Month
        }
    }
    $probeDt = $probeDt.AddDays(1)
}

# Initialize prevW4 and MTD state cleanly depending on whether next draw starts a new month or continues activeYm
$firstTargetYm = $nextWeekSchedule[0].yearMonth
$dec2026W4Freq = New-Object 'int[]' 40
$qMtd0 = New-Object 'double[]' 40
$qMtd1 = New-Object 'double[]' 40
$qMtd2 = New-Object 'double[]' 40

if ($firstTargetYm -ne $activeYm) {
    $dec2026W4Count = $activeMonthWeekDraws[4]
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $dec2026W4Freq[$bNum] = $activeMonthWeekFreq[4, $bNum]
        $qMtd0[$bNum] = 1.0; $qMtd1[$bNum] = 0.0; $qMtd2[$bNum] = 0.0
    }
} else {
    $dec2026W4Count = 0
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $dec2026W4Freq[$bNum] = $prevMonthW4Freq[$bNum]
        if ($prevMonthW4Freq[$bNum] -gt 0) { $dec2026W4Count++ }
        $mc = $activeMonthMtd[$bNum]
        if ($mc -le 0) { $qMtd0[$bNum] = 1.0; $qMtd1[$bNum] = 0.0; $qMtd2[$bNum] = 0.0 }
        elseif ($mc -eq 1) { $qMtd0[$bNum] = 0.0; $qMtd1[$bNum] = 1.0; $qMtd2[$bNum] = 0.0 }
        else { $qMtd0[$bNum] = 0.0; $qMtd1[$bNum] = 0.0; $qMtd2[$bNum] = 1.0 }
    }
}
$emptyIntra = New-Object 'int[]' 40

$nextWeekResults = @()
Write-Host "`n=== Next Week 6-Draw Forecast ($($nextWeekSchedule[0].date) .. $($nextWeekSchedule[5].date)) ==="

for ($dayIdx = 0; $dayIdx -lt $nextWeekSchedule.Count; $dayIdx++) {
    $sched = $nextWeekSchedule[$dayIdx]
    $lag6DrawObj = $allDraws[$totalDraws - 6 + $dayIdx]
    $lag6NumsReal = @($lag6DrawObj.nums | ForEach-Object { [int]$_ })
    $lag6DateStr = [string]$lag6DrawObj.date

    $rawProbs = Invoke-Agent2Predict `
        -targetWeek $sched.weekNum `
        -targetMonth $sched.monthNum `
        -drawPosInWeek ($dayIdx + 1) `
        -prevW4FreqRef $dec2026W4Freq `
        -usePrevW4 $true `
        -prevIntraFreqRef $emptyIntra `
        -usePrevIntra $false `
        -lag6Nums $lag6NumsReal `
        -mtdProbB0 $qMtd0 `
        -mtdProbB1 $qMtd1 `
        -mtdProbB2 $qMtd2

    # Round probs39 to 6 decimal places while guaranteeing exact sum = 1.0 and zero NaN
    $roundedProbs = New-Object 'double[]' 39
    $sumRounded = 0.0
    $maxIdx = 0
    $maxVal = -1.0
    for ($idx = 0; $idx -lt 39; $idx++) {
        $vRaw = $rawProbs[$idx]
        if ([double]::IsNaN($vRaw) -or [double]::IsInfinity($vRaw) -or $vRaw -lt 0.0) {
            throw "Invalid probability detected on $($sched.date) ball $($idx + 1): $vRaw"
        }
        $rv = [Math]::Round($vRaw, 6)
        $roundedProbs[$idx] = $rv
        $sumRounded += $rv
        if ($rv -gt $maxVal) {
            $maxVal = $rv
            $maxIdx = $idx
        }
    }
    $residual = [Math]::Round(1.0 - $sumRounded, 6)
    $roundedProbs[$maxIdx] = [Math]::Round($roundedProbs[$maxIdx] + $residual, 6)

    # Top-5 by highest probability, then sorted ascending as integers, with matching percentages
    $rankList = @()
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $rankList += [pscustomobject]@{ Num = $bNum; Prob = $roundedProbs[$bNum - 1] }
    }
    $top5Selected = @($rankList | Sort-Object @{Expression = { $_.Prob }; Descending = $true }, @{Expression = { $_.Num }; Ascending = $true } | Select-Object -First 5)
    $top5SortedAsc = @($top5Selected | Sort-Object Num)

    $top5Ints = @($top5SortedAsc | ForEach-Object { [int]$_.Num })
    $top5Pcts = @($top5SortedAsc | ForEach-Object { [Math]::Round($_.Prob * 100.0, 2) })

    # Count how many of top5 appeared in 2026-12 W4 for rationale
    $carryCnt = 0
    foreach ($tn in $top5Ints) { if ($dec2026W4Freq[$tn] -gt 0) { $carryCnt++ } }
    $dayNumInW1 = $dayIdx + 1
    $mtdNote = if ($dayIdx -eq 0) { "月初首期全39號皆未開" } else { "W1第${dayNumInW1}期累進月內未開補齊權重" }
    $rationaleStr = "1月W1歷史分佈結合2026-12 W4跨月銜接（${carryCnt}/5號具W4關聯）與同星期Lag-6（$lag6DateStr）轉移，${mtdNote}。"

    Write-Host ("  {0} ({1} {2}) | Top5: [{3}] | Probs%: [{4}] | Lag6: {5}" -f $sched.date, $sched.weekday, $sched.weekLabel, ($top5Ints -join ","), ($top5Pcts -join ","), $lag6DateStr)

    $nextWeekResults += [pscustomobject]@{
        date      = $sched.date
        weekday   = $sched.weekday
        weekLabel = $sched.weekLabel
        probs39   = @($roundedProbs)
        top5      = $top5Ints
        top5Probs = $top5Pcts
        rationale = $rationaleStr
    }

    # Propagate Markov Month-to-Date state probabilities for next day in W1
    for ($bNum = 1; $bNum -le 39; $bNum++) {
        $hitProb = [Math]::Min(0.95, 5.0 * $rawProbs[$bNum - 1])
        $old0 = $qMtd0[$bNum]
        $old1 = $qMtd1[$bNum]
        $old2 = $qMtd2[$bNum]
        $qMtd2[$bNum] = $old2 + ($old1 * $hitProb)
        $qMtd1[$bNum] = ($old1 * (1.0 - $hitProb)) + ($old0 * $hitProb)
        $qMtd0[$bNum] = $old0 * (1.0 - $hitProb)
    }
}

# --- Assemble Output JSON Payload ---
$outputObj = [pscustomobject]@{
    agentId     = "agent2"
    agentName   = "每月4週週期與跨月輪動專家"
    methodology = "結合 W1–W4 週期分佈、同月份跨年季節性、W4→W1 跨月銜接與月內未開號碼動態"
    blind2026   = [pscustomobject]@{
        draws          = $blindDraws
        avgHits        = [Math]::Round($avgHits2026, 4)
        zScore         = [Math]::Round($zScore2026, 4)
        pValue         = [Math]::Round($pValue2026, 4)
        hits2          = $blindHits2
        hits3          = $blindHits3
        hits4          = $blindHits4
        hits5          = $blindHits5
        totalPrize     = [long]$blindTotalPrize
        cost           = [long]$cost2026
        roiPct         = [Math]::Round($roiPct2026, 2)
        avgTrueProbPct = [Math]::Round($avgTrueProbPct2026, 4)
    }
    nextWeek    = $nextWeekResults
}

# Ensure output directory exists and write UTF-8 (No BOM)
$outDir = Split-Path -Parent $OutPath
if ($outDir -and -not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}
$absOutPath = [System.IO.Path]::GetFullPath((Join-Path (Get-Location) $OutPath))
$jsonContent = $outputObj | ConvertTo-Json -Depth 6
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($absOutPath, $jsonContent, $utf8NoBom)

Write-Host "`nSaved UTF-8 (No BOM) JSON to: $absOutPath"
