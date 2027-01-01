param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutGatePath = "data/combo_structure_gate.json"
)

$ErrorActionPreference = "Stop"

# --- Inline .NET C# Exact Combinatorial Enumerator over all C(39,5) = 575,757 combinations ---
$csCode = @"
using System;

public static class Combo539Exact {
    public static int ComputeAC(int a, int b, int c, int d, int e) {
        // 5 sorted numbers -> 10 pairwise positive differences in 1..38
        bool[] seen = new bool[40];
        int[] v = new int[] { a, b, c, d, e };
        int uniq = 0;
        for (int i = 0; i < 5; i++) {
            for (int j = i + 1; j < 5; j++) {
                int diff = v[j] - v[i];
                if (!seen[diff]) {
                    seen[diff] = true;
                    uniq++;
                }
            }
        }
        return uniq - 4; // AC in 0..6
    }

    public static int ComputeConsec(int a, int b, int c, int d, int e) {
        int cnt = 0;
        if (b - a == 1) cnt++;
        if (c - b == 1) cnt++;
        if (d - c == 1) cnt++;
        if (e - d == 1) cnt++;
        return cnt; // 0..4
    }

    public static int SpanBucket(int span) {
        // 5 buckets: 0:[4..15], 1:[16..22], 2:[23..28], 3:[29..33], 4:[34..38]
        if (span <= 15) return 0;
        if (span <= 22) return 1;
        if (span <= 28) return 2;
        if (span <= 33) return 3;
        return 4;
    }

    public static int[][] EnumerateAllExact() {
        int[] acCounts = new int[7];        // 0..6
        int[] spanCounts = new int[5];      // 5 buckets
        int[] consecCounts = new int[5];    // 0..4
        int total = 0;

        for (int a = 1; a <= 35; a++) {
            for (int b = a + 1; b <= 36; b++) {
                for (int c = b + 1; c <= 37; c++) {
                    for (int d = c + 1; d <= 38; d++) {
                        for (int e = d + 1; e <= 39; e++) {
                            total++;
                            acCounts[ComputeAC(a, b, c, d, e)]++;
                            spanCounts[SpanBucket(e - a)]++;
                            consecCounts[ComputeConsec(a, b, c, d, e)]++;
                        }
                    }
                }
            }
        }
        return new int[][] { new int[] { total }, acCounts, spanCounts, consecCounts };
    }
}
"@

if (-not ("Combo539Exact" -as [type])) {
    Add-Type -TypeDefinition $csCode -Language CSharp
}

# --- Exact Chi-Square p-value helpers ---
function Get-LogGamma([double]$z) {
    $c = @(76.18009172947146, -86.50532032941677, 24.01409824083091,
           -1.231739572450155, 0.001208650973866179, -0.000005395239384953)
    $x = $z; $y = $z
    $tmp = $x + 5.5 - ($x + 0.5) * [Math]::Log($x + 5.5)
    $ser = 1.000000000190015
    for ($j = 0; $j -lt 6; $j++) { $y += 1.0; $ser += $c[$j] / $y }
    return -$tmp + [Math]::Log(2.5066282746310005 * $ser / $x)
}

function Get-GammaQ([double]$a, [double]$x) {
    if ($x -le 0.0) { return 1.0 }
    $gln = Get-LogGamma $a
    if ($x -lt ($a + 1.0)) {
        $ap = $a; $sum = 1.0 / $a; $del = $sum
        for ($i = 1; $i -le 300; $i++) {
            $ap += 1.0; $del *= $x / $ap; $sum += $del
            if ([Math]::Abs($del) -lt ([Math]::Abs($sum) * 1e-12)) { break }
        }
        $q = 1.0 - $sum * [Math]::Exp(-$x + $a * [Math]::Log($x) - $gln)
        return [Math]::Max(0.0, [Math]::Min(1.0, $q))
    } else {
        $b = $x + 1.0 - $a; $c = 1e30; $d = 1.0 / $b; $h = $d
        for ($i = 1; $i -le 300; $i++) {
            $an = -$i * ($i - $a); $b += 2.0
            $d = $an * $d + $b; if ([Math]::Abs($d) -lt 1e-30) { $d = 1e-30 }
            $c = $b + $an / $c; if ([Math]::Abs($c) -lt 1e-30) { $c = 1e-30 }
            $d = 1.0 / $d; $del = $d * $c; $h *= $del
            if ([Math]::Abs($del - 1.0) -lt 1e-12) { break }
        }
        $q = [Math]::Exp(-$x + $a * [Math]::Log($x) - $gln) * $h
        return [Math]::Max(0.0, [Math]::Min(1.0, $q))
    }
}

function Get-ChiSquareP([double]$chi2, [int]$df) {
    if ($chi2 -le 0.0) { return 1.0 }
    return Get-GammaQ ($df / 2.0) ($chi2 / 2.0)
}

Write-Host "Enumerating exact theoretical distributions over all C(39,5) = 575,757 combinations..."
$exact = [Combo539Exact]::EnumerateAllExact()
$totalComb    = $exact[0][0]
$theoAc       = $exact[1]   # 0..6
$theoSpan     = $exact[2]   # 0..4
$theoConsec   = $exact[3]   # 0..4

if ($totalComb -ne 575757) {
    throw "Combinatorial sanity check failed: expected 575757, got $totalComb"
}

# --- Load 2022-2025 Training Data ONLY (Zero 2026 Leakage for Pre-Test Gate!) ---
$rawDraws = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$trainDraws = @($rawDraws | Where-Object { [int]$_.year -le 2025 } | Sort-Object period)
$nTrain = $trainDraws.Count

$obsAc     = New-Object 'int[]' 7
$obsSpan   = New-Object 'int[]' 5
$obsConsec = New-Object 'int[]' 5

foreach ($d in $trainDraws) {
    $v = @($d.nums | ForEach-Object { [int]$_ } | Sort-Object)
    $ac = [Combo539Exact]::ComputeAC($v[0], $v[1], $v[2], $v[3], $v[4])
    $sp = [Combo539Exact]::SpanBucket($v[4] - $v[0])
    $co = [Combo539Exact]::ComputeConsec($v[0], $v[1], $v[2], $v[3], $v[4])
    $obsAc[$ac]++
    $obsSpan[$sp]++
    $obsConsec[$co]++
}

# Helper: merge tiny expected cells (< 5) for valid Pearson chi-square test
function Invoke-GroupedChi2([int[]]$obsArr, [int[]]$theoArr, [string[]]$labels) {
    $chi2 = 0.0
    $rows = @()
    $mObs = 0.0; $mExp = 0.0
    $dfBins = 0

    for ($i = 0; $i -lt $obsArr.Count; $i++) {
        $pTheo = $theoArr[$i] / [double]$totalComb
        $expVal = $nTrain * $pTheo
        $rows += [pscustomobject]@{
            label      = $labels[$i]
            theoCount  = $theoArr[$i]
            theoPct    = [Math]::Round($pTheo * 100.0, 2)
            obsCount   = $obsArr[$i]
            obsPct     = [Math]::Round(($obsArr[$i] / [double]$nTrain) * 100.0, 2)
            expCount   = [Math]::Round($expVal, 2)
        }
        $mObs += $obsArr[$i]
        $mExp += $expVal
        if ($mExp -ge 5.0) {
            $chi2 += [Math]::Pow($mObs - $mExp, 2) / $mExp
            $dfBins++
            $mObs = 0.0; $mExp = 0.0
        }
    }
    if ($mExp -gt 0.0) {
        # Fold trailing small bin into chi2
        $chi2 += [Math]::Pow($mObs - $mExp, 2) / $mExp
        $dfBins++
    }
    $df = [Math]::Max(1, $dfBins - 1)
    $pVal = Get-ChiSquareP $chi2 $df
    return [pscustomobject]@{
        chi2   = [Math]::Round($chi2, 4)
        df     = $df
        pValue = [Math]::Round($pVal, 4)
        bins   = $rows
    }
}

$acRes     = Invoke-GroupedChi2 $obsAc $theoAc @("AC=0", "AC=1", "AC=2", "AC=3", "AC=4", "AC=5", "AC=6")
$spanRes   = Invoke-GroupedChi2 $obsSpan $theoSpan @("跨度 4–15", "跨度 16–22", "跨度 23–28", "跨度 29–33", "跨度 34–38")
$consecRes = Invoke-GroupedChi2 $obsConsec $theoConsec @("0 組連號", "1 組連號", "2 組連號", "3 組連號", "4 組連號")

$bonfAlpha = [Math]::Round(0.05 / 3.0, 4)  # 3 structural tests
$anySig = ($acRes.pValue -lt $bonfAlpha) -or ($spanRes.pValue -lt $bonfAlpha) -or ($consecRes.pValue -lt $bonfAlpha)

$gateDecision = if ($anySig) {
    "PASSED_GATE_BUILD_AGENT6"
} else {
    "REJECTED_NO_DEVIATION_KEEP_M5"
}

$outObj = [pscustomobject]@{
    generatedAt    = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    exactTotalComb = $totalComb
    trainPeriod    = "$($trainDraws[0].date) ～ $($trainDraws[$nTrain - 1].date)"
    trainDraws     = $nTrain
    bonfAlpha      = $bonfAlpha
    anySignificant = $anySig
    gateDecision   = $gateDecision
    summary        = if ($anySig) {
        "前置檢定達顯著偏離，允許建立精確組合邊際 Agent 6。"
    } else {
        "$($trainDraws[0].year)–$($trainDraws[$nTrain - 1].year)（$nTrain 期）之 AC 值（p=$($acRes.pValue)）、跨度（p=$($spanRes.pValue)）與連號對數（p=$($consecRes.pValue)）均未顯著偏離 575,757 精確超幾何理論基準（Bonferroni 門檻 $bonfAlpha）。依雙模型共識不建立無效 Agent 6，維持 5 位專精代理（m=5），並將精確理論分佈整合至自訂選號模擬器供結構體檢。"
    }
    ac             = $acRes
    span           = $spanRes
    consec         = $consecRes
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fullOut = if ([System.IO.Path]::IsPathRooted($OutGatePath)) { $OutGatePath } else { Join-Path (Get-Location) $OutGatePath }
[System.IO.File]::WriteAllText($fullOut, ($outObj | ConvertTo-Json -Depth 8 -Compress), $utf8NoBom)

Write-Host "Exact 575,757 Pre-Test Gate Complete ($($trainDraws[0].year)-$($trainDraws[$nTrain - 1].year), N=$nTrain):"
Write-Host "  AC Value    : chi2=$($acRes.chi2), df=$($acRes.df), p=$($acRes.pValue)"
Write-Host "  Span Buckets: chi2=$($spanRes.chi2), df=$($spanRes.df), p=$($spanRes.pValue)"
Write-Host "  Consec Pairs: chi2=$($consecRes.chi2), df=$($consecRes.df), p=$($consecRes.pValue)"
Write-Host "  Gate Verdict: $gateDecision (Bonferroni alpha=$bonfAlpha)"
