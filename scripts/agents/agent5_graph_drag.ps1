param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutPath  = "data/agent_results/agent5.json"
)

$ErrorActionPreference = "Stop"

# ==============================================================================
# Agent 5: Drag Association Network & Graph Centrality / 2-Hop PPR Diffusion
# Strict zero-leakage train (2022-2025) -> blind out-of-sample test (2026)
# Production forecast (trained on 2022-2026) -> next week 6 draws (2027-01-01..07)
# ==============================================================================

function Get-Erfc([double]$valX) {
    $absZ = [Math]::Abs($valX)
    $termT = 1.0 / (1.0 + 0.3275911 * $absZ)
    $polyVal = $termT * (0.254829592 + $termT * (-0.284496736 + $termT * (1.421413741 + $termT * (-1.453152027 + $termT * 1.061405429))))
    $erfcRes = $polyVal * [Math]::Exp(-$absZ * $absZ)
    if ($valX -lt 0.0) { return 2.0 - $erfcRes } else { return $erfcRes }
}

function Get-TwoSidedP([double]$zVal) {
    return Get-Erfc ([Math]::Abs($zVal) / [Math]::Sqrt(2.0))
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

function Test-MultipleEdges([double[,]]$countMat, [double[]]$denomVec, [double]$baseProb, [bool]$excludeDiag) {
    $pList = New-Object System.Collections.Generic.List[double]
    $edgeCount = 0
    $rawSig = 0
    $maxAbsZ = 0.0
    $bestEdge = ""

    for ($srcU = 1; $srcU -le 39; $srcU++) {
        $denVal = $denomVec[$srcU]
        if ($denVal -le 0.0) { continue }
        for ($dstV = 1; $dstV -le 39; $dstV++) {
            if ($excludeDiag -and ($srcU -ge $dstV)) { continue }
            $obsVal = $countMat[$srcU, $dstV]
            $expVal = $denVal * $baseProb
            $varVal = $denVal * $baseProb * (1.0 - $baseProb)
            $sdVal  = [Math]::Sqrt($varVal)
            $zEdge  = if ($sdVal -gt 0.0) { ($obsVal - $expVal) / $sdVal } else { 0.0 }
            $pEdge  = Get-TwoSidedP $zEdge
            $pList.Add($pEdge)
            $edgeCount++
            if ($pEdge -lt 0.05) { $rawSig++ }
            $absZEdge = [Math]::Abs($zEdge)
            if ($absZEdge -gt $maxAbsZ) {
                $maxAbsZ = $absZEdge
                $bestEdge = ("{0:D2}->{1:D2} (obs={2}, exp={3:F1}, z={4:F2}, p={5:F5})" -f $srcU, $dstV, [int]$obsVal, $expVal, $zEdge, $pEdge)
            }
        }
    }

    $sortedP = $pList.ToArray()
    [Array]::Sort($sortedP)
    $bonfThresh = if ($edgeCount -gt 0) { 0.05 / $edgeCount } else { 0.05 }
    $bonfSig = 0
    $bhSig = 0
    $minQ = 1.0

    for ($rankIdx = $edgeCount - 1; $rankIdx -ge 0; $rankIdx--) {
        $pCurr = $sortedP[$rankIdx]
        if ($pCurr -lt $bonfThresh) { $bonfSig++ }
        $qRaw = ($pCurr * $edgeCount) / [double]($rankIdx + 1)
        if ($qRaw -lt $minQ) { $minQ = $qRaw }
        if ($minQ -lt 0.05) { $bhSig++ }
    }

    return [pscustomobject]@{
        edges      = $edgeCount
        rawSig     = $rawSig
        bonfThresh = $bonfThresh
        bonfSig    = $bonfSig
        fdrSig     = $bhSig
        minQ       = [Math]::Min(1.0, $minQ)
        bestEdge   = $bestEdge
    }
}

# Build 3-layer 39-node directed transition matrices strictly from draws[startIdx..endIdx]
function Build-ThreeLayerGraph($drawsArr, [int]$startIdx, [int]$endIdx) {
    $baseDragProb = 5.0 / 39.0
    $baseCoProb   = 4.0 / 38.0
    $smoothLambda = 20.0
    $liftGamma    = 2.0

    $cntLag1 = New-Object 'double[,]' 40, 40
    $cntLag6 = New-Object 'double[,]' 40, 40
    $cntCo   = New-Object 'double[,]' 40, 40

    $denLag1 = New-Object 'double[]' 40
    $denLag6 = New-Object 'double[]' 40
    $denCo   = New-Object 'double[]' 40

    for ($drawIdx = $startIdx; $drawIdx -le $endIdx; $drawIdx++) {
        $currNums = $drawsArr[$drawIdx].nums

        # Co-occurrence counts (same draw)
        for ($posA = 0; $posA -lt 5; $posA++) {
            $ballA = [int]$currNums[$posA]
            $denCo[$ballA] += 1.0
            for ($posB = 0; $posB -lt 5; $posB++) {
                if ($posA -ne $posB) {
                    $ballB = [int]$currNums[$posB]
                    $cntCo[$ballA, $ballB] += 1.0
                }
            }
        }

        # Lag-1 directed drag (strictly inside training slice)
        if (($drawIdx - 1) -ge $startIdx) {
            $prev1Nums = $drawsArr[$drawIdx - 1].nums
            for ($pIdx = 0; $pIdx -lt 5; $pIdx++) {
                $srcBall = [int]$prev1Nums[$pIdx]
                $denLag1[$srcBall] += 1.0
                for ($cIdx = 0; $cIdx -lt 5; $cIdx++) {
                    $dstBall = [int]$currNums[$cIdx]
                    $cntLag1[$srcBall, $dstBall] += 1.0
                }
            }
        }

        # Lag-6 directed weekly drag (strictly inside training slice)
        if (($drawIdx - 6) -ge $startIdx) {
            $prev6Nums = $drawsArr[$drawIdx - 6].nums
            for ($pIdx = 0; $pIdx -lt 5; $pIdx++) {
                $srcBall = [int]$prev6Nums[$pIdx]
                $denLag6[$srcBall] += 1.0
                for ($cIdx = 0; $cIdx -lt 5; $cIdx++) {
                    $dstBall = [int]$currNums[$cIdx]
                    $cntLag6[$srcBall, $dstBall] += 1.0
                }
            }
        }
    }

    # Build row-stochastic transition matrices W1, W6, W0 and composite M
    # Using textbook conditional Lift(u -> v) = P(v | u) / P_marginal(v)
    # to isolate pure pairwise drag/co-occurrence topology from marginal frequency bias.
    $trainDrawCount = [double]($endIdx - $startIdx + 1)
    $margProb = New-Object 'double[]' 40
    for ($nodeV = 1; $nodeV -le 39; $nodeV++) {
        $margProb[$nodeV] = ($denCo[$nodeV] + $smoothLambda * $baseDragProb) / ($trainDrawCount + $smoothLambda)
    }
    $coScaleFactor = (4.0 / 5.0) * (39.0 / 38.0)

    $matW1 = New-Object 'double[,]' 40, 40
    $matW6 = New-Object 'double[,]' 40, 40
    $matW0 = New-Object 'double[,]' 40, 40
    $matM  = New-Object 'double[,]' 40, 40

    $liftLag1 = New-Object 'double[,]' 40, 40
    $liftLag6 = New-Object 'double[,]' 40, 40
    $liftCo   = New-Object 'double[,]' 40, 40

    for ($nodeU = 1; $nodeU -le 39; $nodeU++) {
        $rowSum1 = 0.0
        $rowSum6 = 0.0
        $rowSum0 = 0.0

        $den1Val = $denLag1[$nodeU]
        $den6Val = $denLag6[$nodeU]
        $den0Val = $denCo[$nodeU]

        for ($nodeV = 1; $nodeV -le 39; $nodeV++) {
            $margV = $margProb[$nodeV]

            $c1Val = $cntLag1[$nodeU, $nodeV]
            $p1Cond = ($c1Val + $smoothLambda * $margV) / ($den1Val + $smoothLambda)
            $l1Val = $p1Cond / $margV
            $liftLag1[$nodeU, $nodeV] = $l1Val
            $rawW1 = [Math]::Pow($l1Val, $liftGamma)
            $matW1[$nodeU, $nodeV] = $rawW1
            $rowSum1 += $rawW1

            $c6Val = $cntLag6[$nodeU, $nodeV]
            $p6Cond = ($c6Val + $smoothLambda * $margV) / ($den6Val + $smoothLambda)
            $l6Val = $p6Cond / $margV
            $liftLag6[$nodeU, $nodeV] = $l6Val
            $rawW6 = [Math]::Pow($l6Val, $liftGamma)
            $matW6[$nodeU, $nodeV] = $rawW6
            $rowSum6 += $rawW6

            if ($nodeU -ne $nodeV) {
                $expCoV = $margV * $coScaleFactor
                $c0Val = $cntCo[$nodeU, $nodeV]
                $p0Cond = ($c0Val + $smoothLambda * $expCoV) / ($den0Val + $smoothLambda)
                $l0Val = $p0Cond / $expCoV
                $liftCo[$nodeU, $nodeV] = $l0Val
                $rawW0 = [Math]::Pow($l0Val, $liftGamma)
                $matW0[$nodeU, $nodeV] = $rawW0
                $rowSum0 += $rawW0
            } else {
                $liftCo[$nodeU, $nodeV] = 0.0
                $matW0[$nodeU, $nodeV] = 0.0
            }
        }

        for ($nodeV = 1; $nodeV -le 39; $nodeV++) {
            $w1Norm = $matW1[$nodeU, $nodeV] / $rowSum1
            $w6Norm = $matW6[$nodeU, $nodeV] / $rowSum6
            $w0Norm = if ($rowSum0 -gt 0.0) { $matW0[$nodeU, $nodeV] / $rowSum0 } else { 0.0 }

            $matW1[$nodeU, $nodeV] = $w1Norm
            $matW6[$nodeU, $nodeV] = $w6Norm
            $matW0[$nodeU, $nodeV] = $w0Norm
            $matM[$nodeU, $nodeV]  = 0.45 * $w1Norm + 0.25 * $w6Norm + 0.30 * $w0Norm
        }
    }

    # Global stationary PageRank centrality of composite graph M (diagnostic)
    $prVec = New-Object 'double[]' 40
    for ($nodeU = 1; $nodeU -le 39; $nodeU++) { $prVec[$nodeU] = 1.0 / 39.0 }
    for ($iter = 0; $iter -lt 40; $iter++) {
        $nextPr = New-Object 'double[]' 40
        for ($nodeV = 1; $nodeV -le 39; $nodeV++) {
            $accVal = 0.0
            for ($nodeU = 1; $nodeU -le 39; $nodeU++) {
                $mCell = $matM[$nodeU, $nodeV]
                $accVal += $prVec[$nodeU] * $mCell
            }
            $nextPr[$nodeV] = (0.15 / 39.0) + 0.85 * $accVal
        }
        $prVec = $nextPr
    }

    return [pscustomobject]@{
        W1       = $matW1
        W6       = $matW6
        W0       = $matW0
        M        = $matM
        Lift1    = $liftLag1
        Lift6    = $liftLag6
        Lift0    = $liftCo
        CntLag1  = $cntLag1
        CntLag6  = $cntLag6
        CntCo    = $cntCo
        DenLag1  = $denLag1
        DenLag6  = $denLag6
        DenCo    = $denCo
        PageRank = $prVec
    }
}

# Multiply 1..39 row vector by 1..39 transition matrix
function Invoke-VecMatMul([double[]]$vecIn, [double[,]]$matIn) {
    $vecOut = New-Object 'double[]' 40
    for ($colV = 1; $colV -le 39; $colV++) {
        $sumVal = 0.0
        for ($rowU = 1; $rowU -le 39; $rowU++) {
            $vVal = $vecIn[$rowU]
            if ($vVal -ne 0.0) {
                $mVal = $matIn[$rowU, $colV]
                $sumVal += $vVal * $mVal
            }
        }
        $vecOut[$colV] = $sumVal
    }
    return $vecOut
}

# Convert 5 drawn numbers to a normalized 1..39 seed vector (each ball = 0.20)
function Convert-DrawToSeedVec($numsArr) {
    $seedVec = New-Object 'double[]' 40
    for ($idx = 0; $idx -lt 5; $idx++) {
        $ballId = [int]$numsArr[$idx]
        $seedVec[$ballId] = 0.20
    }
    return $seedVec
}

# 2-Hop Personalized Random Walk with Restart (alpha = 0.6) from recent 3 draws & lag-6 seed
function Invoke-TwoHopPPRDiffusion($graphObj, [double[]]$seedT1, [double[]]$seedT2, [double[]]$seedT3, [double[]]$seedT6) {
    $alphaRestart = 0.60

    # Build recency-weighted short-lag seed and weekly lag-6 seed
    $seedShort = New-Object 'double[]' 40
    for ($ballId = 1; $ballId -le 39; $ballId++) {
        $seedShort[$ballId] = 0.50 * $seedT1[$ballId] + 0.30 * $seedT2[$ballId] + 0.20 * $seedT3[$ballId]
    }

    # Hop 1: Directed drag projection from initial seed s0 into target draw space
    $hop1Short = Invoke-VecMatMul $seedShort $graphObj.W1
    $hop1Lag6  = Invoke-VecMatMul $seedT6    $graphObj.W6

    $anchorH1 = New-Object 'double[]' 40
    for ($ballId = 1; $ballId -le 39; $ballId++) {
        $anchorH1[$ballId] = 0.70 * $hop1Short[$ballId] + 0.30 * $hop1Lag6[$ballId]
    }

    # Step 1 of Personalized Random Walk with Restart (alpha = 0.6) on 3-layer graph M
    $walkStep1 = Invoke-VecMatMul $anchorH1 $graphObj.M
    $stateR1 = New-Object 'double[]' 40
    for ($ballId = 1; $ballId -le 39; $ballId++) {
        $stateR1[$ballId] = $alphaRestart * $anchorH1[$ballId] + (1.0 - $alphaRestart) * $walkStep1[$ballId]
    }

    # Step 2 of Personalized Random Walk with Restart (alpha = 0.6) on 3-layer graph M
    $walkStep2 = Invoke-VecMatMul $stateR1 $graphObj.M
    $stateR2 = New-Object 'double[]' 40
    $sumScore = 0.0
    for ($ballId = 1; $ballId -le 39; $ballId++) {
        $scoreVal = $alphaRestart * $anchorH1[$ballId] + (1.0 - $alphaRestart) * $walkStep2[$ballId]
        $stateR2[$ballId] = $scoreVal
        $sumScore += $scoreVal
    }

    # Strictly normalize to probability vector probs39 (0-indexed length 39, sum = 1.0)
    $probs0 = New-Object 'double[]' 39
    $probs1 = New-Object 'double[]' 40
    for ($ballId = 1; $ballId -le 39; $ballId++) {
        $normVal = $stateR2[$ballId] / $sumScore
        $probs0[$ballId - 1] = $normVal
        $probs1[$ballId]     = $normVal
    }

    return [pscustomobject]@{
        probs0   = $probs0
        probs1   = $probs1
        hop1Short = $hop1Short
        hop1Lag6  = $hop1Lag6
    }
}

# Select Top 5 balls (sorted ascending) and their corresponding percentages
function Select-Top5Summary([double[]]$probs0) {
    $ballItems = @()
    for ($idx = 0; $idx -lt 39; $idx++) {
        $ballItems += [pscustomobject]@{
            ball = $idx + 1
            prob = $probs0[$idx]
        }
    }

    $topRanked = $ballItems | Sort-Object -Property @{Expression = "prob"; Descending = $true}, @{Expression = "ball"; Descending = $false} | Select-Object -First 5
    $topAsc    = $topRanked | Sort-Object -Property ball

    $top5Nums  = @()
    $top5Probs = @()
    foreach ($item in $topAsc) {
        $top5Nums  += [int]$item.ball
        $top5Probs += [Math]::Round($item.prob * 100.0, 2)
    }

    return [pscustomobject]@{
        top5      = $top5Nums
        top5Probs = $top5Probs
        bestBall  = [int]$topRanked[0].ball
        bestProb  = [Math]::Round($topRanked[0].prob * 100.0, 2)
    }
}

# Round probs39 to 6 decimal places while keeping exact sum = 1.000000
function Format-Probs39([double[]]$probs0) {
    $rounded = New-Object 'double[]' 39
    $sumRounded = 0.0
    $maxIdx = 0
    $maxVal = -1.0

    for ($idx = 0; $idx -lt 39; $idx++) {
        $rVal = [Math]::Round($probs0[$idx], 6)
        $rounded[$idx] = $rVal
        $sumRounded += $rVal
        if ($rVal -gt $maxVal) {
            $maxVal = $rVal
            $maxIdx = $idx
        }
    }

    $residual = [Math]::Round(1.0 - $sumRounded, 6)
    $rounded[$maxIdx] = [Math]::Round($rounded[$maxIdx] + $residual, 6)
    return $rounded
}

# ==============================================================================
# 1. Load Historical Official Data (No external dependencies)
# ==============================================================================
if (-not (Test-Path $DataPath)) {
    throw "Data file not found: $DataPath"
}

$allDraws = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allDraws = $allDraws | Sort-Object period
$totalDraws = $allDraws.Count

# Identify exact train (2022-2025) and blind test (2026) index boundaries
$trainEndIdx = -1
$blindStartIdx = -1
$blindEndIdx = -1

for ($rowIdx = 0; $rowIdx -lt $totalDraws; $rowIdx++) {
    $yrVal = [int]$allDraws[$rowIdx].year
    if ($yrVal -ge 2022 -and $yrVal -le 2025) {
        $trainEndIdx = $rowIdx
    } elseif ($yrVal -eq 2026) {
        if ($blindStartIdx -lt 0) { $blindStartIdx = $rowIdx }
        $blindEndIdx = $rowIdx
    }
}

$trainCount = $trainEndIdx + 1
$blindCount = $blindEndIdx - $blindStartIdx + 1
Write-Host ("Loaded {0} draws ({1} to {2}) | Train 2022-2025: {3} draws | Blind 2026: {4} draws" -f $totalDraws, $allDraws[0].date, $allDraws[$totalDraws - 1].date, $trainCount, $blindCount)

# ==============================================================================
# 2. Build Training Graph Strictly on 2022-2025 (Zero 2026 Leakage)
# ==============================================================================
$trainGraph = Build-ThreeLayerGraph $allDraws 0 $trainEndIdx

# Statistical edge diagnostics (Multiple Testing Correction: Bonferroni & BH-FDR)
$diagLag1 = Test-MultipleEdges $trainGraph.CntLag1 $trainGraph.DenLag1 (5.0 / 39.0) $false
$diagLag6 = Test-MultipleEdges $trainGraph.CntLag6 $trainGraph.DenLag6 (5.0 / 39.0) $false
$diagCo   = Test-MultipleEdges $trainGraph.CntCo   $trainGraph.DenCo   (4.0 / 38.0) $true

Write-Host "=== Training Graph Multiple-Testing Diagnostics (2022-2025, n=$trainCount) ==="
Write-Host ("Lag-1 Drag  ({0} edges): raw p<0.05={1}, Bonf sig={2}, BH-FDR sig={3}, min q={4:F4} | top={5}" -f $diagLag1.edges, $diagLag1.rawSig, $diagLag1.bonfSig, $diagLag1.fdrSig, $diagLag1.minQ, $diagLag1.bestEdge)
Write-Host ("Lag-6 Drag  ({0} edges): raw p<0.05={1}, Bonf sig={2}, BH-FDR sig={3}, min q={4:F4} | top={5}" -f $diagLag6.edges, $diagLag6.rawSig, $diagLag6.bonfSig, $diagLag6.fdrSig, $diagLag6.minQ, $diagLag6.bestEdge)
Write-Host ("Co-occur    ({0} pairs): raw p<0.05={1}, Bonf sig={2}, BH-FDR sig={3}, min q={4:F4} | top={5}" -f $diagCo.edges, $diagCo.rawSig, $diagCo.bonfSig, $diagCo.fdrSig, $diagCo.minQ, $diagCo.bestEdge)

# Print Top 5 Global PageRank Centrality Hubs in 2022-2025 Graph
$prItems = @()
for ($ballId = 1; $ballId -le 39; $ballId++) {
    $prItems += [pscustomobject]@{ ball = $ballId; pr = $trainGraph.PageRank[$ballId] }
}
$topHubs = $prItems | Sort-Object -Property pr -Descending | Select-Object -First 5
$hubText = ($topHubs | ForEach-Object { "{0:D2}({1:F2}%)" -f $_.ball, ($_.pr * 100.0) }) -join ", "
Write-Host "Top 5 Global PageRank Hubs (2022-2025): $hubText"

# ==============================================================================
# 3. Strict 2026 Out-of-Sample Blind Test (316 Draws)
# ==============================================================================
$theoMeanHits = 25.0 / 39.0
$theoSdHits   = [Math]::Sqrt(5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0))

$sumHits       = 0
$hits2Count    = 0
$hits3Count    = 0
$hits4Count    = 0
$hits5Count    = 0
$totalPrizeVal = 0L
$sumTrueProb   = 0.0
$totalTrueBalls = 0

for ($targetIdx = $blindStartIdx; $targetIdx -le $blindEndIdx; $targetIdx++) {
    # Strictly past seeds (t-1, t-2, t-3, t-6)
    $seedT1 = Convert-DrawToSeedVec $allDraws[$targetIdx - 1].nums
    $seedT2 = Convert-DrawToSeedVec $allDraws[$targetIdx - 2].nums
    $seedT3 = Convert-DrawToSeedVec $allDraws[$targetIdx - 3].nums
    $seedT6 = Convert-DrawToSeedVec $allDraws[$targetIdx - 6].nums

    $predRes = Invoke-TwoHopPPRDiffusion $trainGraph $seedT1 $seedT2 $seedT3 $seedT6
    $topSummary = Select-Top5Summary $predRes.probs0
    $pickedNums = $topSummary.top5

    $actualNums = $allDraws[$targetIdx].nums
    $hitNow = 0
    for ($actPos = 0; $actPos -lt 5; $actPos++) {
        $actBall = [int]$actualNums[$actPos]
        $sumTrueProb += $predRes.probs0[$actBall - 1]
        $totalTrueBalls++
        if ($pickedNums -contains $actBall) {
            $hitNow++
        }
    }

    $sumHits += $hitNow
    switch ($hitNow) {
        2 { $hits2Count++ }
        3 { $hits3Count++ }
        4 { $hits4Count++ }
        5 { $hits5Count++ }
    }
    $totalPrizeVal += Get-PrizeAmount $hitNow
}

$avgHitsVal      = $sumHits / [double]$blindCount
$seHitsVal       = $theoSdHits / [Math]::Sqrt([double]$blindCount)
$zScoreVal       = ($avgHitsVal - $theoMeanHits) / $seHitsVal
$pValueVal       = Get-TwoSidedP $zScoreVal
$costVal         = $blindCount * 50L
$roiPctVal       = (($totalPrizeVal - $costVal) / [double]$costVal) * 100.0
$avgTrueProbPct  = ($sumTrueProb / [double]$totalTrueBalls) * 100.0

Write-Host "=== 2026 Strict Out-of-Sample Blind Test ($blindCount draws) ==="
Write-Host ("Avg Hits: {0:F4} (Theo: {1:F4}) | z = {2:F4} | p = {3:F4}" -f $avgHitsVal, $theoMeanHits, $zScoreVal, $pValueVal)
Write-Host ("2/3/4/5 Stars: {0} / {1} / {2} / {3} | Prize: NT$ {4} | Cost: NT$ {5} | ROI: {6:F2}%" -f $hits2Count, $hits3Count, $hits4Count, $hits5Count, $totalPrizeVal, $costVal, $roiPctVal)
Write-Host ("Avg Predicted Prob on Actual 5 Winning Balls: {0:F4}% (Uniform Theo: 2.5641%)" -f $avgTrueProbPct)

# ==============================================================================
# 4. Production Forecast for Next Week 6 Draws (2027-01-01 to 2027-01-07)
#    Fit full causal historical graph on all 2022-2026 draws (1,571 draws)
# ==============================================================================
$prodGraph = Build-ThreeLayerGraph $allDraws 0 ($totalDraws - 1)

$dowNamesDyn = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$latestDrawDt = [datetime]::ParseExact($allDraws[$totalDraws - 1].date, "yyyy-MM-dd", $null)
$schedule = @()
$probeDt = $latestDrawDt.AddDays(1)
while ($schedule.Count -lt 6) {
    if ($probeDt.DayOfWeek -ne [DayOfWeek]::Sunday) {
        $wNum = if ($probeDt.Day -le 7) { 1 } elseif ($probeDt.Day -le 14) { 2 } elseif ($probeDt.Day -le 21) { 3 } else { 4 }
        $schedule += [pscustomobject]@{
            date      = $probeDt.ToString("yyyy-MM-dd")
            weekday   = $dowNamesDyn[[int]$probeDt.DayOfWeek]
            weekLabel = "W$wNum"
        }
    }
    $probeDt = $probeDt.AddDays(1)
}

# Seed history buffer: exact draws from end of 2026 + sequentially predicted soft seed distributions
$seedHistory = New-Object System.Collections.Generic.List[object]
for ($histOffset = 6; $histOffset -ge 1; $histOffset--) {
    $histDraw = $allDraws[$totalDraws - $histOffset]
    $seedHistory.Add([pscustomobject]@{
        date   = $histDraw.date
        isReal = $true
        nums   = @($histDraw.nums | ForEach-Object { [int]$_ })
        vec    = Convert-DrawToSeedVec $histDraw.nums
    })
}

$nextWeekOut = @()

for ($dayOffset = 0; $dayOffset -lt $schedule.Count; $dayOffset++) {
    $schedItem = $schedule[$dayOffset]
    $currLen   = $seedHistory.Count

    $recT1 = $seedHistory[$currLen - 1]
    $recT2 = $seedHistory[$currLen - 2]
    $recT3 = $seedHistory[$currLen - 3]
    $recT6 = $seedHistory[$currLen - 6]

    $dayPred = Invoke-TwoHopPPRDiffusion $prodGraph $recT1.vec $recT2.vec $recT3.vec $recT6.vec
    $probsFormatted = Format-Probs39 $dayPred.probs0
    $dayTop = Select-Top5Summary $probsFormatted

    # Identify strongest contributing lag-6 / lag-1 source info for concise rationale
    $lag6NumsStr = ($recT6.nums | ForEach-Object { "{0:D2}" -f $_ }) -join ","
    $bestBallId  = $dayTop.bestBall
    $bestProbPct = $dayTop.bestProb

    # Find which lag-6 or recent seed ball has the strongest lift to bestBallId
    $bestSrcNote = ""
    if ($recT1.isReal) {
        $bestSrcBall = 0
        $bestSrcLift = -1.0
        foreach ($sNum in $recT1.nums) {
            $lVal = $prodGraph.Lift1[$sNum, $bestBallId]
            if ($lVal -gt $bestSrcLift) {
                $bestSrcLift = $lVal
                $bestSrcBall = $sNum
            }
        }
        $bestSrcNote = ("前期({0})核心拖牌 {1:D2}->{2:D2}(Lift {3:F2}x) 與上週同期({4})[{5}] 2-Hop 圖擴散共振，推升 {2:D2}({6:F2}%) 居首。" -f $recT1.date, $bestSrcBall, $bestBallId, $bestSrcLift, $recT6.date, $lag6NumsStr, $bestProbPct)
    } else {
        $bestL6Ball = 0
        $bestL6Lift = -1.0
        foreach ($sNum in $recT6.nums) {
            $lVal = $prodGraph.Lift6[$sNum, $bestBallId]
            if ($lVal -gt $bestL6Lift) {
                $bestL6Lift = $lVal
                $bestL6Ball = $sNum
            }
        }
        $bestSrcNote = ("實測上週同期({0})[{1}] 隔週拖牌 {2:D2}->{3:D2}(Lift {4:F2}x) 結合前日機率遞推與共現圖 2-Hop 擴散，{3:D2}({5:F2}%) 共振最強。" -f $recT6.date, $lag6NumsStr, $bestL6Ball, $bestBallId, $bestL6Lift, $bestProbPct)
    }

    $nextWeekOut += [pscustomobject]@{
        date      = $schedItem.date
        weekday   = $schedItem.weekday
        weekLabel = $schedItem.weekLabel
        probs39   = $probsFormatted
        top5      = $dayTop.top5
        top5Probs = $dayTop.top5Probs
        rationale = $bestSrcNote
    }

    # Append predicted probability vector as soft causal seed for subsequent days
    $seedHistory.Add([pscustomobject]@{
        date   = $schedItem.date
        isReal = $false
        nums   = $dayTop.top5
        vec    = $dayPred.probs1
    })
}

# ==============================================================================
# 5. Export Strictly Structured UTF-8 (No BOM) JSON
# ==============================================================================
$resultObj = [pscustomobject]@{
    agentId     = "agent5"
    agentName   = "拖牌關聯網絡與圖論擴散專家"
    methodology = "39 節點 Lag-1/Lag-6/共現三層圖網絡搭配 2-Hop Personalized PageRank 擴散"
    blind2026   = [pscustomobject]@{
        draws          = [int]$blindCount
        avgHits        = [Math]::Round($avgHitsVal, 4)
        zScore         = [Math]::Round($zScoreVal, 4)
        pValue         = [Math]::Round($pValueVal, 4)
        hits2          = [int]$hits2Count
        hits3          = [int]$hits3Count
        hits4          = [int]$hits4Count
        hits5          = [int]$hits5Count
        totalPrize     = [long]$totalPrizeVal
        cost           = [long]$costVal
        roiPct         = [Math]::Round($roiPctVal, 2)
        avgTrueProbPct = [Math]::Round($avgTrueProbPct, 4)
    }
    nextWeek    = $nextWeekOut
}

$outFull = if ([System.IO.Path]::IsPathRooted($OutPath)) { $OutPath } else { Join-Path (Get-Location) $OutPath }
$outDir  = Split-Path -Parent $outFull
if ($outDir -and -not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$jsonOutput = $resultObj | ConvertTo-Json -Depth 10
[System.IO.File]::WriteAllText($outFull, $jsonOutput, $utf8NoBom)

Write-Host "Saved UTF-8 (No BOM) result to: $outFull"
