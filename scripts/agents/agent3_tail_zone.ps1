param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutPath = "data/agent_results/agent3.json"
)

$ErrorActionPreference = "Stop"

# --- Statistical Helper Functions ---
function Get-Erfc([double]$valX) {
    $absZ = [Math]::Abs($valX)
    $tau = 1.0 / (1.0 + 0.3275911 * $absZ)
    $poly = $tau * (0.254829592 + $tau * (-0.284496736 + $tau * (1.421413741 + $tau * (-1.453152027 + $tau * 1.061405429))))
    $res = $poly * [Math]::Exp(-$absZ * $absZ)
    if ($valX -lt 0.0) { return 2.0 - $res } else { return $res }
}

function Get-NormalTwoSidedP([double]$zVal) {
    $arg = [Math]::Abs($zVal) / [Math]::Sqrt(2.0)
    return Get-Erfc $arg
}

function Get-PrizeAmount([int]$hitCount) {
    switch ($hitCount) {
        5 { return 8000000L }
        4 { return 20000L }
        3 { return 300L }
        2 { return 50L }
        default { return 0L }
    }
}

function Get-ZoneIndex([int]$ballNum) {
    if ($ballNum -le 9) { return 0 }
    elseif ($ballNum -le 19) { return 1 }
    elseif ($ballNum -le 29) { return 2 }
    else { return 3 }
}

function Get-Clamp([double]$val, [double]$minVal, [double]$maxVal) {
    if ($val -lt $minVal) { return $minVal }
    if ($val -gt $maxVal) { return $maxVal }
    return $val
}

# --- Constants ---
$THEO_MEAN_HITS = 25.0 / 39.0
$THEO_SD_HITS   = [Math]::Sqrt(5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0))
$BASE_BALL_PROB = 5.0 / 39.0

# Tail counts in 1..39: tail 0 has 3 balls (10,20,30); tails 1..9 have 4 balls each
$TAIL_BALL_CNT = New-Object 'double[]' 10
$TAIL_BALL_CNT[0] = 3.0
for ($tIdx = 1; $tIdx -le 9; $tIdx++) { $TAIL_BALL_CNT[$tIdx] = 4.0 }

$TAIL_THEO_SHARE = New-Object 'double[]' 10
for ($tIdx = 0; $tIdx -le 9; $tIdx++) { $TAIL_THEO_SHARE[$tIdx] = $TAIL_BALL_CNT[$tIdx] / 39.0 }

# Zone sizes in 1..39: Z0=01-09 (9), Z1=10-19 (10), Z2=20-29 (10), Z3=30-39 (10)
$ZONE_NAMES = @("01-09", "10-19", "20-29", "30-39")
$ZONE_SIZES = @(9.0, 10.0, 10.0, 10.0)
$EXP_ZONE_5 = New-Object 'double[]' 4
for ($zIdx = 0; $zIdx -lt 4; $zIdx++) {
    $EXP_ZONE_5[$zIdx] = 25.0 * ($ZONE_SIZES[$zIdx] / 39.0)
}
$EXP_ODD_5  = 25.0 * (20.0 / 39.0)
$EXP_EVEN_5 = 25.0 * (19.0 / 39.0)
$EXP_SUM_MEAN = 100.0
$EXP_SUM_5_SD = [Math]::Sqrt(5.0 * ((39.0 * 39.0 - 1.0) / 12.0) * (34.0 / 38.0)) / [Math]::Sqrt(5.0)

# Model smoothing & regression hyperparameters (pre-registered, moderate shrinkage)
$ALPHA_TAIL_BASE = 10.0
$ALPHA_TAIL_L1   = 25.0
$ALPHA_TAIL_L6   = 25.0
$ALPHA_SAME_TAIL = 30.0
$ALPHA_BALL_BASE = 50.0
$LAMBDA_ZONE     = 0.22
$LAMBDA_PARITY   = 0.18
$LAMBDA_SUM      = 0.08

# --- Load Data ---
if (-not (Test-Path $DataPath)) {
    throw "Data file not found: $DataPath"
}

$allDraws = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allDraws = $allDraws | Sort-Object period
$totalDraws = $allDraws.Count
if ($totalDraws -lt 50) {
    throw "Insufficient draws: $totalDraws"
}

Write-Host "[Agent 3] Loaded $totalDraws draws ($($allDraws[0].date) to $($allDraws[$totalDraws - 1].date))"

# --- Causal State Counters (strictly updated AFTER predicting each draw) ---
$pastDraws     = 0.0
$ballCount     = New-Object 'double[]' 40
$tailCount     = New-Object 'double[]' 10
$totalTailObs  = 0.0

$tailLag1Mat   = New-Object 'double[,]' 10, 10   # [prevTail, currTail]
$tailLag1Denom = New-Object 'double[]' 10
$tailLag6Mat   = New-Object 'double[,]' 10, 10   # [prev6Tail, currTail]
$tailLag6Denom = New-Object 'double[]' 10

# Same-tail drag: when a ball's tail appeared in lag-1 draw, how often does that ball appear now?
$sameTailHit   = New-Object 'double[]' 40
$sameTailOpp   = New-Object 'double[]' 40

# --- Core Prediction Function (strictly using current causal state & given lag/window context) ---
function Invoke-ProjectProbs39(
    [double[]]$lag1TailDist,
    [double[]]$lag6TailDist,
    [double[]]$recentZoneCnt,
    [double]$recentOddCnt,
    [double]$recentEvenCnt,
    [double]$recentSumAvg
) {
    # Layer 1A: 10-Tail Base + Lag-1 + Lag-6 Transition Probability
    $tailProbBase = New-Object 'double[]' 10
    $tailProbL1   = New-Object 'double[]' 10
    $tailProbL6   = New-Object 'double[]' 10
    $tailProbMix  = New-Object 'double[]' 10
    $tailRelMult  = New-Object 'double[]' 10

    for ($currT = 0; $currT -le 9; $currT++) {
        $theoT = $TAIL_THEO_SHARE[$currT]
        $tailProbBase[$currT] = ($tailCount[$currT] + $ALPHA_TAIL_BASE * $theoT) / ($totalTailObs + $ALPHA_TAIL_BASE)

        $sumL1 = 0.0
        $sumL6 = 0.0
        for ($prevT = 0; $prevT -le 9; $prevT++) {
            $wL1 = $lag1TailDist[$prevT]
            if ($wL1 -gt 0.0) {
                $cntL1 = $tailLag1Mat[$prevT, $currT]
                $denL1 = $tailLag1Denom[$prevT]
                $pCondL1 = ($cntL1 + $ALPHA_TAIL_L1 * $theoT) / ($denL1 + $ALPHA_TAIL_L1)
                $sumL1 += $wL1 * $pCondL1
            }

            $wL6 = $lag6TailDist[$prevT]
            if ($wL6 -gt 0.0) {
                $cntL6 = $tailLag6Mat[$prevT, $currT]
                $denL6 = $tailLag6Denom[$prevT]
                $pCondL6 = ($cntL6 + $ALPHA_TAIL_L6 * $theoT) / ($denL6 + $ALPHA_TAIL_L6)
                $sumL6 += $wL6 * $pCondL6
            }
        }
        $tailProbL1[$currT] = $sumL1
        $tailProbL6[$currT] = $sumL6

        $mixVal = 0.20 * $tailProbBase[$currT] + 0.45 * $tailProbL1[$currT] + 0.35 * $tailProbL6[$currT]
        $tailProbMix[$currT] = $mixVal
        $tailRelMult[$currT] = $mixVal / $theoT
    }

    # Layer 2A: 4-Zone Mean-Reversion Weights (last 5 draws)
    $zoneWeight = New-Object 'double[]' 4
    $zoneDelta  = New-Object 'double[]' 4
    for ($zIdx = 0; $zIdx -lt 4; $zIdx++) {
        $expZ = $EXP_ZONE_5[$zIdx]
        $dZ = ($recentZoneCnt[$zIdx] - $expZ) / $expZ
        $zoneDelta[$zIdx] = $dZ
        $clampedDZ = Get-Clamp $dZ -1.0 1.0
        $zoneWeight[$zIdx] = [Math]::Exp(-$LAMBDA_ZONE * $clampedDZ)
    }

    # Layer 2B: Odd/Even Parity Mean-Reversion Weights (last 5 draws)
    $oddDelta  = ($recentOddCnt - $EXP_ODD_5) / $EXP_ODD_5
    $evenDelta = ($recentEvenCnt - $EXP_EVEN_5) / $EXP_EVEN_5
    $clampedOdd  = Get-Clamp $oddDelta -1.0 1.0
    $clampedEven = Get-Clamp $evenDelta -1.0 1.0
    $wOdd  = [Math]::Exp(-$LAMBDA_PARITY * $clampedOdd)
    $wEven = [Math]::Exp(-$LAMBDA_PARITY * $clampedEven)

    # Layer 2C: Sum Mean-Reversion Tilt (last 5 draws average sum vs 100)
    $sumZ = ($recentSumAvg - $EXP_SUM_MEAN) / $EXP_SUM_5_SD
    $clampedSumZ = Get-Clamp $sumZ -2.0 2.0

    # Layer 3: Same-Tail Drag Resonance x Tail x Zone x Parity x Sum x Ball Base -> Normalize to probs39
    $rawScores = New-Object 'double[]' 39
    $scoreSum  = 0.0

    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $tIdx = $ballNum % 10
        $zIdx = Get-ZoneIndex $ballNum
        $isOdd = (($ballNum % 2) -eq 1)

        # Ball base smoothed relative multiplier
        $pBallBase = ($ballCount[$ballNum] + $ALPHA_BALL_BASE * $BASE_BALL_PROB) / ($pastDraws + $ALPHA_BALL_BASE)
        $rBallBase = $pBallBase / $BASE_BALL_PROB

        # Same-tail drag multiplier (weighted by probability that this tail appeared in lag-1 draw)
        $tailActiveProb = 1.0 - [Math]::Pow((1.0 - (Get-Clamp $lag1TailDist[$tIdx] 0.0 1.0)), 5.0)
        $pSameTailCond = ($sameTailHit[$ballNum] + $ALPHA_SAME_TAIL * $BASE_BALL_PROB) / ($sameTailOpp[$ballNum] + $ALPHA_SAME_TAIL)
        $rSameTailFull = $pSameTailCond / $BASE_BALL_PROB
        $rSameTail = (1.0 - $tailActiveProb) * 1.0 + $tailActiveProb * $rSameTailFull

        # Structural weights
        $wZ = $zoneWeight[$zIdx]
        $wP = if ($isOdd) { $wOdd } else { $wEven }
        $normPos = ([double]$ballNum - 20.0) / 19.0
        $wS = [Math]::Exp(-$LAMBDA_SUM * $clampedSumZ * $normPos)

        $sc = $tailRelMult[$tIdx] * $rSameTail * $wZ * $wP * $wS * $rBallBase
        if ([double]::IsNaN($sc) -or [double]::IsInfinity($sc) -or $sc -le 0.0) {
            $sc = 1.0
        }
        $rawScores[$ballNum - 1] = $sc
        $scoreSum += $sc
    }

    $probs = New-Object 'double[]' 39
    for ($idx39 = 0; $idx39 -lt 39; $idx39++) {
        $probs[$idx39] = $rawScores[$idx39] / $scoreSum
    }

    return @{
        probs39     = $probs
        tailRelMult = $tailRelMult
        tailProbMix = $tailProbMix
        zoneWeight  = $zoneWeight
        zoneDelta   = $zoneDelta
        wOdd        = $wOdd
        wEven       = $wEven
        sumZ        = $sumZ
    }
}

# Helper: extract empirical tail distribution (sum=1) from a real draw's 5 numbers
function Get-TailDistFromNums([object[]]$drawNums) {
    $dist = New-Object 'double[]' 10
    foreach ($valNum in $drawNums) {
        $tVal = ([int]$valNum) % 10
        $dist[$tVal] += 0.2
    }
    return $dist
}

# Helper: compute top5 (ascending ints) and top5Probs (matching ascending order, in %)
function Get-Top5FromProbs([double[]]$probsArr) {
    $items = @()
    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $items += [PSCustomObject]@{
            ball = $ballNum
            prob = $probsArr[$ballNum - 1]
        }
    }
    $picked = $items | Sort-Object @{Expression = "prob"; Descending = $true}, @{Expression = "ball"; Descending = $false} | Select-Object -First 5
    $pickedAsc = $picked | Sort-Object ball

    $top5List = @()
    $top5ProbsList = @()
    foreach ($row in $pickedAsc) {
        $top5List += [int]$row.ball
        $top5ProbsList += [Math]::Round($row.prob * 100.0, 2)
    }
    return @{
        top5      = $top5List
        top5Probs = $top5ProbsList
    }
}

# --- Strictly Causal Walk-Forward Loop (2022..2026) + 2026 Blind Evaluation ---
$blindDraws = 0
$blindSumHits = 0
$blindHits2 = 0
$blindHits3 = 0
$blindHits4 = 0
$blindHits5 = 0
$blindTotalPrize = 0L
$blindTrueProbSum = 0.0

for ($drawIdx = 0; $drawIdx -lt $totalDraws; $drawIdx++) {
    $currDraw = $allDraws[$drawIdx]
    $currYear = [int]$currDraw.year
    $currNums = $currDraw.nums

    # If 2026, run strictly causal out-of-sample prediction BEFORE seeing currNums
    if ($currYear -eq 2026) {
        $lag1Dist = Get-TailDistFromNums $allDraws[$drawIdx - 1].nums
        $lag6Dist = Get-TailDistFromNums $allDraws[$drawIdx - 6].nums

        $recZone = New-Object 'double[]' 4
        $recOdd  = 0.0
        $recEven = 0.0
        $recSumTotal = 0.0
        for ($lookBack = 1; $lookBack -le 5; $lookBack++) {
            $pastD = $allDraws[$drawIdx - $lookBack]
            $dSum = 0.0
            foreach ($pVal in $pastD.nums) {
                $pInt = [int]$pVal
                $zI = Get-ZoneIndex $pInt
                $recZone[$zI] += 1.0
                if (($pInt % 2) -eq 1) { $recOdd += 1.0 } else { $recEven += 1.0 }
                $dSum += $pInt
            }
            $recSumTotal += $dSum
        }
        $recSumAvg = $recSumTotal / 5.0

        $predRes = Invoke-ProjectProbs39 $lag1Dist $lag6Dist $recZone $recOdd $recEven $recSumAvg
        $probs39 = $predRes.probs39
        $topInfo = Get-Top5FromProbs $probs39
        $predTop5 = $topInfo.top5

        # Score against true 2026 draw
        $hitCnt = 0
        $drawTrueProbSum = 0.0
        foreach ($trueVal in $currNums) {
            $trueInt = [int]$trueVal
            $drawTrueProbSum += $probs39[$trueInt - 1]
            if ($predTop5 -contains $trueInt) {
                $hitCnt += 1
            }
        }

        $blindDraws += 1
        $blindSumHits += $hitCnt
        $blindTrueProbSum += ($drawTrueProbSum / 5.0) * 100.0

        if ($hitCnt -eq 2) { $blindHits2 += 1 }
        elseif ($hitCnt -eq 3) { $blindHits3 += 1 }
        elseif ($hitCnt -eq 4) { $blindHits4 += 1 }
        elseif ($hitCnt -eq 5) { $blindHits5 += 1 }

        $blindTotalPrize += (Get-PrizeAmount $hitCnt)
    }

    # --- Update Causal State with Current Draw (ONLY after prediction) ---
    $pastDraws += 1.0
    $currTails = New-Object 'int[]' 5
    $currBallSet = New-Object 'bool[]' 40
    for ($sIdx = 0; $sIdx -lt 5; $sIdx++) {
        $bVal = [int]$currNums[$sIdx]
        $tVal = $bVal % 10
        $currTails[$sIdx] = $tVal
        $currBallSet[$bVal] = $true
        $ballCount[$bVal] += 1.0
        $tailCount[$tVal] += 1.0
        $totalTailObs += 1.0
    }

    # Update Lag-1 tail transitions & same-tail drag
    if ($drawIdx -ge 1) {
        $prev1Nums = $allDraws[$drawIdx - 1].nums
        $prev1TailPresent = New-Object 'bool[]' 10
        foreach ($p1Val in $prev1Nums) {
            $p1Tail = ([int]$p1Val) % 10
            $prev1TailPresent[$p1Tail] = $true
            $tailLag1Denom[$p1Tail] += 5.0
            for ($sIdx = 0; $sIdx -lt 5; $sIdx++) {
                $cTail = $currTails[$sIdx]
                $tailLag1Mat[$p1Tail, $cTail] += 1.0
            }
        }

        for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
            $bTail = $ballNum % 10
            if ($prev1TailPresent[$bTail]) {
                $sameTailOpp[$ballNum] += 1.0
                if ($currBallSet[$ballNum]) {
                    $sameTailHit[$ballNum] += 1.0
                }
            }
        }
    }

    # Update Lag-6 tail transitions
    if ($drawIdx -ge 6) {
        $prev6Nums = $allDraws[$drawIdx - 6].nums
        foreach ($p6Val in $prev6Nums) {
            $p6Tail = ([int]$p6Val) % 10
            $tailLag6Denom[$p6Tail] += 5.0
            for ($sIdx = 0; $sIdx -lt 5; $sIdx++) {
                $cTail = $currTails[$sIdx]
                $tailLag6Mat[$p6Tail, $cTail] += 1.0
            }
        }
    }
}

# --- Compute 2026 Blind Test Metrics ---
$blindAvgHits = [double]$blindSumHits / [double]$blindDraws
$blindSe = $THEO_SD_HITS / [Math]::Sqrt([double]$blindDraws)
$blindZ = ($blindAvgHits - $THEO_MEAN_HITS) / $blindSe
$blindP = Get-NormalTwoSidedP $blindZ
$blindCost = $blindDraws * 50
$blindRoiPct = (([double]$blindTotalPrize - [double]$blindCost) / [double]$blindCost) * 100.0
$blindAvgTrueProbPct = $blindTrueProbSum / [double]$blindDraws

Write-Host ("2026 Blind ({0} draws): avgHits={1:F4}, z={2:F4}, p={3:F4}, 2*={4}, 3*={5}, 4*={6}, 5*={7}, prize={8}, ROI={9:F2}%, avgTrueProb={10:F4}%" -f `
    $blindDraws, $blindAvgHits, $blindZ, $blindP, $blindHits2, $blindHits3, $blindHits4, $blindHits5, $blindTotalPrize, $blindRoiPct, $blindAvgTrueProbPct)

# --- Diagnostic Chi-Square Tests on Full History (for scientific reporting) ---
# 1. Tail uniformity chi-square (df=9)
$tailChiSq = 0.0
for ($tIdx = 0; $tIdx -le 9; $tIdx++) {
    $expCnt = $totalTailObs * $TAIL_THEO_SHARE[$tIdx]
    $diff = $tailCount[$tIdx] - $expCnt
    $tailChiSq += ($diff * $diff) / $expCnt
}
# 2. Lag-1 tail transition 10x10 independence chi-square (df=81)
$l1Total = 0.0
$l1RowSum = New-Object 'double[]' 10
$l1ColSum = New-Object 'double[]' 10
for ($rIdx = 0; $rIdx -le 9; $rIdx++) {
    for ($cIdx = 0; $cIdx -le 9; $cIdx++) {
        $cellVal = $tailLag1Mat[$rIdx, $cIdx]
        $l1RowSum[$rIdx] += $cellVal
        $l1ColSum[$cIdx] += $cellVal
        $l1Total += $cellVal
    }
}
$l1ChiSq = 0.0
for ($rIdx = 0; $rIdx -le 9; $rIdx++) {
    for ($cIdx = 0; $cIdx -le 9; $cIdx++) {
        $expCell = ($l1RowSum[$rIdx] * $l1ColSum[$cIdx]) / $l1Total
        $obsCell = $tailLag1Mat[$rIdx, $cIdx]
        $dCell = $obsCell - $expCell
        $l1ChiSq += ($dCell * $dCell) / $expCell
    }
}
# 3. Lag-6 tail transition 10x10 independence chi-square (df=81)
$l6Total = 0.0
$l6RowSum = New-Object 'double[]' 10
$l6ColSum = New-Object 'double[]' 10
for ($rIdx = 0; $rIdx -le 9; $rIdx++) {
    for ($cIdx = 0; $cIdx -le 9; $cIdx++) {
        $cellVal = $tailLag6Mat[$rIdx, $cIdx]
        $l6RowSum[$rIdx] += $cellVal
        $l6ColSum[$cIdx] += $cellVal
        $l6Total += $cellVal
    }
}
$l6ChiSq = 0.0
for ($rIdx = 0; $rIdx -le 9; $rIdx++) {
    for ($cIdx = 0; $cIdx -le 9; $cIdx++) {
        $expCell = ($l6RowSum[$rIdx] * $l6ColSum[$cIdx]) / $l6Total
        $obsCell = $tailLag6Mat[$rIdx, $cIdx]
        $dCell = $obsCell - $expCell
        $l6ChiSq += ($dCell * $dCell) / $expCell
    }
}
# Wilson-Hilferty approx for Chi-Square p-value
function Get-ChiSqPValue([double]$chiVal, [int]$dfVal) {
    if ($chiVal -le 0.0 -or $dfVal -le 0) { return 1.0 }
    $k = [double]$dfVal
    $zApprox = ([Math]::Pow($chiVal / $k, 1.0 / 3.0) - (1.0 - 2.0 / (9.0 * $k))) / [Math]::Sqrt(2.0 / (9.0 * $k))
    $pUpper = 0.5 * (Get-Erfc ($zApprox / [Math]::Sqrt(2.0)))
    return (Get-Clamp $pUpper 0.0 1.0)
}
$pTailUnif = Get-ChiSqPValue $tailChiSq 9
$pL1Trans  = Get-ChiSqPValue $l1ChiSq 81
$pL6Trans  = Get-ChiSqPValue $l6ChiSq 81
Write-Host ("Diagnostics (N={0}): TailUnif chi2={1:F2} (df=9, p={2:F4}) | TailLag1 chi2={3:F2} (df=81, p={4:F4}) | TailLag6 chi2={5:F2} (df=81, p={6:F4})" -f `
    $totalDraws, $tailChiSq, $pTailUnif, $l1ChiSq, $pL1Trans, $l6ChiSq, $pL6Trans)

# --- Dynamically Forecast Next Week 6 Draws After Latest Real Draw ---
$dowNamesDyn = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$latestDrawDt = [datetime]::ParseExact($allDraws[$totalDraws - 1].date, "yyyy-MM-dd", $null)
$nextWeekSpec = @()
$probeDt = $latestDrawDt.AddDays(1)
while ($nextWeekSpec.Count -lt 6) {
    if ($probeDt.DayOfWeek -ne [DayOfWeek]::Sunday) {
        $wNum = if ($probeDt.Day -le 7) { 1 } elseif ($probeDt.Day -le 14) { 2 } elseif ($probeDt.Day -le 21) { 3 } else { 4 }
        $nextWeekSpec += @{
            date      = $probeDt.ToString("yyyy-MM-dd")
            weekday   = $dowNamesDyn[[int]$probeDt.DayOfWeek]
            weekLabel = "W$wNum"
        }
    }
    $probeDt = $probeDt.AddDays(1)
}

# Maintain a rolling 5-draw structural window (starts with last 5 real draws; rolls forward with expected draw stats)
$windowQueue = New-Object System.Collections.ArrayList
for ($idxPast = $totalDraws - 5; $idxPast -lt $totalDraws; $idxPast++) {
    $dPast = $allDraws[$idxPast]
    $zArr = New-Object 'double[]' 4
    $oddC = 0.0
    $evenC = 0.0
    $sumC = 0.0
    foreach ($vNum in $dPast.nums) {
        $vInt = [int]$vNum
        $zArr[(Get-ZoneIndex $vInt)] += 1.0
        if (($vInt % 2) -eq 1) { $oddC += 1.0 } else { $evenC += 1.0 }
        $sumC += $vInt
    }
    [void]$windowQueue.Add(@{ zones = $zArr; odd = $oddC; even = $evenC; sumVal = $sumC })
}

# Initial lag-1 tail distribution is real draw totalDraws - 1 (2026-12-31)
$curLag1TailDist = Get-TailDistFromNums $allDraws[$totalDraws - 1].nums
$nextWeekResults = @()

for ($stepIdx = 0; $stepIdx -lt 6; $stepIdx++) {
    $spec = $nextWeekSpec[$stepIdx]

    # Lag-6 is ALWAYS a real historical draw from 6 draws prior (2026-12-25..2026-12-31)
    $lag6DrawIdx = $totalDraws - 6 + $stepIdx
    $lag6RealDraw = $allDraws[$lag6DrawIdx]
    $curLag6TailDist = Get-TailDistFromNums $lag6RealDraw.nums

    # Aggregate rolling 5-draw window
    $recZone = New-Object 'double[]' 4
    $recOdd  = 0.0
    $recEven = 0.0
    $recSumTotal = 0.0
    for ($wIdx = 0; $wIdx -lt 5; $wIdx++) {
        $wItem = $windowQueue[$wIdx]
        for ($zI = 0; $zI -lt 4; $zI++) {
            $recZone[$zI] += $wItem.zones[$zI]
        }
        $recOdd += $wItem.odd
        $recEven += $wItem.even
        $recSumTotal += $wItem.sumVal
    }
    $recSumAvg = $recSumTotal / 5.0

    # Project 39-ball probabilities
    $predRes = Invoke-ProjectProbs39 $curLag1TailDist $curLag6TailDist $recZone $recOdd $recEven $recSumAvg
    $rawProbs = $predRes.probs39

    # Round probs39 to 6 decimal places and ensure exact sum = 1.0
    $roundedProbs = New-Object 'double[]' 39
    $sumRounded = 0.0
    $maxIdx = 0
    $maxVal = -1.0
    for ($idx39 = 0; $idx39 -lt 39; $idx39++) {
        $rv = [Math]::Round($rawProbs[$idx39], 6)
        $roundedProbs[$idx39] = $rv
        $sumRounded += $rv
        if ($rv -gt $maxVal) {
            $maxVal = $rv
            $maxIdx = $idx39
        }
    }
    $diffSum = [Math]::Round(1.0 - $sumRounded, 6)
    $roundedProbs[$maxIdx] = [Math]::Round($roundedProbs[$maxIdx] + $diffSum, 6)

    $topInfo = Get-Top5FromProbs $roundedProbs

    # Build concise, data-backed rationale sentence
    $tailItems = @()
    for ($tIdx = 0; $tIdx -le 9; $tIdx++) {
        $tailItems += [PSCustomObject]@{ tail = $tIdx; mult = $predRes.tailRelMult[$tIdx] }
    }
    $top2Tails = $tailItems | Sort-Object mult -Descending | Select-Object -First 2
    $bestZoneIdx = 0
    $bestZoneW = -1.0
    for ($zI = 0; $zI -lt 4; $zI++) {
        if ($predRes.zoneWeight[$zI] -gt $bestZoneW) {
            $bestZoneW = $predRes.zoneWeight[$zI]
            $bestZoneIdx = $zI
        }
    }
    $parityTilt = if ($predRes.wOdd -ge $predRes.wEven) { "奇數回補" } else { "偶數回補" }
    $sumTilt = if ($predRes.sumZ -gt 0.35) { "和值偏高微向小號回歸" } elseif ($predRes.sumZ -lt -0.35) { "和值偏低微向大號回歸" } else { "和值近均線" }
    $rationaleText = "承接上週同期($($lag6RealDraw.date))與尾數轉移，主推 $($top2Tails[0].tail)/$($top2Tails[1].tail) 尾共振，輔以 $($ZONE_NAMES[$bestZoneIdx]) 區間回補、$parityTilt 與$sumTilt。"

    $nextWeekResults += [PSCustomObject]@{
        date      = $spec.date
        weekday   = $spec.weekday
        weekLabel = $spec.weekLabel
        probs39   = @($roundedProbs)
        top5      = @($topInfo.top5)
        top5Probs = @($topInfo.top5Probs)
        rationale = $rationaleText
    }

    # Roll forward expected structural state for stepIdx + 1 (Chapman-Kolmogorov expected propagation)
    $nextLag1Tail = New-Object 'double[]' 10
    $nextZones    = New-Object 'double[]' 4
    $nextOdd      = 0.0
    $nextEven     = 0.0
    $nextSum      = 0.0
    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $pBall = $rawProbs[$ballNum - 1]
        $expBalls = 5.0 * $pBall
        $nextLag1Tail[$ballNum % 10] += $pBall
        $nextZones[(Get-ZoneIndex $ballNum)] += $expBalls
        if (($ballNum % 2) -eq 1) { $nextOdd += $expBalls } else { $nextEven += $expBalls }
        $nextSum += $expBalls * [double]$ballNum
    }
    $curLag1TailDist = $nextLag1Tail
    $windowQueue.RemoveAt(0)
    [void]$windowQueue.Add(@{ zones = $nextZones; odd = $nextOdd; even = $nextEven; sumVal = $nextSum })
}

# --- Build Final Output Object ---
$outputObj = [PSCustomObject]@{
    agentId     = "agent3"
    agentName   = "尾數共振與區間結構專家"
    methodology = "結合 0–9 尾數 Lag-1/Lag-6 轉移、四大區間均衡回歸與奇偶權重投影"
    blind2026   = [PSCustomObject]@{
        draws          = $blindDraws
        avgHits        = [Math]::Round($blindAvgHits, 4)
        zScore         = [Math]::Round($blindZ, 4)
        pValue         = [Math]::Round($blindP, 4)
        hits2          = $blindHits2
        hits3          = $blindHits3
        hits4          = $blindHits4
        hits5          = $blindHits5
        totalPrize     = [int64]$blindTotalPrize
        cost           = [int64]$blindCost
        roiPct         = [Math]::Round($blindRoiPct, 2)
        avgTrueProbPct = [Math]::Round($blindAvgTrueProbPct, 4)
    }
    nextWeek    = $nextWeekResults
}

# Ensure output directory exists
$outDir = Split-Path -Path $OutPath -Parent
if ($outDir -and -not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

$jsonOutput = $outputObj | ConvertTo-Json -Depth 10
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fullOutPath = [System.IO.Path]::GetFullPath((Join-Path (Get-Location) $OutPath))
[System.IO.File]::WriteAllText($fullOutPath, $jsonOutput, $utf8NoBom)

Write-Host "[Agent 3] Successfully wrote UTF-8 (No BOM) JSON to $fullOutPath"
