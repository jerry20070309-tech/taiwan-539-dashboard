param(
    [string]$StartMonth = "2022-01",
    [string]$EndMonth = "2026-12",
    [string]$OutDir = "data"
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if (-not (Test-Path $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

$startDt = [datetime]::ParseExact($StartMonth + "-01", "yyyy-MM-dd", $null)
$endDt   = [datetime]::ParseExact($EndMonth + "-01", "yyyy-MM-dd", $null)

$byPeriod = @{}
$cur = $startDt
$monthsFetched = 0
$monthsWithData = 0

Write-Host "Fetching Taiwan Lottery Daily 539 data from $StartMonth to $EndMonth..."

while ($cur -le $endDt) {
    $ym = $cur.ToString("yyyy-MM")
    $url = "https://api.taiwanlottery.com/TLCAPIWeB/Lottery/Daily539Result?period&month=$ym&pageSize=40"
    try {
        $resp = Invoke-RestMethod -Uri $url -TimeoutSec 15 -Headers @{ "User-Agent" = "Mozilla/5.0" }
        $monthsFetched++
        if ($resp -and $resp.content -and $resp.content.daily539Res) {
            $items = @($resp.content.daily539Res)
            if ($items.Count -gt 0) {
                $monthsWithData++
                foreach ($item in $items) {
                    $p = [int64]$item.period
                    $nums = @($item.drawNumberSize | ForEach-Object { [int]$_ })
                    $appear = @($item.drawNumberAppear | ForEach-Object { [int]$_ })
                    if ($nums.Count -ne 5) { continue }
                    $uniq = @($nums | Select-Object -Unique)
                    if ($uniq.Count -ne 5) { continue }
                    $invalid = @($nums | Where-Object { $_ -lt 1 -or $_ -gt 39 })
                    if ($invalid.Count -gt 0) { continue }

                    $dt = [datetime]::Parse($item.lotteryDate)
                    $day = $dt.Day
                    $weekOfMonth = if ($day -le 7) { 1 } elseif ($day -le 14) { 2 } elseif ($day -le 21) { 3 } else { 4 }

                    $byPeriod[$p] = [pscustomobject]@{
                        period      = $p
                        date        = $dt.ToString("yyyy-MM-dd")
                        year        = $dt.Year
                        month       = $dt.Month
                        day         = $day
                        yearMonth   = $dt.ToString("yyyy-MM")
                        weekOfMonth = $weekOfMonth
                        dayOfWeek   = [int]$dt.DayOfWeek  # 0=Sun, 1=Mon ... 6=Sat
                        nums        = $nums
                        appearOrder = $appear
                        sellAmount  = $item.sellAmount
                        jackpotWins = if ($item.d539JackpotAssign) { $item.d539JackpotAssign.winnerCount } else { 0 }
                    }
                }
            }
        }
    } catch {
        Write-Warning "Failed month ${ym}: $($_.Exception.Message)"
    }
    $cur = $cur.AddMonths(1)
    Start-Sleep -Milliseconds 80
}

$sorted = @($byPeriod.Values | Sort-Object period)

if ($sorted.Count -eq 0) {
    throw "No Daily 539 records fetched. Check network connectivity or API availability."
}

$jsonPath = Join-Path $OutDir "daily539.json"
$csvPath  = Join-Path $OutDir "daily539.csv"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$jsonText = $sorted | ConvertTo-Json -Depth 4
[System.IO.File]::WriteAllText((Join-Path (Get-Location) $jsonPath), $jsonText, $utf8NoBom)

$csvLines = New-Object System.Collections.Generic.List[string]
$csvLines.Add("period,date,yearMonth,weekOfMonth,dayOfWeek,n1,n2,n3,n4,n5,sum,oddCount,sellAmount,jackpotWins")
foreach ($r in $sorted) {
    $sum = 0
    $odd = 0
    foreach ($n in $r.nums) {
        $sum += $n
        if (($n % 2) -eq 1) { $odd++ }
    }
    $csvLines.Add("$($r.period),$($r.date),$($r.yearMonth),$($r.weekOfMonth),$($r.dayOfWeek),$($r.nums[0]),$($r.nums[1]),$($r.nums[2]),$($r.nums[3]),$($r.nums[4]),$sum,$odd,$($r.sellAmount),$($r.jackpotWins)")
}
[System.IO.File]::WriteAllText((Join-Path (Get-Location) $csvPath), ($csvLines -join "`r`n"), $utf8NoBom)

Write-Host "Done! Months queried: $monthsFetched (with data: $monthsWithData)"
Write-Host "Total valid draws: $($sorted.Count) ($($sorted[0].date) to $($sorted[$sorted.Count - 1].date))"
Write-Host "Saved JSON: $jsonPath"
Write-Host "Saved CSV : $csvPath"
