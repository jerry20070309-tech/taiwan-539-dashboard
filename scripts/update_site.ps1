param(
    [switch]$Fast,
    [switch]$SkipFetch
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Push-Location $root

try {
    $dataPath = "data/daily539.json"
    if (-not $SkipFetch) {
        $now = Get-Date
        if ($Fast -and (Test-Path $dataPath)) {
            # Incremental fast sync: only fetch last 2 months + current month and merge into existing dataset
            $existing = Get-Content -Path $dataPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $byPeriod = @{}
            foreach ($item in $existing) { $byPeriod[[int64]$item.period] = $item }

            $startProbe = $now.AddMonths(-2)
            $endProbe   = $now.AddMonths(1)
            $cur = [datetime]::new($startProbe.Year, $startProbe.Month, 1)
            $newCount = 0

            while ($cur -le $endProbe) {
                $ym = $cur.ToString("yyyy-MM")
                $url = "https://api.taiwanlottery.com/TLCAPIWeB/Lottery/Daily539Result?period&month=$ym&pageSize=40"
                try {
                    $resp = Invoke-RestMethod -Uri $url -TimeoutSec 10 -Headers @{ "User-Agent" = "Mozilla/5.0" }
                    if ($resp -and $resp.content -and $resp.content.daily539Res) {
                        foreach ($item in @($resp.content.daily539Res)) {
                            $p = [int64]$item.period
                            $nums = @($item.drawNumberSize | ForEach-Object { [int]$_ })
                            $appear = @($item.drawNumberAppear | ForEach-Object { [int]$_ })
                            if ($nums.Count -ne 5) { continue }
                            $dt = [datetime]::Parse($item.lotteryDate)
                            $day = $dt.Day
                            $w = if ($day -le 7) { 1 } elseif ($day -le 14) { 2 } elseif ($day -le 21) { 3 } else { 4 }
                            if (-not $byPeriod.ContainsKey($p)) { $newCount++ }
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
                    Write-Warning "Fast fetch skipped ${ym}: $($_.Exception.Message)"
                }
                $cur = $cur.AddMonths(1)
            }

            $sorted = @($byPeriod.Values | Sort-Object period)
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::WriteAllText((Join-Path $root $dataPath), ($sorted | ConvertTo-Json -Depth 4), $utf8NoBom)
            Write-Host "Fast sync complete. Added $newCount new draws (Total: $($sorted.Count))."
        } else {
            $endYm = $now.AddMonths(1).ToString("yyyy-MM")
            & powershell -ExecutionPolicy Bypass -File ".agents/skills/lottery-539-verifier/scripts/fetch_539.ps1" -StartMonth "2014-01" -EndMonth $endYm
        }
    }

    # Refresh dynamic verify summary & combo gate when new draws arrive or files missing
    if ((-not $Fast) -or (-not (Test-Path "data/verify_summary.json")) -or ($newCount -gt 0)) {
        & powershell -ExecutionPolicy Bypass -File ".agents/skills/lottery-539-verifier/scripts/verify_539.ps1" -MonteCarloRuns 200 | Out-Null
    }
    if ((-not $Fast) -or (-not (Test-Path "data/combo_structure_gate.json")) -or ($newCount -gt 0)) {
        & powershell -ExecutionPolicy Bypass -File "scripts/test_combo_structure.ps1" | Out-Null
    }

    # Run 5 specialist subagent scripts when new draws arrived or on full update (or if ensemble missing)
    $ensFile = "data/agent_results/ensemble.json"
    if ((-not $Fast) -or (-not (Test-Path $ensFile)) -or ($newCount -gt 0)) {
        $agentScripts = @(
            "scripts/agents/agent1_appear_markov.ps1",
            "scripts/agents/agent2_monthly_cycle.ps1",
            "scripts/agents/agent3_tail_zone.ps1",
            "scripts/agents/agent4_gap_hazard.ps1",
            "scripts/agents/agent5_graph_drag.ps1"
        )
        foreach ($as in $agentScripts) {
            if (Test-Path $as) {
                & powershell -ExecutionPolicy Bypass -File $as | Out-Null
            }
        }
        if (Test-Path "scripts/merge_agents_ensemble.ps1") {
            & powershell -ExecutionPolicy Bypass -File "scripts/merge_agents_ensemble.ps1" | Out-Null
        }
    }

    if ((-not $Fast) -or (-not (Test-Path "data/advanced_models.json")) -or ($newCount -gt 0)) {
        if (Test-Path "scripts/advanced_models_539.ps1") {
            & powershell -ExecutionPolicy Bypass -File "scripts/advanced_models_539.ps1" | Out-Null
        }
    }
    if ((-not $Fast) -or (-not (Test-Path "results/goal_prev_draw_suite.json")) -or ($newCount -gt 0)) {
        if (Test-Path "scripts/goal_deep_prev_backtest.ps1") {
            & powershell -ExecutionPolicy Bypass -File "scripts/goal_deep_prev_backtest.ps1" | Out-Null
        }
    }

    & powershell -ExecutionPolicy Bypass -File "scripts/build_forecast_data.ps1"
    Write-Host "Website data successfully updated at $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))."
} finally {
    Pop-Location
}
