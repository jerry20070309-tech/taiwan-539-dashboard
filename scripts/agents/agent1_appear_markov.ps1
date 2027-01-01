param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutJsonPath = "data/agent_results/agent1.json"
)

$ErrorActionPreference = "Stop"

# ==============================================================================
# Agent 1: Appear-Order & Higher-Order Markov Chain Expert
# Strict Walk-Forward Out-of-Sample Blind Test (2026, 316 draws)
# + Chapman-Kolmogorov Multi-Step Forecast for Next 6 Draws (2027-01-01..01-07)
# ==============================================================================

# --- Statistical Helpers (Native PowerShell 5.1, Zero External Dependencies) ---
function Get-LogGamma([double]$valZ) {
    $coeffs = @(
        76.18009172947146, -86.50532032941677, 24.01409824083091,
        -1.231739572450155, 0.001208650973866179, -0.000005395239384953
    )
    $xVal = $valZ
    $yVal = $valZ
    $tmpVal = $xVal + 5.5
    $tmpVal -= ($xVal + 0.5) * [Math]::Log($tmpVal)
    $serVal = 1.000000000190015
    for ($ci = 0; $ci -lt 6; $ci++) {
        $yVal += 1.0
        $serVal += $coeffs[$ci] / $yVal
    }
    return -$tmpVal + [Math]::Log(2.5066282746310005 * $serVal / $xVal)
}

function Get-GammaQ([double]$shapeA, [double]$argX) {
    if ($argX -le 0.0) { return 1.0 }
    $glnVal = Get-LogGamma $shapeA
    if ($argX -lt ($shapeA + 1.0)) {
        $apVal = $shapeA
        $sumVal = 1.0 / $shapeA
        $delVal = $sumVal
        for ($iter = 1; $iter -le 300; $iter++) {
            $apVal += 1.0
            $delVal *= $argX / $apVal
            $sumVal += $delVal
            if ([Math]::Abs($delVal) -lt ([Math]::Abs($sumVal) * 1e-12)) { break }
        }
        $pVal = $sumVal * [Math]::Exp(-$argX + $shapeA * [Math]::Log($argX) - $glnVal)
        $qVal = 1.0 - $pVal
        if ($qVal -lt 0.0) { return 0.0 }
        if ($qVal -gt 1.0) { return 1.0 }
        return $qVal
    } else {
        $bVal = $argX + 1.0 - $shapeA
        $cVal = 1e30
        $dVal = 1.0 / $bVal
        $hVal = $dVal
        for ($iter = 1; $iter -le 300; $iter++) {
            $anVal = -$iter * ($iter - $shapeA)
            $bVal += 2.0
            $dVal = $anVal * $dVal + $bVal
            if ([Math]::Abs($dVal) -lt 1e-30) { $dVal = 1e-30 }
            $cVal = $bVal + $anVal / $cVal
            if ([Math]::Abs($cVal) -lt 1e-30) { $cVal = 1e-30 }
            $dVal = 1.0 / $dVal
            $delVal = $dVal * $cVal
            $hVal *= $delVal
            if ([Math]::Abs($delVal - 1.0) -lt 1e-12) { break }
        }
        $qVal = [Math]::Exp(-$argX + $shapeA * [Math]::Log($argX) - $glnVal) * $hVal
        if ($qVal -lt 0.0) { return 0.0 }
        if ($qVal -gt 1.0) { return 1.0 }
        return $qVal
    }
}

function Get-ChiSquarePValue([double]$chiSq, [int]$degFreedom) {
    if ($chiSq -le 0.0) { return 1.0 }
    return Get-GammaQ ($degFreedom / 2.0) ($chiSq / 2.0)
}

function Get-Erfc([double]$argX) {
    $absZ = [Math]::Abs($argX)
    $tVal = 1.0 / (1.0 + 0.3275911 * $absZ)
    $polyVal = $tVal * (0.254829592 + $tVal * (-0.284496736 + $tVal * (1.421413741 + $tVal * (-1.453152027 + $tVal * 1.061405429))))
    $resVal = $polyVal * [Math]::Exp(-$absZ * $absZ)
    if ($argX -lt 0) { return 2.0 - $resVal } else { return $resVal }
}

function Get-NormalTwoSidedP([double]$zVal) {
    return Get-Erfc ([Math]::Abs($zVal) / [Math]::Sqrt(2.0))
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

# Normalize 1-indexed array [1..39] to sum = 1.0, return 0-indexed [0..38] rounded to 6 decimals with exact sum 1.0
function Convert-ToExactProbs39([double[]]$rawArr1To39) {
    $sumRaw = 0.0
    for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
        $vItem = $rawArr1To39[$ballNum]
        if ([double]::IsNaN($vItem) -or [double]::IsInfinity($vItem) -or $vItem -lt 0.0) {
            throw "Invalid probability value detected at ball $ballNum"
        }
        $sumRaw += $vItem
    }
    if ($sumRaw -le 0.0) {
        throw "Sum of probabilities is non-positive."
    }

    $rounded = New-Object 'double[]' 39
    $sumRounded = 0.0
    $maxIdx = 0
    $maxVal = -1.0
    for ($idx0 = 0; $idx0 -lt 39; $idx0++) {
        $probVal = $rawArr1To39[$idx0 + 1] / $sumRaw
        $rVal = [Math]::Round($probVal, 6)
        $rounded[$idx0] = $rVal
        $sumRounded += $rVal
        if ($rVal -gt $maxVal) {
            $maxVal = $rVal
            $maxIdx = $idx0
        }
    }
    $diffVal = [Math]::Round(1.0 - $sumRounded, 6)
    $rounded[$maxIdx] = [Math]::Round($rounded[$maxIdx] + $diffVal, 6)
    return ,$rounded
}

function Get-Top5Ascending([double[]]$probs0To38) {
    $pairs = New-Object 'System.Collections.Generic.List[object]'
    for ($idx0 = 0; $idx0 -lt 39; $idx0++) {
        $pairs.Add([PSCustomObject]@{
            Ball = $idx0 + 1
            Prob = $probs0To38[$idx0]
        })
    }
    $topRanked = $pairs | Sort-Object -Property @{Expression = "Prob"; Descending = $true}, @{Expression = "Ball"; Descending = $false} | Select-Object -First 5
    $topAsc = $topRanked | Sort-Object -Property Ball
    $topBalls = New-Object 'int[]' 5
    $topPct = New-Object 'double[]' 5
    for ($slotIdx = 0; $slotIdx -lt 5; $slotIdx++) {
        $topBalls[$slotIdx] = [int]$topAsc[$slotIdx].Ball
        $topPct[$slotIdx] = [Math]::Round($topAsc[$slotIdx].Prob * 100.0, 2)
    }
    return [PSCustomObject]@{
        Balls = $topBalls
        ProbsPct = $topPct
    }
}

# --- Load & Validate Historical Data ---
if (-not (Test-Path $DataPath)) {
    throw "Data file not found: $DataPath"
}

$allDraws = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$totalDraws = $allDraws.Count
if ($totalDraws -lt 500) {
    throw "Insufficient historical draws: $totalDraws"
}

# Verify ascending period order (sort only if needed)
$isSorted = $true
for ($checkIdx = 1; $checkIdx -lt $totalDraws; $checkIdx++) {
    if ([long]$allDraws[$checkIdx].period -lt [long]$allDraws[$checkIdx - 1].period) {
        $isSorted = $false
        break
    }
}
if (-not $isSorted) {
    $allDraws = @($allDraws | Sort-Object period)
}

# Extract clean integer appearOrder matrix [drawIdx, posIdx(0..4)] and sorted nums sets
$appearMat = New-Object 'int[,]' $totalDraws, 5
$yearArr   = New-Object 'int[]' $totalDraws
for ($drawIdx = 0; $drawIdx -lt $totalDraws; $drawIdx++) {
    $rowObj = $allDraws[$drawIdx]
    $yearArr[$drawIdx] = [int]$rowObj.year
    $ao = $rowObj.appearOrder
    if (-not $ao -or $ao.Count -ne 5) {
        throw "Invalid appearOrder at index $drawIdx (period $($rowObj.period))"
    }
    for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
        $ballVal = [int]$ao[$posIdx]
        if ($ballVal -lt 1 -or $ballVal -gt 39) {
            throw "Ball out of range ($ballVal) at index $drawIdx"
        }
        $appearMat[$drawIdx, $posIdx] = $ballVal
    }
}

$firstDate = $allDraws[0].date
$lastDate  = $allDraws[$totalDraws - 1].date
Write-Host "Loaded $totalDraws draws ($firstDate to $lastDate)."

# --- Diagnostic Statistical Tests on Appear-Order & Multi-Order Markov Structure (Full History 2022-2026) ---
# Test A: 39 x 5 Appear-Order Position Independence Chi-Square (df = 152) + Bonferroni / BH-FDR
$posBallCounts = New-Object 'double[,]' 5, 40
$ballTotalCounts = New-Object 'double[]' 40
for ($drawIdx = 0; $drawIdx -lt $totalDraws; $drawIdx++) {
    for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
        $bVal = $appearMat[$drawIdx, $posIdx]
        $posBallCounts[$posIdx, $bVal] += 1.0
        $ballTotalCounts[$bVal] += 1.0
    }
}
$chiSqPos = 0.0
$cellZList = New-Object 'System.Collections.Generic.List[object]'
for ($ballNum = 1; $ballNum -le 39; $ballNum++) {
    $expCell = $ballTotalCounts[$ballNum] / 5.0
    for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
        $obsCell = $posBallCounts[$posIdx, $ballNum]
        if ($expCell -gt 0.0) {
            $diffCell = $obsCell - $expCell
            $chiSqPos += ($diffCell * $diffCell) / $expCell
        }
        # Binomial z-test against uniform position probability 1/5 given ball appears
        $nBall = $ballTotalCounts[$ballNum]
        $sdCell = [Math]::Sqrt($nBall * 0.2 * 0.8)
        $zCell = if ($sdCell -gt 0.0) { ($obsCell - $expCell) / $sdCell } else { 0.0 }
        $pCell = Get-NormalTwoSidedP $zCell
        $cellZList.Add([PSCustomObject]@{
            Ball = $ballNum
            Pos  = $posIdx + 1
            Obs  = [int]$obsCell
            Exp  = [Math]::Round($expCell, 2)
            Z    = $zCell
            P    = $pCell
        })
    }
}
$dfPos = 38 * 4 # 152
$pPosChiSq = Get-ChiSquarePValue $chiSqPos $dfPos
$mCells = $cellZList.Count # 195
$bonfThresh = 0.05 / $mCells
$sortedCells = $cellZList | Sort-Object -Property P
$rawSigCount = 0
$bonfSigCount = 0
$bhSigCount = 0
$minQVal = 1.0
$qVals = New-Object 'double[]' $mCells
for ($rankIdx = $mCells - 1; $rankIdx -ge 0; $rankIdx--) {
    $pCur = $sortedCells[$rankIdx].P
    $qCand = ($pCur * $mCells) / ($rankIdx + 1)
    if ($rankIdx -lt ($mCells - 1) -and $qCand -gt $qVals[$rankIdx + 1]) {
        $qCand = $qVals[$rankIdx + 1]
    }
    if ($qCand -gt 1.0) { $qCand = 1.0 }
    $qVals[$rankIdx] = $qCand
    if ($qCand -lt $minQVal) { $minQVal = $qCand }
}
for ($rankIdx = 0; $rankIdx -lt $mCells; $rankIdx++) {
    $pCur = $sortedCells[$rankIdx].P
    if ($pCur -lt 0.05) { $rawSigCount++ }
    if ($pCur -lt $bonfThresh) { $bonfSigCount++ }
    if ($qVals[$rankIdx] -lt 0.05) { $bhSigCount++ }
}

# Test B: Lag-1 / Lag-2 / Lag-3 Overall Overlap & Same-Position Exact Match
$THEO_OVERLAP_MEAN = 25.0 / 39.0
$THEO_OVERLAP_SD   = [Math]::Sqrt(5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0))
$THEO_SAMEPOS_P    = 1.0 / 39.0

$lagDiagnostics = @()
for ($lagStep = 1; $lagStep -le 3; $lagStep++) {
    $nPairs = $totalDraws - $lagStep
    $sumOverlap = 0.0
    $sumSamePos = 0.0
    for ($drawIdx = $lagStep; $drawIdx -lt $totalDraws; $drawIdx++) {
        $prevIdx = $drawIdx - $lagStep
        for ($posCurr = 0; $posCurr -lt 5; $posCurr++) {
            $bCurr = $appearMat[$drawIdx, $posCurr]
            $bPrevSame = $appearMat[$prevIdx, $posCurr]
            if ($bCurr -eq $bPrevSame) { $sumSamePos += 1.0 }
            for ($posPrev = 0; $posPrev -lt 5; $posPrev++) {
                $bPrevAny = $appearMat[$prevIdx, $posPrev]
                if ($bCurr -eq $bPrevAny) {
                    $sumOverlap += 1.0
                    break
                }
            }
        }
    }
    $meanOv = $sumOverlap / $nPairs
    $zOv = ($meanOv - $THEO_OVERLAP_MEAN) / ($THEO_OVERLAP_SD / [Math]::Sqrt($nPairs))
    $pOv = Get-NormalTwoSidedP $zOv

    $totalPosTrials = $nPairs * 5.0
    $rateSamePos = $sumSamePos / $totalPosTrials
    $sdSamePos = [Math]::Sqrt($THEO_SAMEPOS_P * (1.0 - $THEO_SAMEPOS_P) / $totalPosTrials)
    $zSamePos = ($rateSamePos - $THEO_SAMEPOS_P) / $sdSamePos
    $pSamePos = Get-NormalTwoSidedP $zSamePos

    $lagDiagnostics += [PSCustomObject]@{
        Lag = $lagStep
        Pairs = $nPairs
        MeanOverlap = [Math]::Round($meanOv, 4)
        OverlapZ = [Math]::Round($zOv, 4)
        OverlapP = [Math]::Round($pOv, 4)
        SamePosRatePct = [Math]::Round($rateSamePos * 100.0, 4)
        SamePosZ = [Math]::Round($zSamePos, 4)
        SamePosP = [Math]::Round($pSamePos, 4)
    }
}

Write-Host "=== Appear-Order Diagnostic Tests (Full 1,571 Draws) ==="
Write-Host ("39x5 Position Chi2 = {0:F2} (df={1}, p={2:F4}) | Raw p<0.05: {3}/195 | Bonf(<{4:F6}): {5} | BH-FDR(q<0.05): {6} (min q={7:F4})" -f $chiSqPos, $dfPos, $pPosChiSq, $rawSigCount, $bonfThresh, $bonfSigCount, $bhSigCount, $minQVal)
foreach ($diag in $lagDiagnostics) {
    Write-Host ("Lag-{0}: MeanOverlap={1:F4} (z={2:F4}, p={3:F4}) | SameAppearPos={4:F4}% (z={5:F4}, p={6:F4})" -f $diag.Lag, $diag.MeanOverlap, $diag.OverlapZ, $diag.OverlapP, $diag.SamePosRatePct, $diag.SamePosZ, $diag.SamePosP)
}

# ==============================================================================
# Core Appear-Order & Multi-Order Markov Chain Engine (Lag-1: 0.50, Lag-2: 0.30, Lag-3: 0.20)
# Strictly Causal State Object: Incremental Update Allowed ONLY AFTER Predicting Draw t
# ==============================================================================

$LAG_WEIGHTS = @(0.0, 0.50, 0.30, 0.20) # 1-indexed for Lag 1, 2, 3
$W_CROSS_MARKOV = 0.55
$W_POS_MARKOV   = 0.30
$W_WITHIN_CHAIN = 0.15

function New-MarkovState() {
    return [PSCustomObject]@{
        # crossCount[lag(1..3), prevBall(1..39), currBall(1..39)]
        CrossCount = New-Object 'double[,,]' 4, 40, 40
        CrossDenom = New-Object 'double[,]' 4, 40
        # posCount[lag(1..3), pos(0..4), prevBall(1..39), currBall(1..39)]
        PosCount   = New-Object 'double[,,,]' 4, 5, 40, 40
        PosDenom   = New-Object 'double[,,]' 4, 5, 40
        # withinCount[prevBall(1..39), nextBall(1..39)] for appearOrder[p] -> appearOrder[p+1]
        WithinCount = New-Object 'double[,]' 40, 40
        WithinDenom = New-Object 'double[]' 40
        TrainedDraws = 0
    }
}

function Add-DrawToMarkovState($stateObj, [int]$drawIdx, [int]$minHistIdx) {
    # Within-draw appearOrder sequential transitions (pos 0->1, 1->2, 2->3, 3->4)
    for ($posIdx = 0; $posIdx -lt 4; $posIdx++) {
        $uBall = $appearMat[$drawIdx, $posIdx]
        $vBall = $appearMat[$drawIdx, ($posIdx + 1)]
        $curW = $stateObj.WithinCount[$uBall, $vBall]
        $stateObj.WithinCount[$uBall, $vBall] = $curW + 1.0
        $stateObj.WithinDenom[$uBall] += 1.0
    }

    # Cross-draw Lag-1, Lag-2, Lag-3 transitions (strictly within [minHistIdx .. drawIdx])
    for ($lagStep = 1; $lagStep -le 3; $lagStep++) {
        $prevIdx = $drawIdx - $lagStep
        if ($prevIdx -ge $minHistIdx) {
            for ($posPrev = 0; $posPrev -lt 5; $posPrev++) {
                $uBall = $appearMat[$prevIdx, $posPrev]
                # Same appear-order position transition
                $vSame = $appearMat[$drawIdx, $posPrev]
                $curPosC = $stateObj.PosCount[$lagStep, $posPrev, $uBall, $vSame]
                $stateObj.PosCount[$lagStep, $posPrev, $uBall, $vSame] = $curPosC + 1.0
                $curPosD = $stateObj.PosDenom[$lagStep, $posPrev, $uBall]
                $stateObj.PosDenom[$lagStep, $posPrev, $uBall] = $curPosD + 1.0

                # Cross-ball transition (each previous ball transitions to each of the 5 current balls)
                for ($posCurr = 0; $posCurr -lt 5; $posCurr++) {
                    $vBall = $appearMat[$drawIdx, $posCurr]
                    $curCrossC = $stateObj.CrossCount[$lagStep, $uBall, $vBall]
                    $stateObj.CrossCount[$lagStep, $uBall, $vBall] = $curCrossC + 1.0
                    $curCrossD = $stateObj.CrossDenom[$lagStep, $uBall]
                    $stateObj.CrossDenom[$lagStep, $uBall] = $curCrossD + 1.0
                }
            }
        }
    }
    $stateObj.TrainedDraws += 1
}

function Predict-NextProbsFromHistory($stateObj, [int]$targetIdx, [double]$alphaCross, [double]$alphaPos, [double]$alphaWithin) {
    # Uses ONLY appearMat[targetIdx - 1], [targetIdx - 2], [targetIdx - 3]
    $pCross  = New-Object 'double[]' 40
    $pPosAll = New-Object 'double[]' 40
    $qPos1   = New-Object 'double[]' 40

    for ($lagStep = 1; $lagStep -le 3; $lagStep++) {
        $wLag = $LAG_WEIGHTS[$lagStep]
        $prevIdx = $targetIdx - $lagStep

        # 1) Cross-draw multi-order ball transition (average over 5 previous appearOrder balls)
        for ($posPrev = 0; $posPrev -lt 5; $posPrev++) {
            $uBall = $appearMat[$prevIdx, $posPrev]
            $denomCross = $stateObj.CrossDenom[$lagStep, $uBall] + 39.0 * $alphaCross
            for ($vBall = 1; $vBall -le 39; $vBall++) {
                $cntCross = $stateObj.CrossCount[$lagStep, $uBall, $vBall]
                $probCond = ($cntCross + $alphaCross) / $denomCross
                $pCross[$vBall] += ($wLag * 0.2) * $probCond
            }

            # 2) Same appear-order position transition (posPrev -> posPrev)
            $denomPos = $stateObj.PosDenom[$lagStep, $posPrev, $uBall] + 39.0 * $alphaPos
            for ($vBall = 1; $vBall -le 39; $vBall++) {
                $cntPos = $stateObj.PosCount[$lagStep, $posPrev, $uBall, $vBall]
                $probPos = ($cntPos + $alphaPos) / $denomPos
                $pPosAll[$vBall] += ($wLag * 0.2) * $probPos
                if ($posPrev -eq 0) {
                    $qPos1[$vBall] += $wLag * $probPos
                }
            }
        }
    }

    # 3) Within-draw appear-order chain propagation (Ball 1 -> Ball 2 -> ... -> Ball 5)
    $pChain = New-Object 'double[]' 40
    $qCurr = New-Object 'double[]' 40
    for ($vBall = 1; $vBall -le 39; $vBall++) {
        $qCurr[$vBall] = $qPos1[$vBall]
        $pChain[$vBall] += 0.2 * $qCurr[$vBall]
    }
    for ($stepPos = 1; $stepPos -lt 5; $stepPos++) {
        $qNext = New-Object 'double[]' 40
        for ($uBall = 1; $uBall -le 39; $uBall++) {
            $qU = $qCurr[$uBall]
            if ($qU -le 0.0) { continue }
            $denomW = $stateObj.WithinDenom[$uBall] + 38.0 * $alphaWithin
            for ($vBall = 1; $vBall -le 39; $vBall++) {
                if ($vBall -eq $uBall) { continue }
                $cntW = $stateObj.WithinCount[$uBall, $vBall]
                $qNext[$vBall] += $qU * (($cntW + $alphaWithin) / $denomW)
            }
        }
        for ($vBall = 1; $vBall -le 39; $vBall++) {
            $qCurr[$vBall] = $qNext[$vBall]
            $pChain[$vBall] += 0.2 * $qCurr[$vBall]
        }
    }

    # Combine components
    $combined = New-Object 'double[]' 40
    for ($vBall = 1; $vBall -le 39; $vBall++) {
        $combined[$vBall] = ($W_CROSS_MARKOV * $pCross[$vBall]) + ($W_POS_MARKOV * $pPosAll[$vBall]) + ($W_WITHIN_CHAIN * $pChain[$vBall])
    }
    return ,(Convert-ToExactProbs39 $combined)
}

# ==============================================================================
# Step 1: Pre-2026 Hyperparameter Calibration ONLY on 2025 Validation Set
# (Zero 2026 Data Touched During Selection!)
# ==============================================================================
$idx2025Start = -1
$idx2026Start = -1
for ($drawIdx = 0; $drawIdx -lt $totalDraws; $drawIdx++) {
    if ($yearArr[$drawIdx] -eq 2025 -and $idx2025Start -lt 0) { $idx2025Start = $drawIdx }
    if ($yearArr[$drawIdx] -eq 2026 -and $idx2026Start -lt 0) { $idx2026Start = $drawIdx }
}
if ($idx2025Start -lt 100 -or $idx2026Start -lt 400) {
    throw "Unexpected year boundaries: idx2025Start=$idx2025Start, idx2026Start=$idx2026Start"
}

$alphaCandidates = @(
    [PSCustomObject]@{ Name = "Sharp(a=1.0)";    ACross = 1.0;  APos = 0.5;  AWithin = 0.5 },
    [PSCustomObject]@{ Name = "Moderate(a=2.0)"; ACross = 2.0;  APos = 1.0;  AWithin = 1.0 },
    [PSCustomObject]@{ Name = "Smooth(a=5.0)";   ACross = 5.0;  APos = 2.0;  AWithin = 2.0 },
    [PSCustomObject]@{ Name = "Heavy(a=10.0)";   ACross = 10.0; APos = 4.0;  AWithin = 4.0 }
)

Write-Host ""
Write-Host "=== Step 1: Pre-2026 Calibration on 2025 Validation Set (Expanding Walk-Forward 2022..t-1) ==="
$bestCand = $null
$bestValLogLik = -1e18

foreach ($cand in $alphaCandidates) {
    $valState = New-MarkovState
    for ($drawIdx = 0; $drawIdx -lt $idx2025Start; $drawIdx++) {
        Add-DrawToMarkovState $valState $drawIdx 0
    }
    $valDraws = 0
    $valHits = 0
    $valLogLik = 0.0
    for ($drawIdx = $idx2025Start; $drawIdx -lt $idx2026Start; $drawIdx++) {
        $probs39 = Predict-NextProbsFromHistory $valState $drawIdx $cand.ACross $cand.APos $cand.AWithin
        $topObj = Get-Top5Ascending $probs39
        $topSet = $topObj.Balls
        $drawHit = 0
        for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
            $trueBall = $appearMat[$drawIdx, $posIdx]
            $pTrue = $probs39[$trueBall - 1]
            $valLogLik += [Math]::Log($pTrue)
            if ($topSet -contains $trueBall) { $drawHit++ }
        }
        $valHits += $drawHit
        $valDraws++
        # Strictly causal update AFTER predicting drawIdx
        Add-DrawToMarkovState $valState $drawIdx 0
    }
    $valAvgHits = $valHits / [double]$valDraws
    $valAvgLL = $valLogLik / ([double]$valDraws * 5.0)
    Write-Host ("  {0,-16} | 2025 Val Draws={1} | AvgHits={2:F4} | AvgTrueLogProb={3:F6}" -f $cand.Name, $valDraws, $valAvgHits, $valAvgLL)
    if ($valLogLik -gt $bestValLogLik) {
        $bestValLogLik = $valLogLik
        $bestCand = $cand
    }
}

Write-Host ("Selected Laplace Smoothing via 2025 Val (Log-Likelihood): {0} (aCross={1}, aPos={2}, aWithin={3})" -f $bestCand.Name, $bestCand.ACross, $bestCand.APos, $bestCand.AWithin)

# ==============================================================================
# Step 2: STRICT 2026 Out-of-Sample Blind Test (316 Draws)
# Expanding Walk-Forward: For each draw t in 2026, predict using ONLY draws < t
# ==============================================================================
Write-Host ""
Write-Host "=== Step 2: Strict 2026 Out-of-Sample Blind Test (316 Draws) ==="

$blindState = New-MarkovState
for ($drawIdx = 0; $drawIdx -lt $idx2026Start; $drawIdx++) {
    Add-DrawToMarkovState $blindState $drawIdx 0
}

$blindDraws = 0
$blindTotalHits = 0
$hits2 = 0
$hits3 = 0
$hits4 = 0
$hits5 = 0
$totalPrize = 0L
$sumTrueProb = 0.0

for ($drawIdx = $idx2026Start; $drawIdx -lt $totalDraws; $drawIdx++) {
    if ($yearArr[$drawIdx] -eq 2026) {
        $probs39 = Predict-NextProbsFromHistory $blindState $drawIdx $bestCand.ACross $bestCand.APos $bestCand.AWithin
        $topObj = Get-Top5Ascending $probs39
        $topBalls = $topObj.Balls

        $hitCnt = 0
        $drawTrueProbSum = 0.0
        for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
            $trueBall = $appearMat[$drawIdx, $posIdx]
            $drawTrueProbSum += $probs39[$trueBall - 1]
            if ($topBalls -contains $trueBall) { $hitCnt++ }
        }

        $blindDraws++
        $blindTotalHits += $hitCnt
        $sumTrueProb += ($drawTrueProbSum / 5.0)

        switch ($hitCnt) {
            2 { $hits2++ }
            3 { $hits3++ }
            4 { $hits4++ }
            5 { $hits5++ }
        }
        $totalPrize += (Get-Prize $hitCnt)
    }

    # Causal update AFTER scoring drawIdx (never uses future draws; includes 2027+ draws for production forecast)
    Add-DrawToMarkovState $blindState $drawIdx 0
}

$avgHits = $blindTotalHits / [double]$blindDraws
$zScore = ($avgHits - $THEO_OVERLAP_MEAN) / ($THEO_OVERLAP_SD / [Math]::Sqrt($blindDraws))
$pValue = Get-NormalTwoSidedP $zScore
$totalCost = [long]($blindDraws * 50)
$roiPct = (([double]$totalPrize - [double]$totalCost) / [double]$totalCost) * 100.0
$avgTrueProbPct = ($sumTrueProb / [double]$blindDraws) * 100.0

Write-Host ("2026 Blind Draws : {0}" -f $blindDraws)
Write-Host ("Avg Hits         : {0:F4} (Theo: {1:F4})" -f $avgHits, $THEO_OVERLAP_MEAN)
Write-Host ("Z-Score / p-Val  : z = {0:F4}, p = {1:F4}" -f $zScore, $pValue)
Write-Host ("Stars (2/3/4/5)  : {0} / {1} / {2} / {3}" -f $hits2, $hits3, $hits4, $hits5)
Write-Host ("Total Prize/Cost : NT`${0} / NT`${1} (ROI: {2:F2}%)" -f $totalPrize, $totalCost, $roiPct)
Write-Host ("Avg True Prob    : {0:F4}% (Uniform Baseline: 2.5641%)" -f $avgTrueProbPct)

# Note: $blindState now contains ALL 1,571 draws up to and including 2026-12-31!

# ==============================================================================
# Step 3: Next-Week 6-Draw Multi-Step Chapman-Kolmogorov Markov Forecast
# Dates: 2027-01-01 (Fri), 01-02 (Sat), 01-04 (Mon), 01-05 (Tue), 01-06 (Wed), 01-07 (Thu)
# ==============================================================================
Write-Host ""
Write-Host "=== Step 3: Next-Week 6-Draw Multi-Step Markov Forecast (2027-01-01 to 2027-01-07) ==="

# Precompute transition probability matrices from full 1,571-draw $blindState
$transCross  = New-Object 'double[,,]' 4, 40, 40
$transPos    = New-Object 'double[,,,]' 4, 5, 40, 40
$transWithin = New-Object 'double[,]' 40, 40

for ($lagStep = 1; $lagStep -le 3; $lagStep++) {
    for ($uBall = 1; $uBall -le 39; $uBall++) {
        $denomCross = $blindState.CrossDenom[$lagStep, $uBall] + 39.0 * $bestCand.ACross
        for ($vBall = 1; $vBall -le 39; $vBall++) {
            $cntCross = $blindState.CrossCount[$lagStep, $uBall, $vBall]
            $transCross[$lagStep, $uBall, $vBall] = ($cntCross + $bestCand.ACross) / $denomCross
        }
        for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
            $denomPos = $blindState.PosDenom[$lagStep, $posIdx, $uBall] + 39.0 * $bestCand.APos
            for ($vBall = 1; $vBall -le 39; $vBall++) {
                $cntPos = $blindState.PosCount[$lagStep, $posIdx, $uBall, $vBall]
                $transPos[$lagStep, $posIdx, $uBall, $vBall] = ($cntPos + $bestCand.APos) / $denomPos
            }
        }
    }
}
for ($uBall = 1; $uBall -le 39; $uBall++) {
    $denomW = $blindState.WithinDenom[$uBall] + 38.0 * $bestCand.AWithin
    for ($vBall = 1; $vBall -le 39; $vBall++) {
        if ($vBall -eq $uBall) {
            $transWithin[$uBall, $vBall] = 0.0
        } else {
            $cntW = $blindState.WithinCount[$uBall, $vBall]
            $transWithin[$uBall, $vBall] = ($cntW + $bestCand.AWithin) / $denomW
        }
    }
}

# Initialize state distribution history buffer for slots:
# Index 0 = T-2 (2026-12-29), Index 1 = T-1 (2026-12-30), Index 2 = T (2026-12-31), Index 3..8 = Forecast Day 1..6
$bufLen = 9
$overallDistBuf = New-Object 'object[]' $bufLen
$posDistBuf     = New-Object 'object[]' $bufLen

for ($histOffset = 0; $histOffset -lt 3; $histOffset++) {
    $srcDrawIdx = $totalDraws - 3 + $histOffset
    $ovArr = New-Object 'double[]' 40
    $posArrs = New-Object 'object[]' 5
    for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
        $oneHot = New-Object 'double[]' 40
        $bVal = $appearMat[$srcDrawIdx, $posIdx]
        $oneHot[$bVal] = 1.0
        $ovArr[$bVal] += 0.2
        $posArrs[$posIdx] = $oneHot
    }
    $overallDistBuf[$histOffset] = $ovArr
    $posDistBuf[$histOffset] = $posArrs
}

$dowNamesDyn = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$latestDrawDt = [datetime]::ParseExact($allDraws[$totalDraws - 1].date, "yyyy-MM-dd", $null)
$nextSchedule = @()
$probeDt = $latestDrawDt.AddDays(1)
$stepNum = 1
while ($nextSchedule.Count -lt 6) {
    if ($probeDt.DayOfWeek -ne [DayOfWeek]::Sunday) {
        $wNum = if ($probeDt.Day -le 7) { 1 } elseif ($probeDt.Day -le 14) { 2 } elseif ($probeDt.Day -le 21) { 3 } else { 4 }
        $nextSchedule += [PSCustomObject]@{
            Date      = $probeDt.ToString("yyyy-MM-dd")
            Weekday   = $dowNamesDyn[[int]$probeDt.DayOfWeek]
            WeekLabel = "W$wNum"
            Step      = $stepNum
        }
        $stepNum++
    }
    $probeDt = $probeDt.AddDays(1)
}

$last1Str = (($appearMat[($totalDraws - 1), 0]), ($appearMat[($totalDraws - 1), 1]), ($appearMat[($totalDraws - 1), 2]), ($appearMat[($totalDraws - 1), 3]), ($appearMat[($totalDraws - 1), 4])) -join ","
$last2Str = (($appearMat[($totalDraws - 2), 0]), ($appearMat[($totalDraws - 2), 1]), ($appearMat[($totalDraws - 2), 2]), ($appearMat[($totalDraws - 2), 3]), ($appearMat[($totalDraws - 2), 4])) -join ","
$last3Str = (($appearMat[($totalDraws - 3), 0]), ($appearMat[($totalDraws - 3), 1]), ($appearMat[($totalDraws - 3), 2]), ($appearMat[($totalDraws - 3), 3]), ($appearMat[($totalDraws - 3), 4])) -join ","

$nextWeekOut = New-Object 'System.Collections.Generic.List[object]'

foreach ($sched in $nextSchedule) {
    $bufIdx = 2 + $sched.Step # 3..8

    $pCross  = New-Object 'double[]' 40
    $pPosAll = New-Object 'double[]' 40
    $nextPosPure = New-Object 'object[]' 5
    for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
        $nextPosPure[$posIdx] = New-Object 'double[]' 40
    }

    # Chapman-Kolmogorov multi-order propagation over Lag-1 (0.50), Lag-2 (0.30), Lag-3 (0.20)
    for ($lagStep = 1; $lagStep -le 3; $lagStep++) {
        $wLag = $LAG_WEIGHTS[$lagStep]
        $prevBufIdx = $bufIdx - $lagStep
        $prevOv = $overallDistBuf[$prevBufIdx]
        $prevPosSet = $posDistBuf[$prevBufIdx]

        # Cross-ball transition
        for ($uBall = 1; $uBall -le 39; $uBall++) {
            $piU = $prevOv[$uBall]
            if ($piU -le 0.0) { continue }
            for ($vBall = 1; $vBall -le 39; $vBall++) {
                $tVal = $transCross[$lagStep, $uBall, $vBall]
                $pCross[$vBall] += ($wLag * $piU) * $tVal
            }
        }

        # Position-specific appearOrder transition
        for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
            $prevPosVec = $prevPosSet[$posIdx]
            $currPosVec = $nextPosPure[$posIdx]
            for ($uBall = 1; $uBall -le 39; $uBall++) {
                $piPosU = $prevPosVec[$uBall]
                if ($piPosU -le 0.0) { continue }
                for ($vBall = 1; $vBall -le 39; $vBall++) {
                    $tPosVal = $transPos[$lagStep, $posIdx, $uBall, $vBall]
                    $deltaP = ($wLag * $piPosU) * $tPosVal
                    $currPosVec[$vBall] += $deltaP
                    $pPosAll[$vBall] += 0.2 * $deltaP
                }
            }
        }
    }

    # Within-draw appearOrder chain propagation (Ball 1 -> Ball 2 -> ... -> Ball 5)
    $pChain = New-Object 'double[]' 40
    $qSeq = New-Object 'object[]' 5
    $qCurr = New-Object 'double[]' 40
    $pos1Vec = $nextPosPure[0]
    for ($vBall = 1; $vBall -le 39; $vBall++) {
        $qCurr[$vBall] = $pos1Vec[$vBall]
        $pChain[$vBall] += 0.2 * $qCurr[$vBall]
    }
    $qSeq[0] = $qCurr

    for ($stepPos = 1; $stepPos -lt 5; $stepPos++) {
        $qNext = New-Object 'double[]' 40
        for ($uBall = 1; $uBall -le 39; $uBall++) {
            $qU = $qCurr[$uBall]
            if ($qU -le 0.0) { continue }
            for ($vBall = 1; $vBall -le 39; $vBall++) {
                if ($vBall -eq $uBall) { continue }
                $twVal = $transWithin[$uBall, $vBall]
                $qNext[$vBall] += $qU * $twVal
            }
        }
        $qSeq[$stepPos] = $qNext
        $qCurr = $qNext
        for ($vBall = 1; $vBall -le 39; $vBall++) {
            $pChain[$vBall] += 0.2 * $qCurr[$vBall]
        }
    }

    # Combine & normalize exact probs39
    $combinedRaw = New-Object 'double[]' 40
    for ($vBall = 1; $vBall -le 39; $vBall++) {
        $combinedRaw[$vBall] = ($W_CROSS_MARKOV * $pCross[$vBall]) + ($W_POS_MARKOV * $pPosAll[$vBall]) + ($W_WITHIN_CHAIN * $pChain[$vBall])
    }
    $probs39 = Convert-ToExactProbs39 $combinedRaw
    $topObj = Get-Top5Ascending $probs39

    # Store normalized state distributions for next-step Chapman-Kolmogorov recursion
    $ovNext = New-Object 'double[]' 40
    for ($idx0 = 0; $idx0 -lt 39; $idx0++) {
        $ovNext[$idx0 + 1] = $probs39[$idx0]
    }
    $overallDistBuf[$bufIdx] = $ovNext

    $posNextStored = New-Object 'object[]' 5
    for ($posIdx = 0; $posIdx -lt 5; $posIdx++) {
        $mixVec = New-Object 'double[]' 40
        $pureV = $nextPosPure[$posIdx]
        $chainV = $qSeq[$posIdx]
        $mixSum = 0.0
        for ($vBall = 1; $vBall -le 39; $vBall++) {
            $mv = 0.65 * $pureV[$vBall] + 0.35 * $chainV[$vBall]
            $mixVec[$vBall] = $mv
            $mixSum += $mv
        }
        for ($vBall = 1; $vBall -le 39; $vBall++) {
            $mixVec[$vBall] = $mixVec[$vBall] / $mixSum
        }
        $posNextStored[$posIdx] = $mixVec
    }
    $posDistBuf[$bufIdx] = $posNextStored

    $topStr = ($topObj.Balls | ForEach-Object { $_.ToString("00") }) -join ","
    $rationaleStr = switch ($sched.Step) {
        1 { "依近3期真實落球序[$last1Str]/[$last2Str]/[$last3Str]按Lag-1/2/3(0.50/0.30/0.20)與落球位轉移直接推算，前5高機率號為 $topStr。" }
        2 { "採馬可夫2步遞推(Lag-1接Day1分佈、Lag-2/3沿用12-31與12-30落球序)，平滑後焦點落於 $topStr。" }
        3 { "採馬可夫3步遞推(Lag-1/2接預測分佈、Lag-3保留12-31真實落球序餘波)，條件高機率為 $topStr。" }
        default { "採第$($sched.Step)步Chapman-Kolmogorov多階馬可夫鏈收斂推演，漸趨平穩分佈但維持落球序權重，前5號為 $topStr。" }
    }

    # Build List[T] so PowerShell 5.1 ConvertTo-Json ALWAYS emits clean JSON arrays [...] (never {value, Count})
    $cleanProbs39 = New-Object 'System.Collections.Generic.List[double]'
    for ($idx0 = 0; $idx0 -lt 39; $idx0++) { $cleanProbs39.Add([double]$probs39[$idx0]) }
    $cleanTop5 = New-Object 'System.Collections.Generic.List[int]'
    $cleanTop5Probs = New-Object 'System.Collections.Generic.List[double]'
    for ($slotIdx = 0; $slotIdx -lt 5; $slotIdx++) {
        $cleanTop5.Add([int]$topObj.Balls[$slotIdx])
        $cleanTop5Probs.Add([double]$topObj.ProbsPct[$slotIdx])
    }

    $nextWeekOut.Add([ordered]@{
        date      = $sched.Date
        weekday   = $sched.Weekday
        weekLabel = $sched.WeekLabel
        probs39   = $cleanProbs39
        top5      = $cleanTop5
        top5Probs = $cleanTop5Probs
        rationale = $rationaleStr
    })

    $sumChk = 0.0
    for ($idx0 = 0; $idx0 -lt 39; $idx0++) { $sumChk += $probs39[$idx0] }
    Write-Host ("  {0} ({1}) | Top5=[{2}] | Top5Probs=[{3}] | Sum={4:F6}" -f $sched.Date, $sched.Weekday, $topStr, ($topObj.ProbsPct -join ","), $sumChk)
}

# ==============================================================================
# Step 4: Write UTF-8 (No BOM) JSON to data/agent_results/agent1.json & Verify
# ==============================================================================
$outDir = Split-Path -Path $OutJsonPath -Parent
if ($outDir -and (-not (Test-Path $outDir))) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

$resultObj = [ordered]@{
    agentId     = "agent1"
    agentName   = "落球順序與多階馬可夫專家"
    methodology = "分析 drawNumberAppear 落球序與 Lag-1/2/3 (0.50/0.30/0.20) 衰減加權轉移矩陣（含同落球位轉移、期內落球鏈與拉普拉斯平滑）"
    blind2026   = [ordered]@{
        draws          = $blindDraws
        avgHits        = [Math]::Round($avgHits, 4)
        zScore         = [Math]::Round($zScore, 4)
        pValue         = [Math]::Round($pValue, 4)
        hits2          = $hits2
        hits3          = $hits3
        hits4          = $hits4
        hits5          = $hits5
        totalPrize     = $totalPrize
        cost           = $totalCost
        roiPct         = [Math]::Round($roiPct, 2)
        avgTrueProbPct = [Math]::Round($avgTrueProbPct, 4)
    }
    nextWeek    = $nextWeekOut
}

$jsonText = $resultObj | ConvertTo-Json -Depth 6
if ($jsonText -match '"Count"\s*:') {
    throw "Serialization bug detected: PowerShell wrapped array into {value, Count} object."
}
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fullOutPath = [System.IO.Path]::GetFullPath($OutJsonPath)
[System.IO.File]::WriteAllText($fullOutPath, $jsonText, $utf8NoBom)

Write-Host ""
Write-Host "Saved JSON (UTF-8 No BOM) to: $fullOutPath"

# --- Strict Verification Read-Back ---
$verifyObj = Get-Content -Path $fullOutPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($verifyObj.agentId -ne "agent1") { throw "Verification failed: agentId mismatch" }
if ($verifyObj.blind2026.draws -ne 316) { throw "Verification failed: blind2026.draws != 316" }
if ($verifyObj.nextWeek.Count -ne 6) { throw "Verification failed: nextWeek count != 6" }

foreach ($dayItem in $verifyObj.nextWeek) {
    if (-not ($dayItem.probs39 -is [System.Array])) { throw "Verification failed: probs39 is not a JSON array on $($dayItem.date)" }
    if ($dayItem.probs39.Count -ne 39) { throw "Verification failed: probs39 length != 39 on $($dayItem.date)" }
    $sumCheck = 0.0
    foreach ($pItem in $dayItem.probs39) {
        $dVal = [double]$pItem
        if ([double]::IsNaN($dVal) -or [double]::IsInfinity($dVal) -or $dVal -le 0.0) {
            throw "Verification failed: invalid prob $dVal on $($dayItem.date)"
        }
        $sumCheck += $dVal
    }
    if ([Math]::Abs($sumCheck - 1.0) -gt 1e-5) {
        throw "Verification failed: probs39 sum=$sumCheck on $($dayItem.date)"
    }
    if (-not ($dayItem.top5 -is [System.Array]) -or -not ($dayItem.top5Probs -is [System.Array])) {
        throw "Verification failed: top5 or top5Probs is not a JSON array on $($dayItem.date)"
    }
    if ($dayItem.top5.Count -ne 5 -or $dayItem.top5Probs.Count -ne 5) {
        throw "Verification failed: top5/top5Probs length != 5 on $($dayItem.date)"
    }
    for ($k = 1; $k -lt 5; $k++) {
        if ([int]$dayItem.top5[$k] -le [int]$dayItem.top5[$k - 1]) {
            throw "Verification failed: top5 not strictly ascending on $($dayItem.date)"
        }
    }
}

Write-Host "JSON verification PASSED (0 NaNs, all 6 days pure JSON arrays, probs39 len=39 & sum=1.000000, top5 strictly ascending)."
