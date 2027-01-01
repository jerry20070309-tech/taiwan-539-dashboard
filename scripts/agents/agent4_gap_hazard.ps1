param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutPath  = "data/agent_results/agent4.json"
)

$ErrorActionPreference = "Stop"

# ==============================================================================
# Agent 4: Bayesian Gap Survival Hazard & Multi-Scale EWMA Expert
# Method:
#   1. Empirical survival hazard curve h(g) = P(hit at gap g | gap >= g) for
#      g in {1..30+} with Beta-Binomial Bayesian shrinkage toward p0 = 5/39.
#      Strictly estimated on 2022-2025 (1,255 draws) for 2026 blind test;
#      zero 2026 leakage.
#   2. Multi-scale causal EWMA (Short=10, Medium=30, Long=90 draws) with
#      asymptotic variance standardization.
#   3. Strict causal 2026 out-of-sample blind test (316 draws).
#   4. Multi-step forward Bayesian Markov gap-distribution & expected EWMA
#      propagation for the next 6 draws (2027-01-01 to 2027-01-07), refitting
#      the hazard curve on all available history through 2026-12-31.
# ==============================================================================

# --- Statistical Helper Functions ---
function Get-Erfc([double]$xVal) {
    $zAbs = [Math]::Abs($xVal)
    $tVal = 1.0 / (1.0 + 0.3275911 * $zAbs)
    $poly = $tVal * (0.254829592 + $tVal * (-0.284496736 + $tVal * (1.421413741 + $tVal * (-1.453152027 + $tVal * 1.061405429))))
    $erfcRes = $poly * [Math]::Exp(-$zAbs * $zAbs)
    if ($xVal -lt 0.0) { return 2.0 - $erfcRes } else { return $erfcRes }
}

function Get-NormalTwoSidedP([double]$zScoreVal) {
    $arg = [Math]::Abs($zScoreVal) / [Math]::Sqrt(2.0)
    return Get-Erfc $arg
}

function Get-PrizeAmount([int]$matchCount) {
    switch ($matchCount) {
        5 { return 8000000L }
        4 { return 20000L }
        3 { return 300L }
        2 { return 50L }
        default { return 0L }
    }
}

# Fit empirical survival hazard curve h(g) for g = 1..30 (bin 30 = 30+)
# strictly over draw indices [0 .. maxTrainIdx]
function Fit-SurvivalHazardCurve([object[]]$drawsArr, [int]$maxTrainIdx, [double]$priorStrength, [double]$baseProb) {
    $atRiskArr = New-Object 'double[]' 31
    $hitArr    = New-Object 'double[]' 31
    $seenIdx   = New-Object 'int[]' 40
    for ($ballNum = 1; $ballNum -le 39; $ballNum++) { $seenIdx[$ballNum] = -1 }

    for ($drawIdx = 0; $drawIdx -le $maxTrainIdx; $drawIdx++) {
        $drawnNums = $drawsArr[$drawIdx].nums
        $hitMask = New-Object 'bool[]' 40
        foreach ($rawBall in $drawnNums) {
            $bInt = [int]$rawBall
            $hitMask[$bInt] = $true
        }

        for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
            $prevSeen = $seenIdx[$ballNum]
            if ($prevSeen -ge 0) {
                $gapLen = $drawIdx - $prevSeen
                $gapBin = if ($gapLen -gt 30) { 30 } else { $gapLen }
                $atRiskArr[$gapBin] += 1.0
                if ($hitMask[$ballNum]) {
                    $hitArr[$gapBin] += 1.0
                }
            }
        }

        for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
            if ($hitMask[$ballNum]) { $seenIdx[$ballNum] = $drawIdx }
        }
    }

    $hazardArr = New-Object 'double[]' 31
    $chiSqStat = 0.0
    for ($binIdx = 1; $binIdx -le 30; $binIdx++) {
        $riskCnt = $atRiskArr[$binIdx]
        $hitCnt  = $hitArr[$binIdx]
        $hazardArr[$binIdx] = ($hitCnt + $priorStrength * $baseProb) / ($riskCnt + $priorStrength)
        if ($riskCnt -gt 0.0) {
            $expHit = $riskCnt * $baseProb
            $expMiss = $riskCnt * (1.0 - $baseProb)
            $obsMiss = $riskCnt - $hitCnt
            $chiSqStat += (($hitCnt - $expHit) * ($hitCnt - $expHit)) / $expHit
            $chiSqStat += (($obsMiss - $expMiss) * ($obsMiss - $expMiss)) / $expMiss
        }
    }

    return [pscustomobject]@{
        hazard  = $hazardArr
        atRisk  = $atRiskArr
        hits    = $hitArr
        chiSq29 = $chiSqStat
    }
}

# Compute normalized 39-ball probability array (0-indexed: index 0 = ball 1 .. index 38 = ball 39)
function Get-NormalizedProbs39(
    [double[]]$effHazardArr,
    [double[]]$ewma10Arr,
    [double[]]$ewma30Arr,
    [double[]]$ewma90Arr,
    [double]$baseProb,
    [double]$sd10,
    [double]$sd30,
    [double]$sd90,
    [double]$wHaz,
    [double]$wShort,
    [double]$wMed,
    [double]$wLong
) {
    $rawScores = New-Object 'double[]' 39
    $maxScore  = -1e18

    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $hVal = $effHazardArr[$ballNum]
        if ($hVal -lt 1e-9) { $hVal = 1e-9 }
        $logHazLift = [Math]::Log($hVal / $baseProb)

        $dev10 = ($ewma10Arr[$ballNum] - $baseProb) / $sd10
        $dev30 = ($ewma30Arr[$ballNum] - $baseProb) / $sd30
        $dev90 = ($ewma90Arr[$ballNum] - $baseProb) / $sd90

        $scoreVal = $wHaz * $logHazLift + $wShort * $dev10 + $wMed * $dev30 + $wLong * $dev90
        $rawScores[$ballNum - 1] = $scoreVal
        if ($scoreVal -gt $maxScore) { $maxScore = $scoreVal }
    }

    $expScores = New-Object 'double[]' 39
    $sumExp = 0.0
    for ($posIdx = 0; $posIdx -lt 39; $posIdx++) {
        $ev = [Math]::Exp($rawScores[$posIdx] - $maxScore)
        $expScores[$posIdx] = $ev
        $sumExp += $ev
    }

    $probsOut = New-Object 'double[]' 39
    for ($posIdx = 0; $posIdx -lt 39; $posIdx++) {
        $probsOut[$posIdx] = $expScores[$posIdx] / $sumExp
    }

    return $probsOut
}

function Format-RoundedProbs39([double[]]$probsRaw) {
    $rounded = New-Object 'double[]' 39
    $sumRounded = 0.0
    $maxIdx = 0
    $maxVal = -1.0
    for ($posIdx = 0; $posIdx -lt 39; $posIdx++) {
        $rv = [Math]::Round($probsRaw[$posIdx], 6)
        $rounded[$posIdx] = $rv
        $sumRounded += $rv
        if ($rv -gt $maxVal) {
            $maxVal = $rv
            $maxIdx = $posIdx
        }
    }
    $diff = [Math]::Round(1.0 - $sumRounded, 6)
    $rounded[$maxIdx] = [Math]::Round($rounded[$maxIdx] + $diff, 6)
    return $rounded
}

function Get-Top5Ascending([double[]]$probs39Arr) {
    $pairs = New-Object System.Collections.Generic.List[object]
    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $pairs.Add([pscustomobject]@{
            ball = $ballNum
            prob = $probs39Arr[$ballNum - 1]
        })
    }
    $top5Ranked = @($pairs | Sort-Object -Property @{Expression="prob";Descending=$true}, @{Expression="ball";Ascending=$true} | Select-Object -First 5)
    $top5AscObj = @($top5Ranked | Sort-Object -Property ball)

    $top5Balls = @()
    $top5Pcts  = @()
    for ($kIdx = 0; $kIdx -lt 5; $kIdx++) {
        $bNum = [int]$top5AscObj[$kIdx].ball
        $top5Balls += $bNum
        $top5Pcts  += [Math]::Round($probs39Arr[$bNum - 1] * 100.0, 2)
    }

    return [pscustomobject]@{
        top5      = $top5Balls
        top5Probs = $top5Pcts
        top1Ball  = [int]$top5Ranked[0].ball
        top1Prob  = [double]$top5Ranked[0].prob
    }
}

# --- Constants & Model Hyperparameters ---
$THEO_P0         = 5.0 / 39.0
$THEO_MEAN_HITS  = 25.0 / 39.0
$THEO_SD_HITS    = [Math]::Sqrt(5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0))
$PRIOR_KAPPA     = 60.0

# Multi-scale EWMA spans: 10 (short), 30 (medium), 90 (long)
$ALPHA_10 = 2.0 / 11.0
$ALPHA_30 = 2.0 / 31.0
$ALPHA_90 = 2.0 / 91.0

$SD_EWMA_10 = [Math]::Sqrt(($ALPHA_10 / (2.0 - $ALPHA_10)) * $THEO_P0 * (1.0 - $THEO_P0))
$SD_EWMA_30 = [Math]::Sqrt(($ALPHA_30 / (2.0 - $ALPHA_30)) * $THEO_P0 * (1.0 - $THEO_P0))
$SD_EWMA_90 = [Math]::Sqrt(($ALPHA_90 / (2.0 - $ALPHA_90)) * $THEO_P0 * (1.0 - $THEO_P0))

# Log-linear Bayesian weights (calibrated strictly on 2022-2024 -> 2025; zero 2026 touch)
$W_HAZARD = 1.00
$W_SHORT  = 0.05
$W_MED    = -0.04
$W_LONG   = -0.03

# --- Load Official Historical Data ---
if (-not (Test-Path $DataPath)) {
    throw "Data file not found: $DataPath"
}

$allDraws = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allDraws = $allDraws | Sort-Object period
$totalDraws = $allDraws.Count

# Identify exact 2022-2025 training boundary and 2026 blind-test indices
$lastTrainIdx2025 = -1
$firstIdx2026 = -1
$count2026 = 0
for ($drawIdx = 0; $drawIdx -lt $totalDraws; $drawIdx++) {
    $yrVal = [int]$allDraws[$drawIdx].year
    if ($yrVal -le 2025) {
        $lastTrainIdx2025 = $drawIdx
    } elseif ($yrVal -eq 2026) {
        if ($firstIdx2026 -lt 0) { $firstIdx2026 = $drawIdx }
        $count2026++
    }
}

if ($lastTrainIdx2025 -lt 0 -or $count2026 -le 0) {
    throw "Unexpected year split in data: lastTrainIdx2025=$lastTrainIdx2025, count2026=$count2026"
}

Write-Host "Loaded $totalDraws draws ($($allDraws[0].date) to $($allDraws[$totalDraws - 1].date))"
Write-Host "Training split (2022-2025): $($lastTrainIdx2025 + 1) draws | Blind test split (2026): $count2026 draws"

# ==============================================================================
# PHASE 1: Fit Survival Hazard Curve strictly on 2022-2025 (No 2026 Leakage)
# ==============================================================================
$fit2025 = Fit-SurvivalHazardCurve $allDraws $lastTrainIdx2025 $PRIOR_KAPPA $THEO_P0
$hazard2025 = $fit2025.hazard
# 30 gap bins, each a binomial test against the fixed theoretical p0=5/39 (no fitted parameter) -> df = 30 (not 29).
# Note: at-risk observations of different balls within one draw are not fully independent, so p is approximate.
Write-Host ("2022-2025 Survival Hazard Curve fitted (chi2 vs p0=5/39, 30 bins, df=30: {0:F2})" -f $fit2025.chiSq29)

# ==============================================================================
# PHASE 2: Strict Causal 2026 Out-of-Sample Blind Test (316 Draws)
# ==============================================================================
$lastSeenCausal = New-Object 'int[]' 40
$ewma10Causal   = New-Object 'double[]' 40
$ewma30Causal   = New-Object 'double[]' 40
$ewma90Causal   = New-Object 'double[]' 40
for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
    $lastSeenCausal[$ballNum] = -1
    $ewma10Causal[$ballNum]   = $THEO_P0
    $ewma30Causal[$ballNum]   = $THEO_P0
    $ewma90Causal[$ballNum]   = $THEO_P0
}

$hitsHist2026    = New-Object 'int[]' 6
$totalHits2026   = 0
$totalPrize2026  = 0L
$sumTrueProb2026 = 0.0
$evalDraws2026   = 0

for ($drawIdx = 0; $drawIdx -lt $totalDraws; $drawIdx++) {
    $currDraw = $allDraws[$drawIdx]
    $currYear = [int]$currDraw.year
    $actualNums = $currDraw.nums

    # STRICTLY CAUSAL PREDICTION BEFORE OBSERVING currDraw
    if ($currYear -eq 2026) {
        $effHazArr = New-Object 'double[]' 40
        for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
            $prevSeen = $lastSeenCausal[$ballNum]
            $gapLen = if ($prevSeen -ge 0) { $drawIdx - $prevSeen } else { 8 }
            $gapBin = if ($gapLen -gt 30) { 30 } else { $gapLen }
            $effHazArr[$ballNum] = $hazard2025[$gapBin]
        }

        $probs39 = Get-NormalizedProbs39 $effHazArr $ewma10Causal $ewma30Causal $ewma90Causal `
            $THEO_P0 $SD_EWMA_10 $SD_EWMA_30 $SD_EWMA_90 $W_HAZARD $W_SHORT $W_MED $W_LONG

        $topRes = Get-Top5Ascending $probs39
        $picked5 = $topRes.top5

        $hitMaskActual = New-Object 'bool[]' 40
        $trueProbSum = 0.0
        foreach ($actVal in $actualNums) {
            $actInt = [int]$actVal
            $hitMaskActual[$actInt] = $true
            $trueProbSum += $probs39[$actInt - 1]
        }
        $sumTrueProb2026 += ($trueProbSum / 5.0)

        $matchCnt = 0
        foreach ($pickVal in $picked5) {
            if ($hitMaskActual[$pickVal]) { $matchCnt++ }
        }
        $hitsHist2026[$matchCnt]++
        $totalHits2026 += $matchCnt
        $totalPrize2026 += (Get-PrizeAmount $matchCnt)
        $evalDraws2026++
    }

    # CAUSAL STATE UPDATE AFTER OBSERVING currDraw
    $obsMask = New-Object 'bool[]' 40
    foreach ($obsVal in $actualNums) { $obsMask[[int]$obsVal] = $true }
    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $indVal = if ($obsMask[$ballNum]) { 1.0 } else { 0.0 }
        $ewma10Causal[$ballNum] = (1.0 - $ALPHA_10) * $ewma10Causal[$ballNum] + $ALPHA_10 * $indVal
        $ewma30Causal[$ballNum] = (1.0 - $ALPHA_30) * $ewma30Causal[$ballNum] + $ALPHA_30 * $indVal
        $ewma90Causal[$ballNum] = (1.0 - $ALPHA_90) * $ewma90Causal[$ballNum] + $ALPHA_90 * $indVal
        if ($obsMask[$ballNum]) { $lastSeenCausal[$ballNum] = $drawIdx }
    }
}

$cost2026 = [int64]($evalDraws2026 * 50)
$avgHits2026 = $totalHits2026 / [double]$evalDraws2026
$zScore2026  = ($avgHits2026 - $THEO_MEAN_HITS) / ($THEO_SD_HITS / [Math]::Sqrt([double]$evalDraws2026))
$pValue2026  = Get-NormalTwoSidedP $zScore2026
$roiPct2026  = (100.0 * $totalPrize2026 / [double]$cost2026) - 100.0
$avgTrueProbPct2026 = 100.0 * ($sumTrueProb2026 / [double]$evalDraws2026)

Write-Host ("2026 Blind Test ({0} draws): avgHits={1:F4}, z={2:F4}, p={3:F4}, 2/3/4/5*={4}/{5}/{6}/{7}, prize={8}, ROI={9:F2}%, avgTrueProb={10:F4}%" -f `
    $evalDraws2026, $avgHits2026, $zScore2026, $pValue2026, `
    $hitsHist2026[2], $hitsHist2026[3], $hitsHist2026[4], $hitsHist2026[5], `
    $totalPrize2026, $roiPct2026, $avgTrueProbPct2026)

# ==============================================================================
# PHASE 3: Next-Week 6-Draw Forecast (2027-01-01 to 2027-01-07)
# Refit Survival Hazard Curve on all available history (2022-2026, 1,571 draws),
# then propagate gap state distributions (Chapman-Kolmogorov) & expected EWMAs.
# ==============================================================================
$fitFull = Fit-SurvivalHazardCurve $allDraws ($totalDraws - 1) $PRIOR_KAPPA $THEO_P0
$hazardFull = $fitFull.hazard

# Initialize exact gap distribution q(ball, g) for g = 1..30 as of 2027-01-01 (index = totalDraws)
$gapDistByBall = New-Object 'object[]' 40
$exactGapDay1  = New-Object 'int[]' 40
for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
    $distArr = New-Object 'double[]' 31
    $obsGap = if ($lastSeenCausal[$ballNum] -ge 0) { $totalDraws - $lastSeenCausal[$ballNum] } else { 8 }
    $obsBin = if ($obsGap -gt 30) { 30 } else { $obsGap }
    $distArr[$obsBin] = 1.0
    $gapDistByBall[$ballNum] = $distArr
    $exactGapDay1[$ballNum]  = $obsGap
}

$ewma10Fwd = $ewma10Causal.Clone()
$ewma30Fwd = $ewma30Causal.Clone()
$ewma90Fwd = $ewma90Causal.Clone()

$dowNamesDyn = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$latestDrawDt = [datetime]::ParseExact($allDraws[$totalDraws - 1].date, "yyyy-MM-dd", $null)
$targetDates = @()
$probeDt = $latestDrawDt.AddDays(1)
while ($targetDates.Count -lt 6) {
    if ($probeDt.DayOfWeek -ne [DayOfWeek]::Sunday) {
        $wNum = if ($probeDt.Day -le 7) { 1 } elseif ($probeDt.Day -le 14) { 2 } elseif ($probeDt.Day -le 21) { 3 } else { 4 }
        $targetDates += @{
            date      = $probeDt.ToString("yyyy-MM-dd")
            weekday   = $dowNamesDyn[[int]$probeDt.DayOfWeek]
            weekLabel = "W$wNum"
        }
    }
    $probeDt = $probeDt.AddDays(1)
}

$nextWeekList = New-Object System.Collections.Generic.List[object]

for ($stepIdx = 0; $stepIdx -lt $targetDates.Count; $stepIdx++) {
    $meta = $targetDates[$stepIdx]

    # Compute expected hazard E[h(g)] under current gap state distribution q(ball, g)
    $effHazFwd = New-Object 'double[]' 40
    $expGapFwd = New-Object 'double[]' 40
    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $qVec = $gapDistByBall[$ballNum]
        $eHaz = 0.0
        $eGap = 0.0
        for ($binIdx = 1; $binIdx -le 30; $binIdx++) {
            $qProb = $qVec[$binIdx]
            $eHaz += $qProb * $hazardFull[$binIdx]
            $eGap += $qProb * $binIdx
        }
        $effHazFwd[$ballNum] = $eHaz
        $expGapFwd[$ballNum] = $eGap
    }

    $probsRaw = Get-NormalizedProbs39 $effHazFwd $ewma10Fwd $ewma30Fwd $ewma90Fwd `
        $THEO_P0 $SD_EWMA_10 $SD_EWMA_30 $SD_EWMA_90 $W_HAZARD $W_SHORT $W_MED $W_LONG
    $probsRounded = Format-RoundedProbs39 $probsRaw

    # Strict validation: no NaN/Infinity, sum == 1.0
    $checkSum = 0.0
    for ($posIdx = 0; $posIdx -lt 39; $posIdx++) {
        $pv = $probsRounded[$posIdx]
        if ([double]::IsNaN($pv) -or [double]::IsInfinity($pv) -or $pv -le 0.0) {
            throw "Invalid probability detected at $($meta.date) index $posIdx : $pv"
        }
        $checkSum += $pv
    }
    if ([Math]::Abs($checkSum - 1.0) -gt 1e-5) {
        throw "Probability sum mismatch at $($meta.date): $checkSum"
    }

    $topResFwd = Get-Top5Ascending $probsRounded
    $leadBall  = $topResFwd.top1Ball
    $leadHazPct = [Math]::Round($effHazFwd[$leadBall] * 100.0, 2)
    $leadE10Pct = [Math]::Round($ewma10Fwd[$leadBall] * 100.0, 2)
    $leadE90Pct = [Math]::Round($ewma90Fwd[$leadBall] * 100.0, 2)

    $rationaleText = if ($stepIdx -eq 0) {
        "以 2026-12-31 實測遺漏與三尺度 EWMA 推估：首選 {0:D2} 號實測遺漏 {1} 期、貝氏風險率 {2:F2}%，10/90 期 EWMA 為 {3:F2}%/{4:F2}%。" -f $leadBall, $exactGapDay1[$leadBall], $leadHazPct, $leadE10Pct, $leadE90Pct
    } else {
        "經第 {0} 步馬可夫遺漏分佈與期望 EWMA 遞推：首選 {1:D2} 號期望遺漏 {2:F1} 期、期望風險率 {3:F2}%，10/90 期 EWMA 為 {4:F2}%/{5:F2}%。" -f ($stepIdx + 1), $leadBall, $expGapFwd[$leadBall], $leadHazPct, $leadE10Pct, $leadE90Pct
    }

    $probsOutJson = @()
    for ($posIdx = 0; $posIdx -lt 39; $posIdx++) {
        $probsOutJson += [double]$probsRounded[$posIdx]
    }
    $top5OutJson = @()
    $top5ProbsOutJson = @()
    for ($kIdx = 0; $kIdx -lt 5; $kIdx++) {
        $top5OutJson += [int]$topResFwd.top5[$kIdx]
        $top5ProbsOutJson += [double]$topResFwd.top5Probs[$kIdx]
    }

    $nextWeekList.Add([pscustomobject]@{
        date      = $meta.date
        weekday   = $meta.weekday
        weekLabel = $meta.weekLabel
        probs39   = $probsOutJson
        top5      = $top5OutJson
        top5Probs = $top5ProbsOutJson
        rationale = $rationaleText
    })

    # Forward Bayesian state propagation to next draw step
    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $margDrawProb = 5.0 * $probsRaw[$ballNum - 1]
        if ($margDrawProb -gt 0.99) { $margDrawProb = 0.99 }
        if ($margDrawProb -lt 0.001) { $margDrawProb = 0.001 }

        $qOld = $gapDistByBall[$ballNum]
        $qNew = New-Object 'double[]' 31
        $qNew[1] = $margDrawProb
        $missProb = 1.0 - $margDrawProb
        for ($binIdx = 2; $binIdx -le 29; $binIdx++) {
            $qNew[$binIdx] = $missProb * $qOld[$binIdx - 1]
        }
        $qNew[30] = $missProb * ($qOld[29] + $qOld[30])
        $gapDistByBall[$ballNum] = $qNew

        $ewma10Fwd[$ballNum] = (1.0 - $ALPHA_10) * $ewma10Fwd[$ballNum] + $ALPHA_10 * $margDrawProb
        $ewma30Fwd[$ballNum] = (1.0 - $ALPHA_30) * $ewma30Fwd[$ballNum] + $ALPHA_30 * $margDrawProb
        $ewma90Fwd[$ballNum] = (1.0 - $ALPHA_90) * $ewma90Fwd[$ballNum] + $ALPHA_90 * $margDrawProb
    }
}

# ==============================================================================
# PHASE 4: Assemble Output JSON (UTF-8 No BOM)
# ==============================================================================
$outputPayload = [pscustomobject]@{
    agentId     = "agent4"
    agentName   = "貝氏遺漏風險率與多尺度 EWMA 專家"
    methodology = "實證存活風險率 h(g) 曲線搭配 10/30/90 期三尺度 EWMA 貝氏平滑"
    blind2026   = [pscustomobject]@{
        draws          = $evalDraws2026
        avgHits        = [Math]::Round($avgHits2026, 4)
        zScore         = [Math]::Round($zScore2026, 4)
        pValue         = [Math]::Round($pValue2026, 4)
        hits2          = $hitsHist2026[2]
        hits3          = $hitsHist2026[3]
        hits4          = $hitsHist2026[4]
        hits5          = $hitsHist2026[5]
        totalPrize     = $totalPrize2026
        cost           = $cost2026
        roiPct         = [Math]::Round($roiPct2026, 2)
        avgTrueProbPct = [Math]::Round($avgTrueProbPct2026, 4)
    }
    nextWeek    = $nextWeekList.ToArray()
}

$outDir = Split-Path -Parent $OutPath
if ($outDir -and -not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

$fullOutPath = if ([System.IO.Path]::IsPathRooted($OutPath)) { $OutPath } else { Join-Path (Get-Location) $OutPath }
$jsonOutput  = $outputPayload | ConvertTo-Json -Depth 10
$utf8NoBom   = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($fullOutPath, $jsonOutput, $utf8NoBom)

Write-Host "Successfully saved Agent 4 output to: $OutPath"
