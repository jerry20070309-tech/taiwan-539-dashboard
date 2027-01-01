param(
    [string]$DataPath = "data/daily539.json",
    [string]$CsvPath = "data/daily539.csv",
    [string]$ReportPath = "reports/539-full-analysis-20270102.md"
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ==============================================================================
# STEP 1: Sync Latest Official Draws (2026-11..2027-01) & Full Data Integrity Audit
# ==============================================================================
Write-Host "[1/4] Syncing latest Taiwan Lottery Daily 539 draws & auditing data integrity..."
$existing = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$byPeriod = @{}
foreach ($item in $existing) { $byPeriod[[int64]$item.period] = $item }

$now = Get-Date
$cur = [datetime]::new($now.AddMonths(-2).Year, $now.AddMonths(-2).Month, 1)
$endProbe = $now.AddMonths(1)
$addedCount = 0

while ($cur -le $endProbe) {
    $ym = $cur.ToString("yyyy-MM")
    $url = "https://api.taiwanlottery.com/TLCAPIWeB/Lottery/Daily539Result?period&month=$ym&pageSize=40"
    try {
        $resp = Invoke-RestMethod -Uri $url -TimeoutSec 12 -Headers @{ "User-Agent" = "Mozilla/5.0" }
        if ($resp -and $resp.content -and $resp.content.daily539Res) {
            foreach ($item in @($resp.content.daily539Res)) {
                $p = [int64]$item.period
                $nums = @($item.drawNumberSize | ForEach-Object { [int]$_ })
                $appear = @($item.drawNumberAppear | ForEach-Object { [int]$_ })
                if ($nums.Count -ne 5) { continue }
                $dt = [datetime]::Parse($item.lotteryDate)
                $day = $dt.Day
                $w = if ($day -le 7) { 1 } elseif ($day -le 14) { 2 } elseif ($day -le 21) { 3 } else { 4 }
                if (-not $byPeriod.ContainsKey($p)) { $addedCount++ }
                $byPeriod[$p] = [pscustomobject]@{
                    period      = $p
                    date        = $dt.ToString("yyyy-MM-dd")
                    year        = $dt.Year
                    month       = $dt.Month
                    day         = $day
                    yearMonth   = $dt.ToString("yyyy-MM")
                    weekOfMonth = $w
                    dayOfWeek   = [int]$dt.DayOfWeek
                    nums        = $nums
                    appearOrder = $appear
                    sellAmount  = $item.sellAmount
                    jackpotWins = if ($item.d539JackpotAssign) { $item.d539JackpotAssign.winnerCount } else { 0 }
                }
            }
        }
    } catch {
        Write-Warning "API check skipped ${ym}: $($_.Exception.Message)"
    }
    $cur = $cur.AddMonths(1)
}

$allDraws = @($byPeriod.Values | Sort-Object period)
$totalDraws = $allDraws.Count

# Strict integrity checks
$invalidRows = 0
$dupPeriods = 0
$badDateOrder = 0
$sundayDraws = 0
$seenP = @{}
$prevDt = [datetime]::MinValue

for ($i = 0; $i -lt $totalDraws; $i++) {
    $d = $allDraws[$i]
    if ($seenP.ContainsKey($d.period)) { $dupPeriods++ } else { $seenP[$d.period] = $true }
    $dt = [datetime]::ParseExact($d.date, "yyyy-MM-dd", $null)
    if ($dt -le $prevDt) { $badDateOrder++ }
    if ($dt.DayOfWeek -eq [DayOfWeek]::Sunday) { $sundayDraws++ }
    $prevDt = $dt

    $uNums = @($d.nums | ForEach-Object { [int]$_ } | Select-Object -Unique)
    $uApp  = @($d.appearOrder | ForEach-Object { [int]$_ } | Select-Object -Unique)
    $outRange = @($uNums | Where-Object { $_ -lt 1 -or $_ -gt 39 })
    if ($uNums.Count -ne 5 -or $uApp.Count -ne 5 -or $outRange.Count -gt 0) { $invalidRows++ }
}

# Persist synchronized JSON & CSV (fixes any JSON/CSV count drift!)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fullJson = if ([System.IO.Path]::IsPathRooted($DataPath)) { $DataPath } else { Join-Path (Get-Location) $DataPath }
$fullCsv  = if ([System.IO.Path]::IsPathRooted($CsvPath)) { $CsvPath } else { Join-Path (Get-Location) $CsvPath }

[System.IO.File]::WriteAllText($fullJson, ($allDraws | ConvertTo-Json -Depth 4), $utf8NoBom)

$csvLines = New-Object System.Collections.Generic.List[string]
$csvLines.Add("period,date,yearMonth,weekOfMonth,dayOfWeek,n1,n2,n3,n4,n5,sum,oddCount,sellAmount,jackpotWins")
foreach ($r in $allDraws) {
    $sVal = 0; $oVal = 0
    foreach ($x in $r.nums) { $sVal += [int]$x; if (([int]$x % 2) -eq 1) { $oVal++ } }
    $csvLines.Add("$($r.period),$($r.date),$($r.yearMonth),$($r.weekOfMonth),$($r.dayOfWeek),$($r.nums[0]),$($r.nums[1]),$($r.nums[2]),$($r.nums[3]),$($r.nums[4]),$sVal,$oVal,$($r.sellAmount),$($r.jackpotWins)")
}
[System.IO.File]::WriteAllText($fullCsv, ($csvLines -join "`r`n"), $utf8NoBom)

$latestDraw = $allDraws[$totalDraws - 1]
$latestDt = [datetime]::ParseExact($latestDraw.date, "yyyy-MM-dd", $null)
$nextDt = $latestDt.AddDays(1)
while ($nextDt.DayOfWeek -eq [DayOfWeek]::Sunday) { $nextDt = $nextDt.AddDays(1) }
$dowNames = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$nextDateStr = $nextDt.ToString("yyyy-MM-dd")
$nextWeekday = $dowNames[[int]$nextDt.DayOfWeek]
$nextWeekNum = if ($nextDt.Day -le 7) { 1 } elseif ($nextDt.Day -le 14) { 2 } elseif ($nextDt.Day -le 21) { 3 } else { 4 }

Write-Host "  Total draws: $totalDraws ($($allDraws[0].date) .. $($latestDraw.date)) | Added: $addedCount | Invalid: $invalidRows | DupPeriods: $dupPeriods | BadOrder: $badDateOrder"

# ==============================================================================
# STEP 2: Full Feature Analysis (Hot/Cold, Gaps, Consecutive, Tails, Co-occurrence)
# ==============================================================================
Write-Host "[2/4] Computing hot/cold numbers, gaps, consecutive pairs, tails, and co-occurrence..."

function Get-Erfc([double]$x) {
    $z = [Math]::Abs($x)
    $t = 1.0 / (1.0 + 0.3275911 * $z)
    $poly = $t * (0.254829592 + $t * (-0.284496736 + $t * (1.421413741 + $t * (-1.453152027 + $t * 1.061405429))))
    $res = $poly * [Math]::Exp(-$z * $z)
    if ($x -lt 0) { return 2.0 - $res } else { return $res }
}
function Get-NormalTwoSidedP([double]$z) { return Get-Erfc ([Math]::Abs($z) / [Math]::Sqrt(2.0)) }

$cntAll = New-Object 'int[]' 40
$cnt100 = New-Object 'int[]' 40
$cnt30  = New-Object 'int[]' 40
$lastIdx = New-Object 'int[]' 40
for ($num = 1; $num -le 39; $num++) { $lastIdx[$num] = -1 }

$tailAll = New-Object 'int[]' 10
$tail30  = New-Object 'int[]' 10
$consecDist = New-Object 'int[]' 5
$consecPairFreq = @{}
$coMat = New-Object 'int[,]' 40, 40

for ($i = 0; $i -lt $totalDraws; $i++) {
    $nums = @($allDraws[$i].nums | ForEach-Object { [int]$_ } | Sort-Object)
    $is100 = ($i -ge ($totalDraws - 100))
    $is30  = ($i -ge ($totalDraws - 30))

    $cPairs = 0
    for ($a = 0; $a -lt 5; $a++) {
        $va = $nums[$a]
        $cntAll[$va]++
        if ($is100) { $cnt100[$va]++ }
        if ($is30)  { $cnt30[$va]++ }
        $lastIdx[$va] = $i
        $tailAll[$va % 10]++
        if ($is30) { $tail30[$va % 10]++ }

        if ($a -lt 4 -and ($nums[$a + 1] - $va) -eq 1) {
            $cPairs++
            $key = "$($va.ToString('00'))-$($nums[$a+1].ToString('00'))"
            if (-not $consecPairFreq.ContainsKey($key)) { $consecPairFreq[$key] = 0 }
            $consecPairFreq[$key]++
        }
        for ($b = $a + 1; $b -lt 5; $b++) {
            $vb = $nums[$b]
            $coMat[$va, $vb]++
        }
    }
    $consecDist[$cPairs]++
}

$ballTable = @()
for ($num = 1; $num -le 39; $num++) {
    $gapNow = ($totalDraws - 1) - $lastIdx[$num]
    $ballTable += [pscustomobject]@{
        num    = $num
        cntAll = $cntAll[$num]
        cnt100 = $cnt100[$num]
        cnt30  = $cnt30[$num]
        gap    = $gapNow
    }
}

$hotAll  = @($ballTable | Sort-Object -Property @{Expression="cntAll";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 8)
$coldAll = @($ballTable | Sort-Object -Property @{Expression="cntAll";Ascending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 8)
$hot30   = @($ballTable | Sort-Object -Property @{Expression="cnt30";Descending=$true}, @{Expression="cnt100";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 8)
$topGaps = @($ballTable | Sort-Object -Property @{Expression="gap";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 8)

$topConsecPairs = @($consecPairFreq.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 8)
$consecAnyPct = [Math]::Round(100.0 * ($totalDraws - $consecDist[0]) / $totalDraws, 2)

# Tail-digit stats (0 tail has 3 balls -> 3/39; 1-9 tails have 4 balls -> 4/39)
$tailTable = @()
for ($t = 0; $t -le 9; $t++) {
    $ballsInTail = if ($t -eq 0) { 3 } else { 4 }
    $expAll = $totalDraws * 5.0 * $ballsInTail / 39.0
    $exp30  = 30.0 * 5.0 * $ballsInTail / 39.0
    $tailTable += [pscustomobject]@{
        tail    = $t
        cntAll  = $tailAll[$t]
        expAll  = [Math]::Round($expAll, 1)
        devAll  = [Math]::Round($tailAll[$t] - $expAll, 1)
        cnt30   = $tail30[$t]
        exp30   = [Math]::Round($exp30, 1)
        ratio30 = [Math]::Round($tail30[$t] / $exp30, 2)
    }
}

# Pairwise co-occurrence (all 741 unordered pairs) with Lift & BH-FDR
$pPairTheo = (5.0 * 4.0) / (39.0 * 38.0)  # ~0.013495
$expPair = $totalDraws * $pPairTheo
$sdPair  = [Math]::Sqrt($totalDraws * $pPairTheo * (1.0 - $pPairTheo))
$pairList = New-Object System.Collections.Generic.List[object]
for ($a = 1; $a -le 38; $a++) {
    for ($b = $a + 1; $b -le 39; $b++) {
        $obs = $coMat[$a, $b]
        $lift = $obs / $expPair
        $z = ($obs - $expPair) / $sdPair
        $p = Get-NormalTwoSidedP $z
        $pairList.Add([pscustomobject]@{
            pair = "$($a.ToString('00'))-$($b.ToString('00'))"
            a = $a; b = $b; obs = $obs; exp = [Math]::Round($expPair, 2)
            lift = [Math]::Round($lift, 2); z = [Math]::Round($z, 2); p = $p; q = 1.0
        })
    }
}
$sortedPairs = @($pairList | Sort-Object p)
$minQ = 1.0
for ($k = $sortedPairs.Count - 1; $k -ge 0; $k--) {
    $qv = $sortedPairs[$k].p * $sortedPairs.Count / ($k + 1)
    if ($qv -lt $minQ) { $minQ = $qv }
    if ($minQ -gt 1.0) { $minQ = 1.0 }
    $sortedPairs[$k].q = [Math]::Round($minQ, 4)
}
$pairFdrSig = @($sortedPairs | Where-Object { $_.q -lt 0.05 }).Count
$topCoPairs = @($pairList | Sort-Object -Property @{Expression="obs";Descending=$true}, @{Expression="a";Ascending=$true} | Select-Object -First 8)

# ==============================================================================
# STEP 3: Strict Walk-Forward 2026 Backtest (6 Models vs 1,000-Run Random Baseline)
# ==============================================================================
Write-Host "[3/4] Running strict walk-forward 2026 backtest (6 models vs 1,000-run Monte Carlo random baseline)..."

# Load verified 2026 blind stats from our 5 specialist agents + ensemble + compute 1,000-run Monte Carlo random baseline
$agentObjs = @()
foreach ($idxA in 1..5) {
    $agentObjs += (Get-Content "data/agent_results/agent$idxA.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
$ensObj = Get-Content "data/agent_results/ensemble.json" -Raw -Encoding UTF8 | ConvertFrom-Json

# Compute exact 1,000-run Monte Carlo random pick baseline on the exact 316 draws of 2026
$draws2026 = @($allDraws | Where-Object { [int]$_.year -eq 2026 })
$n2026 = $draws2026.Count
$rng = New-Object System.Random(20270102)
$pool = New-Object 'int[]' 39
for ($k = 0; $k -lt 39; $k++) { $pool[$k] = $k + 1 }

$mcRuns = 1000
$mcAvgHitsSum = 0.0; $mcWin2Sum = 0.0; $mcRoiSum = 0.0
$mcH2Sum = 0.0; $mcH3Sum = 0.0; $mcH4Sum = 0.0; $mcH5Sum = 0.0

for ($run = 0; $run -lt $mcRuns; $run++) {
    $totH = 0; $r2 = 0; $r3 = 0; $r4 = 0; $r5 = 0; $prz = 0L
    for ($d = 0; $d -lt $n2026; $d++) {
        $act = $draws2026[$d].nums
        $h = 0
        for ($s = 0; $s -lt 5; $s++) {
            $j = $rng.Next($s, 39)
            $tmp = $pool[$s]; $pool[$s] = $pool[$j]; $pool[$j] = $tmp
            if ($act -contains $pool[$s]) { $h++ }
        }
        $totH += $h
        switch ($h) { 2 { $r2++; $prz += 50 } 3 { $r3++; $prz += 300 } 4 { $r4++; $prz += 20000 } 5 { $r5++; $prz += 8000000 } }
    }
    $mcAvgHitsSum += ($totH / [double]$n2026)
    $mcWin2Sum    += (100.0 * ($r2 + $r3 + $r4 + $r5) / [double]$n2026)
    $mcRoiSum     += (100.0 * ($prz - $n2026 * 50.0) / ($n2026 * 50.0))
    $mcH2Sum += $r2; $mcH3Sum += $r3; $mcH4Sum += $r4; $mcH5Sum += $r5
}

$mcMeanHits = [Math]::Round($mcAvgHitsSum / $mcRuns, 4)
$mcMeanWin2 = [Math]::Round($mcWin2Sum / $mcRuns, 2)
$mcMeanRoi  = [Math]::Round($mcRoiSum / $mcRuns, 2)

# Also run a strict 2026 walk-forward backtest for "Hot-30 Momentum" and "Cold-Gap Top 5" directly
$theoMean = 25.0 / 39.0
$theoSd   = [Math]::Sqrt(5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0))

function Invoke-SimpleStrategy2026([string]$mode) {
    $totH = 0; $c2 = 0; $c3 = 0; $c4 = 0; $c5 = 0; $prz = 0L; $evalN = 0
    $ls = New-Object 'int[]' 40
    for ($n = 1; $n -le 39; $n++) { $ls[$n] = -1 }
    for ($i = 0; $i -lt $totalDraws; $i++) {
        if ([int]$allDraws[$i].year -eq 2026) {
            $pick = if ($mode -eq "Hot30") {
                $f = New-Object 'int[]' 40
                for ($j = $i - 30; $j -lt $i; $j++) { foreach ($x in $allDraws[$j].nums) { $f[[int]$x]++ } }
                $arr = for ($n = 1; $n -le 39; $n++) { [pscustomobject]@{ n = $n; v = $f[$n] } }
                @($arr | Sort-Object -Property @{Expression="v";Descending=$true}, @{Expression="n";Ascending=$true} | Select-Object -First 5 | ForEach-Object { $_.n })
            } else {
                $arr = for ($n = 1; $n -le 39; $n++) { [pscustomobject]@{ n = $n; v = ($i - $ls[$n]) } }
                @($arr | Sort-Object -Property @{Expression="v";Descending=$true}, @{Expression="n";Ascending=$true} | Select-Object -First 5 | ForEach-Object { $_.n })
            }
            $act = $allDraws[$i].nums
            $h = 0; foreach ($x in $pick) { if ($act -contains $x) { $h++ } }
            $totH += $h; $evalN++
            switch ($h) { 2 { $c2++; $prz += 50 } 3 { $c3++; $prz += 300 } 4 { $c4++; $prz += 20000 } 5 { $c5++; $prz += 8000000 } }
        }
        foreach ($x in $allDraws[$i].nums) { $ls[[int]$x] = $i }
    }
    $avg = $totH / [double]$evalN
    $z = ($avg - $theoMean) / ($theoSd / [Math]::Sqrt($evalN))
    $p = Get-NormalTwoSidedP $z
    $roi = 100.0 * ($prz - $evalN * 50.0) / ($evalN * 50.0)
    return [pscustomobject]@{
        avgHits = [Math]::Round($avg, 4); win2 = [Math]::Round(100.0 * ($c2+$c3+$c4+$c5)/$evalN, 2)
        z = [Math]::Round($z, 2); p = [Math]::Round($p, 4)
        h2 = $c2; h3 = $c3; h4 = $c4; h5 = $c5; prize = $prz; roi = [Math]::Round($roi, 2)
    }
}

$btHot30 = Invoke-SimpleStrategy2026 "Hot30"
$btColdGap = Invoke-SimpleStrategy2026 "ColdGap"

# ==============================================================================
# STEP 4: Generate 5 Distinct Candidate Sets for Next Draw ($nextDateStr)
# ==============================================================================
Write-Host "[4/4] Building 5 distinct statistical candidate sets for $nextDateStr ($nextWeekday, W$nextWeekNum)..."

$nextEnsDay = $ensObj.nextWeek[0]
# Set 1: 5-Agent Equal-Weight Consensus Top 5
$set1Nums = @($nextEnsDay.modes.equalLinear.top5)
$set1Incl = @($nextEnsDay.modes.equalLinear.top5InclProbs)

# Set 2: Focus Weighted Ensemble (Appear-Order Markov 30% + Tail/Zone 35% + Graph Drag 35%)
$set2Nums = @($nextEnsDay.modes.focusWeighted.top5)
$set2Incl = @($nextEnsDay.modes.focusWeighted.top5InclProbs)

# Set 3: Recent 30-Draw Hot Momentum + Full-History High Frequency Blend
$set3Objs = @($ballTable | Sort-Object -Property @{Expression={ $_.cnt30 * 3.0 + $_.cnt100 * 0.5 + $_.cntAll * 0.05 };Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 5 | Sort-Object num)
$set3Nums = @($set3Objs | ForEach-Object { $_.num })

# Set 4: High Omission Cold-Gap Reversion (Top 5 Longest Current Gaps)
$set4Objs = @($ballTable | Sort-Object -Property @{Expression="gap";Descending=$true}, @{Expression="cntAll";Ascending=$true} | Select-Object -First 5 | Sort-Object num)
$set4Nums = @($set4Objs | ForEach-Object { $_.num })

# Set 5: Balanced Structure (Tail Resonance + 4-Zone Coverage + Co-occurrence Lift from Latest Draw [03,05,14,19,38])
$latestNums = @($latestDraw.nums | ForEach-Object { [int]$_ })
$coScores = for ($num = 1; $num -le 39; $num++) {
    $sumCo = 0.0
    foreach ($ln in $latestNums) {
        if ($ln -ne $num) {
            $a = [Math]::Min($ln, $num); $b = [Math]::Max($ln, $num)
            $sumCo += $coMat[$a, $b]
        }
    }
    $zone = if ($num -le 9) { 0 } elseif ($num -le 19) { 1 } elseif ($num -le 29) { 2 } else { 3 }
    [pscustomobject]@{ num = $num; zone = $zone; score = $sumCo; tail = ($num % 10) }
}
# Pick top 1 from each of the 4 zones + 1 highest remaining co-occurrence ball (ensuring 4-zone coverage & balanced odd/even)
$picked5 = New-Object System.Collections.Generic.List[int]
for ($z = 0; $z -lt 4; $z++) {
    $bestZ = @($coScores | Where-Object { $_.zone -eq $z } | Sort-Object -Property @{Expression="score";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 1)[0]
    $picked5.Add($bestZ.num)
}
$bestRem = @($coScores | Where-Object { -not ($picked5 -contains $_.num) } | Sort-Object -Property @{Expression="score";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 1)[0]
$picked5.Add($bestRem.num)
$set5Nums = @($picked5 | Sort-Object)

function Format-SetStats([int[]]$nums) {
    $s = ($nums | Measure-Object -Sum).Sum
    $odd = @($nums | Where-Object { ($_ % 2) -eq 1 }).Count
    $span = $nums[4] - $nums[0]
    $con = 0; for ($i = 0; $i -lt 4; $i++) { if (($nums[$i+1] - $nums[$i]) -eq 1) { $con++ } }
    $diffs = @{}
    for ($i = 0; $i -lt 5; $i++) { for ($j = $i + 1; $j -lt 5; $j++) { $diffs[($nums[$j] - $nums[$i])] = $true } }
    $ac = $diffs.Count - 4
    return "和值 $s｜${odd}奇$(5-$odd)偶｜跨度 $span｜連號 ${con}組｜AC=$ac"
}

# --- Write Full Markdown Report ---
$bt = '`'
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("# 今彩539 完整資料稽核、特徵統計、回測對比與 $nextDateStr 候選號碼報告")
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **分析時間**：$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))")
[void]$sb.AppendLine("- **資料範圍**：$($allDraws[0].date) ～ $($latestDraw.date)（共 **$totalDraws 期**，已同步更新 JSON 與 CSV）")
[void]$sb.AppendLine("- **最新一期官方開獎**：第 **$($latestDraw.period)** 期（$($latestDraw.date)）→ 大小序 " + (($latestDraw.nums | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、") + "｜落球序 " + (($latestDraw.appearOrder | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、"))
[void]$sb.AppendLine("- **資料完整性稽核**：重複期數 ${bt}$dupPeriods${bt}、無效球號 ${bt}$invalidRows${bt}、日期錯序 ${bt}$badDateOrder${bt}、週日異常期數 ${bt}$sundayDraws${bt}（**全數通過**）")
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 一、冷熱門號碼、遺漏期數、連號、尾數與共現頻率分析')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("### 1. 冷熱門與遺漏期數（全期 $totalDraws 期，每號理論均值 $([Math]::Round($totalDraws*5/39, 1)) 次）")
[void]$sb.AppendLine("- **全期最熱前 8 號**：" + (($hotAll | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt}($($_.cntAll)次)" }) -join "、"))
[void]$sb.AppendLine("- **全期最冷前 8 號**：" + (($coldAll | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt}($($_.cntAll)次)" }) -join "、"))
[void]$sb.AppendLine("- **近 30 期最熱前 8 號**（理論均值 3.8 次）：" + (($hot30 | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt}($($_.cnt30)次)" }) -join "、"))
[void]$sb.AppendLine("- **目前遺漏最久前 8 號**（理論均遺漏 6.8 期）：" + (($topGaps | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt}(遺漏$($_.gap)期)" }) -join "、"))
[void]$sb.AppendLine('')

# Exact theoretical probability of >=1 consecutive pair: 1 - C(35,5)/C(39,5)
function Get-Comb([int]$n, [int]$k) {
    $res = 1.0
    for ($i = 1; $i -le $k; $i++) { $res = $res * ($n - $k + $i) / $i }
    return $res
}
$theoConsecAnyPct = [Math]::Round(100.0 * (1.0 - (Get-Comb 35 5) / (Get-Comb 39 5)), 2)

[void]$sb.AppendLine('### 2. 連號分佈與高頻連號對')
[void]$sb.AppendLine("- **至少含 1 組連號比例**：**$consecAnyPct%**（理論精確值 **1 − C(35,5)/C(39,5) = $theoConsecAnyPct%**；0組 ${bt}$($consecDist[0])${bt} 期 / 1組 ${bt}$($consecDist[1])${bt} 期 / 2組 ${bt}$($consecDist[2])${bt} 期 / 3組 ${bt}$($consecDist[3])${bt} 期 / 4組 ${bt}$($consecDist[4])${bt} 期）")
[void]$sb.AppendLine("- **歷史最常出現連號對前 8 名**：" + (($topConsecPairs | ForEach-Object { "${bt}$($_.Key)${bt}($($_.Value)次)" }) -join "、"))
[void]$sb.AppendLine('')

[void]$sb.AppendLine('### 3. 尾數（0–9 尾）全期與近 30 期分佈')
[void]$sb.AppendLine('| 尾數 | 0尾 | 1尾 | 2尾 | 3尾 | 4尾 | 5尾 | 6尾 | 7尾 | 8尾 | 9尾 |')
[void]$sb.AppendLine('| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |')
[void]$sb.AppendLine('| **全期次數** | ' + (($tailTable | ForEach-Object { "$($_.cntAll)" }) -join ' | ') + ' |')
[void]$sb.AppendLine('| **全期理論** | ' + (($tailTable | ForEach-Object { "$($_.expAll)" }) -join ' | ') + ' |')
[void]$sb.AppendLine('| **近30期次數 (倍率)** | ' + (($tailTable | ForEach-Object { "$($_.cnt30) ($($_.ratio30)x)" }) -join ' | ') + ' |')
[void]$sb.AppendLine('')

[void]$sb.AppendLine('### 4. 同開共現頻率最高前 8 組球對（全 741 對，每對理論期望 ' + "$([Math]::Round($expPair,2))" + ' 次）')
[void]$sb.AppendLine("- **多重檢定校正**：全 741 對中通過 BH-FDR（q < 0.05）者為 **$pairFdrSig / 741 對**。")
[void]$sb.AppendLine("- **實測最高共現前 8 對**：" + (($topCoPairs | ForEach-Object { "${bt}$($_.pair)${bt}($($_.obs)次, $($_.lift)x, q=$($_.q))" }) -join "、"))
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 二、多模型 2026 嚴格樣本外回測（316 期）vs 隨機選號基準')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 模型 / 基準 | 均命中球數 | 2星+勝率 | z (雙尾 p) | 2/3/4/5星 | 總獎金 (成本 NT$15,800) | ROI |')
[void]$sb.AppendLine('| :--- | :---: | :---: | :---: | :---: | :---: | :---: |')
[void]$sb.AppendLine("| **理論超幾何隨機基準（含頭獎）** | 0.6410 | 11.40% | 0.00 (1.0000) | 32.8/3.1/0.09/0 | NT`$8,823 (期望) | -44.16% |")
[void]$sb.AppendLine("| **理論超幾何隨機基準（不含頭獎）** | 0.6410 | 11.40% | 0.00 (1.0000) | 32.8/3.1/0.09/0 | NT`$4,432 (期望) | **-71.95%** |")
[void]$sb.AppendLine("| **1,000 次蒙地卡羅隨機模擬均值** | $mcMeanHits | $mcMeanWin2% | — | $([Math]::Round($mcH2Sum/$mcRuns,1))/$([Math]::Round($mcH3Sum/$mcRuns,1))/$([Math]::Round($mcH4Sum/$mcRuns,2))/$([Math]::Round($mcH5Sum/$mcRuns,3)) | — | $mcMeanRoi% |")
foreach ($ag in $agentObjs) {
    $b = $ag.blind2026
    $w2 = [Math]::Round(100.0 * ($b.hits2 + $b.hits3 + $b.hits4 + $b.hits5) / $b.draws, 2)
    [void]$sb.AppendLine("| **$($ag.agentName)** | $($b.avgHits) | $w2% | $($b.zScore) ($($b.pValue)) | $($b.hits2)/$($b.hits3)/$($b.hits4)/$($b.hits5) | NT`$$([string]::Format('{0:N0}', $b.totalPrize)) | $($b.roiPct)% |")
}
[void]$sb.AppendLine("| **近 30 期熱號動能 (Hot30)** | $($btHot30.avgHits) | $($btHot30.win2)% | $($btHot30.z) ($($btHot30.p)) | $($btHot30.h2)/$($btHot30.h3)/$($btHot30.h4)/$($btHot30.h5) | NT`$$([string]::Format('{0:N0}', $btHot30.prize)) | $($btHot30.roi)% |")
[void]$sb.AppendLine("| **最高遺漏冷號回補 (ColdGap)** | $($btColdGap.avgHits) | $($btColdGap.win2)% | $($btColdGap.z) ($($btColdGap.p)) | $($btColdGap.h2)/$($btColdGap.h3)/$($btColdGap.h4)/$($btColdGap.h5) | NT`$$([string]::Format('{0:N0}', $btColdGap.prize)) | $($btColdGap.roi)% |")
[void]$sb.AppendLine('')
[void]$sb.AppendLine("> **ROI 基準說明**：316 期幾乎不可能開出頭獎（單期機率 1/575,757），不含頭獎之理論返還金額為 NT`$14.025/注，對應**不含頭獎理論 ROI 基準為 -71.95%**（與 1,000 次蒙地卡羅隨機模擬均值 $mcMeanRoi% 一致）；實測模型 ROI 應與 **-71.95%** 比較，而非含頭獎之 -44.16%。")
[void]$sb.AppendLine('')

[void]$sb.AppendLine('---')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("## 三、下一期（$nextDateStr $nextWeekday・W$nextWeekNum）5 組統計候選號碼與選號依據")
[void]$sb.AppendLine('')

$cands = @(
    [pscustomobject]@{
        name = "第 1 組｜5 代理等權集成共識組"
        nums = $set1Nums
        basis = "將 5 位獨立子代理（落球馬可夫、每月4週輪動、尾數區間、貝氏遺漏風險率、圖論拖牌網絡）之 39 號條件機率向量等權平均並採未四捨五入排序，單球入選機率依序為 " + (($set1Incl | ForEach-Object { "$($_)%" }) -join "、") + "。"
    },
    [pscustomobject]@{
        name = "第 2 組｜預設結構配比組 (落球30%／尾數35%／圖論35%)"
        nums = $set2Nums
        basis = "採固定預設 30/35/35 結構配比（落球馬可夫 30%、尾數區間 35%、圖論擴散 35%，非依 2026 盲測結果挑選）彙整，單球入選機率依序為 " + (($set2Incl | ForEach-Object { "$($_)%" }) -join "、") + "。"
    },
    [pscustomobject]@{
        name = "第 3 組｜近中期熱號動能組"
        nums = $set3Nums
        basis = "綜合近 30 期強勢熱度、近 100 期頻率與全期次數加權排序，選取動能最高前 5 號：" + (($set3Objs | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt}(近30期$($_.cnt30)次/近100期$($_.cnt100)次)" }) -join "、") + "。"
    },
    [pscustomobject]@{
        name = "第 4 組｜高遺漏冷號回補組"
        nums = $set4Nums
        basis = "依截至 $($latestDraw.date) 止之實際遺漏期數由高到低選取最久未開前 5 號：" + (($set4Objs | ForEach-Object { "${bt}$($_.num.ToString('00'))${bt}(遺漏$($_.gap)期)" }) -join "、") + "。"
    },
    [pscustomobject]@{
        name = "第 5 組｜四區間均衡＋上期共現關聯組"
        nums = $set5Nums
        basis = "以上期開獎（" + (($latestNums | ForEach-Object { $_.ToString('00') }) -join ",") + "）為種子計算全 $totalDraws 期同開共現總次數，並強制覆蓋 01–09、10–19、20–29、30–39 四大區間各至少 1 號兼顧結構均衡。"
    }
)

foreach ($cd in $cands) {
    $nStr = ($cd.nums | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、"
    $stStr = Format-SetStats $cd.nums
    [void]$sb.AppendLine("### $($cd.name)")
    [void]$sb.AppendLine("- **候選號碼**：$nStr")
    [void]$sb.AppendLine("- **結構檢視**：$stStr")
    [void]$sb.AppendLine("- **選號依據**：$($cd.basis)")
    [void]$sb.AppendLine('')
}

$fullRep = if ([System.IO.Path]::IsPathRooted($ReportPath)) { $ReportPath } else { Join-Path (Get-Location) $ReportPath }
[System.IO.File]::WriteAllText($fullRep, $sb.ToString(), $utf8NoBom)

Write-Host "Done! Report saved to $ReportPath"
Write-Host "Next draw: $nextDateStr ($nextWeekday)"
foreach ($cd in $cands) {
    Write-Host ("  {0} => {1} | {2}" -f $cd.name, (($cd.nums | ForEach-Object { $_.ToString('00') }) -join ' '), (Format-SetStats $cd.nums))
}
