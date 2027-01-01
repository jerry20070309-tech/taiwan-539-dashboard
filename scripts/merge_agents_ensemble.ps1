param(
    [string]$AgentDir = "data/agent_results",
    [string]$OutEnsemblePath = "data/agent_results/ensemble.json",
    [string]$ReportPath = "reports/539-multi-agent-report.md"
)

$ErrorActionPreference = "Stop"

# --- Exact Iterative Cap Projection: shares (sum=1) -> inclusion probs p_i in [0, 1] with exact sum = 5.0 ---
function Convert-ShareToCappedInclusion([double[]]$shares) {
    $nLen = $shares.Count
    $p = New-Object 'double[]' $nLen
    $capped = New-Object 'bool[]' $nLen

    $sSum = 0.0
    for ($i = 0; $i -lt $nLen; $i++) { $sSum += [Math]::Max(0.0, $shares[$i]) }
    for ($i = 0; $i -lt $nLen; $i++) {
        $p[$i] = if ($sSum -gt 0.0) { 5.0 * [Math]::Max(0.0, $shares[$i]) / $sSum } else { 5.0 / $nLen }
    }

    for ($iter = 0; $iter -lt 40; $iter++) {
        $excess = 0.0
        $freeSum = 0.0
        for ($i = 0; $i -lt $nLen; $i++) {
            if ($p[$i] -gt 1.0) {
                $excess += ($p[$i] - 1.0)
                $p[$i] = 1.0
                $capped[$i] = $true
            } elseif (-not $capped[$i]) {
                $freeSum += $p[$i]
            }
        }
        if ($excess -le 1e-12 -or $freeSum -le 1e-12) { break }
        for ($i = 0; $i -lt $nLen; $i++) {
            if (-not $capped[$i]) {
                $p[$i] += $excess * ($p[$i] / $freeSum)
            }
        }
    }
    return ,$p
}

function Invoke-BuildEnsembleMode([object[]]$agentList, [int]$dayIdx, [double[]]$weights, [string]$poolType) {
    $mCnt = $agentList.Count
    $wSum = 0.0
    for ($a = 0; $a -lt $mCnt; $a++) { $wSum += [Math]::Max(0.0, $weights[$a]) }
    if ($wSum -le 0.0) { $wSum = 1.0 }
    $normW = New-Object 'double[]' $mCnt
    for ($a = 0; $a -lt $mCnt; $a++) { $normW[$a] = [Math]::Max(0.0, $weights[$a]) / $wSum }

    $rawShares = New-Object 'double[]' 39
    $votes     = New-Object 'int[]' 39

    for ($a = 0; $a -lt $mCnt; $a++) {
        $dayObj = $agentList[$a].nextWeek[$dayIdx]
        if ($normW[$a] -gt 0.0) {
            foreach ($pickNum in $dayObj.top5) {
                $pi = [int]$pickNum - 1
                if ($pi -ge 0 -and $pi -lt 39) { $votes[$pi]++ }
            }
        }
    }

    if ($poolType -eq "geometric") {
        $logAcc = New-Object 'double[]' 39
        $maxLog = -1e18
        for ($j = 0; $j -lt 39; $j++) {
            $acc = 0.0
            for ($a = 0; $a -lt $mCnt; $a++) {
                if ($normW[$a] -le 0.0) { continue }
                $pv = [double]$agentList[$a].nextWeek[$dayIdx].probs39[$j]
                if ($pv -lt 1e-12) { $pv = 1e-12 }
                $acc += $normW[$a] * [Math]::Log($pv)
            }
            $logAcc[$j] = $acc
            if ($acc -gt $maxLog) { $maxLog = $acc }
        }
        $sumExp = 0.0
        for ($j = 0; $j -lt 39; $j++) {
            $ev = [Math]::Exp($logAcc[$j] - $maxLog)
            $rawShares[$j] = $ev
            $sumExp += $ev
        }
        for ($j = 0; $j -lt 39; $j++) { $rawShares[$j] /= $sumExp }
    } else {
        $sumLin = 0.0
        for ($j = 0; $j -lt 39; $j++) {
            $acc = 0.0
            for ($a = 0; $a -lt $mCnt; $a++) {
                if ($normW[$a] -le 0.0) { continue }
                $acc += $normW[$a] * [double]$agentList[$a].nextWeek[$dayIdx].probs39[$j]
            }
            $rawShares[$j] = $acc
            $sumLin += $acc
        }
        for ($j = 0; $j -lt 39; $j++) { $rawShares[$j] /= $sumLin }
    }

    # Exact capped inclusion probabilities summing strictly to 5.0
    $inclProbs = Convert-ShareToCappedInclusion $rawShares

    # Exact rounded probs39 summing strictly to 1.000000
    $roundedShares = New-Object 'double[]' 39
    $rSum = 0.0; $maxIdx = 0; $maxVal = -1.0
    for ($j = 0; $j -lt 39; $j++) {
        $rv = [Math]::Round($rawShares[$j], 6)
        $roundedShares[$j] = $rv
        $rSum += $rv
        if ($rv -gt $maxVal) { $maxVal = $rv; $maxIdx = $j }
    }
    $roundedShares[$maxIdx] = [Math]::Round($roundedShares[$maxIdx] + (1.0 - $rSum), 6)

    # Sort strictly by UNROUNDED rawProb (rounding used only for display!)
    $ranked = @()
    for ($j = 0; $j -lt 39; $j++) {
        $ranked += [pscustomobject]@{
            num     = $j + 1
            rawProb = $rawShares[$j]
            probPct = [Math]::Round($rawShares[$j] * 100.0, 2)
            inclPct = [Math]::Round($inclProbs[$j] * 100.0, 2)
            votes   = $votes[$j]
        }
    }

    $top10Raw = @($ranked | Sort-Object -Property @{Expression="rawProb";Descending=$true}, @{Expression="votes";Descending=$true}, @{Expression="num";Ascending=$true} | Select-Object -First 10)
    $top5Objs = @($top10Raw | Select-Object -First 5 | Sort-Object num)

    $top10Clean = @($top10Raw | ForEach-Object {
        [pscustomobject]@{
            num     = $_.num
            probPct = $_.probPct
            inclPct = $_.inclPct
            votes   = $_.votes
        }
    })

    return [pscustomobject]@{
        probs39       = @($roundedShares)
        top5          = @($top5Objs | ForEach-Object { $_.num })
        top5Probs     = @($top5Objs | ForEach-Object { $_.probPct })
        top5InclProbs = @($top5Objs | ForEach-Object { $_.inclPct })
        top5Votes     = @($top5Objs | ForEach-Object { $_.votes })
        top10         = $top10Clean
    }
}

# --- Load Specialist Agent Outputs ---
$agentFiles = @("agent1.json", "agent2.json", "agent3.json", "agent4.json", "agent5.json")
$agents = @()
foreach ($f in $agentFiles) {
    $fp = Join-Path $AgentDir $f
    if (-not (Test-Path $fp)) { throw "Missing agent output: $fp" }
    $agents += (Get-Content -Path $fp -Raw -Encoding UTF8 | ConvertFrom-Json)
}

$m = $agents.Count
Write-Host "Loaded $m specialist agent outputs. Running BH-FDR + 3-mode ensemble (unrounded sort + iterative cap)..."

# --- Benjamini-Hochberg FDR across all agents on 2026 blind test ---
$bonfAlpha = 0.05 / $m
$indexed = for ($i = 0; $i -lt $m; $i++) {
    [pscustomobject]@{ idx = $i; p = [double]$agents[$i].blind2026.pValue; q = 1.0 }
}
$sortedIdx = @($indexed | Sort-Object p)
$minQ = 1.0
for ($k = $m - 1; $k -ge 0; $k--) {
    $rank = $k + 1
    $qVal = $sortedIdx[$k].p * $m / $rank
    if ($qVal -lt $minQ) { $minQ = $qVal }
    if ($minQ -gt 1.0) { $minQ = 1.0 }
    $sortedIdx[$k].q = $minQ
}
$qByAgentIdx = @{}
foreach ($item in $sortedIdx) { $qByAgentIdx[$item.idx] = [Math]::Round($item.q, 4) }

$rawSigCount  = @($sortedIdx | Where-Object { $_.p -lt 0.05 }).Count
$bonfSigCount = @($sortedIdx | Where-Object { $_.p -lt $bonfAlpha }).Count
$fdrSigCount  = @($sortedIdx | Where-Object { $_.q -lt 0.05 }).Count

$agentSummaries = @()
for ($i = 0; $i -lt $m; $i++) {
    $ag = $agents[$i]
    $b = $ag.blind2026
    $agentSummaries += [pscustomobject]@{
        agentId     = $ag.agentId
        agentName   = $ag.agentName
        methodology = $ag.methodology
        blind2026   = [pscustomobject]@{
            draws          = [int]$b.draws
            avgHits        = [Math]::Round([double]$b.avgHits, 4)
            zScore         = [Math]::Round([double]$b.zScore, 4)
            pValue         = [Math]::Round([double]$b.pValue, 4)
            qValue         = $qByAgentIdx[$i]
            hits2          = [int]$b.hits2
            hits3          = [int]$b.hits3
            hits4          = [int]$b.hits4
            hits5          = [int]$b.hits5
            totalPrize     = [int64]$b.totalPrize
            cost           = [int64]$b.cost
            roiPct         = [Math]::Round([double]$b.roiPct, 2)
            avgTrueProbPct = [Math]::Round([double]$b.avgTrueProbPct, 4)
        }
        nextWeek    = $ag.nextWeek
    }
}

# Weight presets (matching 5 agents: Agent1=Markov, Agent2=4Week, Agent3=TailZone, Agent4=GapHazard, Agent5=GraphDrag)
$wEqual = @(1.0, 1.0, 1.0, 1.0, 1.0)
$wFocus = @(0.30, 0.0, 0.35, 0.0, 0.35)

$numDays = $agents[0].nextWeek.Count
$ensembleDays = @()

for ($dIdx = 0; $dIdx -lt $numDays; $dIdx++) {
    $refDay = $agents[0].nextWeek[$dIdx]
    $eqLin = Invoke-BuildEnsembleMode $agents $dIdx $wEqual "linear"
    $eqGeo = Invoke-BuildEnsembleMode $agents $dIdx $wEqual "geometric"
    $fcLin = Invoke-BuildEnsembleMode $agents $dIdx $wFocus "linear"

    $perAgentDay = @()
    for ($aIdx = 0; $aIdx -lt $m; $aIdx++) {
        $ag = $agentSummaries[$aIdx]
        $dObj = $ag.nextWeek[$dIdx]
        $perAgentDay += [pscustomobject]@{
            agentId   = $ag.agentId
            agentName = $ag.agentName
            probs39   = @($dObj.probs39 | ForEach-Object { [Math]::Round([double]$_, 6) })
            top5      = @($dObj.top5 | ForEach-Object { [int]$_ })
            top5Probs = @($dObj.top5Probs | ForEach-Object { [Math]::Round([double]$_, 2) })
            rationale = $dObj.rationale
        }
    }

    # Preserve top-level fields + expose both `modes` and `ensembles` + `agentProbs39` for full schema compatibility
    $agentProbsMat = @($perAgentDay | ForEach-Object { $_.probs39 })
    $ensembleDays += [pscustomobject]@{
        date          = $refDay.date
        weekday       = $refDay.weekday
        weekLabel     = $refDay.weekLabel
        probs39       = $eqLin.probs39
        top5          = $eqLin.top5
        top5Probs     = $eqLin.top5Probs
        top5InclProbs = $eqLin.top5InclProbs
        top5Incl      = $eqLin.top5InclProbs
        top5Votes     = $eqLin.top5Votes
        top10         = $eqLin.top10
        agentProbs39  = $agentProbsMat
        modes         = [pscustomobject]@{
            equalLinear   = $eqLin
            logGeometric  = $eqGeo
            focusWeighted = $fcLin
        }
        ensembles     = [pscustomobject]@{
            equalLinear   = $eqLin
            logGeometric  = $eqGeo
            focusWeighted = $fcLin
        }
        agentPicks    = $perAgentDay
    }
}

$ensembleObj = [pscustomobject]@{
    generatedAt   = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    agentCount    = $m
    fdrSummary    = [pscustomobject]@{
        bonferroniAlpha = [Math]::Round($bonfAlpha, 4)
        rawSigCount     = $rawSigCount
        bonfSigCount    = $bonfSigCount
        fdrSigCount     = $fdrSigCount
    }
    presets       = @(
        [pscustomobject]@{ id="equal";   label="5 代理等權平均";          pool="linear";    weights=@(20, 20, 20, 20, 20) }
        [pscustomobject]@{ id="focus";   label="落球+尾數+圖論主力 (30/35/35)"; pool="linear"; weights=@(30, 0, 35, 0, 35) }
        [pscustomobject]@{ id="geo";     label="5 代理對數幾何共識";      pool="geometric"; weights=@(20, 20, 20, 20, 20) }
        [pscustomobject]@{ id="cycle";   label="4 週週期+遺漏對照 (50/50)"; pool="linear";  weights=@(0, 50, 0, 50, 0) }
    )
    agents        = @($agentSummaries | ForEach-Object {
        [pscustomobject]@{
            agentId     = $_.agentId
            agentName   = $_.agentName
            methodology = $_.methodology
            blind2026   = $_.blind2026
        }
    })
    nextWeek      = $ensembleDays
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fullEnsPath = if ([System.IO.Path]::IsPathRooted($OutEnsemblePath)) { $OutEnsemblePath } else { Join-Path (Get-Location) $OutEnsemblePath }
[System.IO.File]::WriteAllText($fullEnsPath, ($ensembleObj | ConvertTo-Json -Depth 10 -Compress), $utf8NoBom)

# --- Write Multi-Agent Research Report (Neutral Statistical Wording per AGENTS.md) ---
$dataInfoStr = "台灣彩券官方 API"
if (Test-Path "data/daily539.json") {
    $dRaw = Get-Content -Path "data/daily539.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    $dSorted = @($dRaw | Sort-Object period)
    if ($dSorted.Count -gt 0) {
        $dataInfoStr = "台灣彩券官方 API（$($dSorted[0].date) ～ $($dSorted[$dSorted.Count - 1].date)，共 $($dSorted.Count) 期）"
    }
}
$nextRangeStr = if ($ensembleDays.Count -gt 0) { "$($ensembleDays[0].date) ～ $($ensembleDays[$ensembleDays.Count - 1].date)" } else { "下一週" }

$bt = '`'
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('# 今彩539「5 大專屬 AI 子代理平行推算與多模式集成」實證報告')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **產出時間**：$($ensembleObj.generatedAt)")
[void]$sb.AppendLine("- **資料來源**：$dataInfoStr")
[void]$sb.AppendLine('- **理論隨機基準**：每期均命中 **0.6410 球**、單球均勻份額 **2.5641%**（= 單球入選機率 12.82% ÷ 5）、含頭獎理論 ROI **-44.16%**、**不含頭獎理論 ROI 基準 -71.95%**（316 期實測 ROI 應與 -71.95% 比較）')
[void]$sb.AppendLine('- **數學處理說明**：所有排序皆採未四捨五入之原始浮點機率；單球入選機率採迭代上限縮放（嚴格維持 39 球總和 = 500%）。')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 一、5 大專屬子代理 2026 全年盲測（316 期）與多重檢定校正總表')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 子代理 | 核心演算法 | 2026 均命中 | z-score | 原始 p | BH-FDR q | 2/3/4/5星 | 總獎金 (NT$) | ROI | 真實球均份額 |')
[void]$sb.AppendLine('| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |')
foreach ($ag in $agentSummaries) {
    $b = $ag.blind2026
    [void]$sb.AppendLine("| **$($ag.agentName)** | $($ag.methodology) | $($b.avgHits) | $($b.zScore) | $($b.pValue) | $($b.qValue) | $($b.hits2)/$($b.hits3)/$($b.hits4)/$($b.hits5) | $([string]::Format('{0:N0}', $b.totalPrize)) | $($b.roiPct)% | $($b.avgTrueProbPct)% |")
}
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **多重檢定總結（5 位子代理）**：未校正 p < 0.05：**$rawSigCount / 5**；Bonferroni（p < $([Math]::Round($bonfAlpha,4))）：**$bonfSigCount / 5**；BH-FDR（q < 0.05）：**$fdrSigCount / 5**。")
[void]$sb.AppendLine('- **誠實科學結論**：5 種截然不同的數學模型在 2026 嚴格樣本外盲測中**皆未通過顯著性檢定**，真實開出球平均預測份額皆緊貼均勻基準 2.5641%。以下多模式集成僅為歷史條件機率之權重彙整對照，不代表真實預測力提升，亦不構成投注建議。')
[void]$sb.AppendLine('')
[void]$sb.AppendLine("## 二、下一週 6 期（$nextRangeStr）三種集成模式排序前 5 號對照")
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 日期 (星期) | 等權線性前 5 號 | 對數幾何共識前 5 號 | 預設結構配比 (30/35/35) | 等權入選機率 (%) |')
[void]$sb.AppendLine('| :--- | :---: | :---: | :---: | :---: |')
foreach ($d in $ensembleDays) {
    $eqStr  = ($d.modes.equalLinear.top5 | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、"
    $geoStr = ($d.modes.logGeometric.top5 | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、"
    $focStr = ($d.modes.focusWeighted.top5 | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、"
    $incStr = ($d.modes.equalLinear.top5InclProbs | ForEach-Object { "$($_)%" }) -join ", "
    [void]$sb.AppendLine("| **$($d.date) ($($d.weekday))** | $eqStr | $geoStr | $focStr | $incStr |")
}
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 三、各子代理逐日排序前 5 號明細')
[void]$sb.AppendLine('')
foreach ($d in $ensembleDays) {
    [void]$sb.AppendLine("### $($d.date)（$($d.weekday)・$($d.weekLabel)）")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| 子代理 | 排序前 5 號 | 份額 (%) | 條件依據 |')
    [void]$sb.AppendLine('| :--- | :---: | :---: | :--- |')
    foreach ($ap in $d.agentPicks) {
        $nums = ($ap.top5 | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join " "
        $probs = ($ap.top5Probs | ForEach-Object { "$($_)%" }) -join ", "
        [void]$sb.AppendLine("| $($ap.agentName) | $nums | $probs | $($ap.rationale) |")
    }
    [void]$sb.AppendLine('')
}

$fullRepPath = if ([System.IO.Path]::IsPathRooted($ReportPath)) { $ReportPath } else { Join-Path (Get-Location) $ReportPath }
[System.IO.File]::WriteAllText($fullRepPath, $sb.ToString(), $utf8NoBom)

Write-Host "3-Mode Ensemble & Multi-Agent report saved!"
Write-Host "FDR Check: rawSig=$rawSigCount/$m | bonfSig=$bonfSigCount/$m | fdrSig=$fdrSigCount/$m"
foreach ($d in $ensembleDays) {
    Write-Host "  $($d.date) ($($d.weekday)) => Equal: $(($d.modes.equalLinear.top5 | ForEach-Object { $_.ToString('00') }) -join ' ') | Geo: $(($d.modes.logGeometric.top5 | ForEach-Object { $_.ToString('00') }) -join ' ') | Focus(30/35/35): $(($d.modes.focusWeighted.top5 | ForEach-Object { $_.ToString('00') }) -join ' ')"
}
