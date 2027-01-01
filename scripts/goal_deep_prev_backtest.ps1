param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutJsonPath = "results/goal_prev_draw_suite.json",
    [string]$OutReportPath = "reports/539-goal-prev-draw-suite.md",
    [int]$Warmup = 300
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Quick live check against Taiwan Lottery official API for any newly published draw
$raw = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$byPeriod = @{}
foreach ($item in @($raw)) { $byPeriod[[int64]$item.period] = $item }
$now = Get-Date
$ymNow = $now.ToString("yyyy-MM")
$added = 0
try {
    $url = "https://api.taiwanlottery.com/TLCAPIWeB/Lottery/Daily539Result?period&month=$ymNow&pageSize=40"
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
            if (-not $byPeriod.ContainsKey($p)) { $added++ }
            $byPeriod[$p] = [pscustomobject]@{
                period = $p; date = $dt.ToString("yyyy-MM-dd"); year = $dt.Year
                month = $dt.Month; day = $day; yearMonth = $dt.ToString("yyyy-MM")
                weekOfMonth = $w; dayOfWeek = [int]$dt.DayOfWeek
                nums = $nums; appearOrder = $appear
                sellAmount = $item.sellAmount
                jackpotWins = if ($item.d539JackpotAssign) { $item.d539JackpotAssign.winnerCount } else { 0 }
            }
        }
    }
} catch {
    Write-Warning "API live check skipped: $($_.Exception.Message)"
}
$allDraws = @($byPeriod.Values | Sort-Object period)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
if ($added -gt 0) {
    [System.IO.File]::WriteAllText((Join-Path (Get-Location) $DataPath), ($allDraws | ConvertTo-Json -Depth 4), $utf8NoBom)
    Write-Host "Synced $added new official draw(s)!"
}

$nDraws = $allDraws.Count
$periods  = New-Object 'long[]' $nDraws
$dates    = New-Object 'string[]' $nDraws
$years    = New-Object 'int[]' $nDraws
$flatNums = New-Object 'int[]' ($nDraws * 5)
$flatApp  = New-Object 'int[]' ($nDraws * 5)

for ($i = 0; $i -lt $nDraws; $i++) {
    $d = $allDraws[$i]
    $periods[$i] = [long]$d.period
    $dates[$i]   = [string]$d.date
    $years[$i]   = [int]$d.year
    for ($k = 0; $k -lt 5; $k++) {
        $flatNums[$i * 5 + $k] = [int]$d.nums[$k]
        $flatApp[$i * 5 + $k]  = if ($d.appearOrder -and $d.appearOrder.Count -eq 5) { [int]$d.appearOrder[$k] } else { [int]$d.nums[$k] }
    }
}

$csCode = @"
using System;
using System.Collections.Generic;

public class GoalPrevDrawSuiteEngine
{
    public const int N_BALLS = 39;
    public const double THEO_MEAN = 25.0 / 39.0;
    public const double THEO_VAR = (25.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0);
    public static readonly double THEO_SD = Math.Sqrt(THEO_VAR);
    public const double THEO_P = 5.0 / 39.0;
    public static readonly int[] PRIZE_MAP = new int[] { 0, 0, 50, 300, 20000, 8000000 };

    public static double Erfc(double x)
    {
        double z = Math.Abs(x);
        double t = 1.0 / (1.0 + 0.5 * z);
        double r = t * Math.Exp(-z * z - 1.26551223 + t * (1.00002368 + t * (0.37409196 +
            t * (0.09678418 + t * (-0.18628806 + t * (0.27886807 + t * (-1.13520398 +
            t * (1.48851587 + t * (-0.82215223 + t * 0.17087277)))))))));
        return x >= 0.0 ? r : 2.0 - r;
    }

    public static double NormalTwoSidedP(double z) { return Erfc(Math.Abs(z) / Math.Sqrt(2.0)); }

    public static double[] BhFdr(double[] pvals)
    {
        int m = pvals.Length;
        int[] idx = new int[m];
        for (int i = 0; i < m; i++) idx[i] = i;
        Array.Sort(idx, delegate(int a, int b) { return pvals[a].CompareTo(pvals[b]); });
        double[] q = new double[m];
        double prev = 1.0;
        for (int r = m; r >= 1; r--)
        {
            int oi = idx[r - 1];
            double val = Math.Min(prev, pvals[oi] * (double)m / (double)r);
            if (val > 1.0) val = 1.0;
            if (val < 0.0) val = 0.0;
            q[oi] = val;
            prev = val;
        }
        return q;
    }

    public static int[] Top5(double[] scores)
    {
        int[] idx = new int[N_BALLS];
        for (int i = 0; i < N_BALLS; i++) idx[i] = i;
        Array.Sort(idx, delegate(int a, int b)
        {
            int c = scores[b].CompareTo(scores[a]);
            return c != 0 ? c : a.CompareTo(b);
        });
        int[] top = new int[5];
        for (int k = 0; k < 5; k++) top[k] = idx[k] + 1;
        Array.Sort(top);
        return top;
    }

    public static Dictionary<string, object> RunSuite(
        long[] periods, string[] dates, int[] years, int[] flatNums, int[] flatApp, int nDraws, int warmup)
    {
        // 42 Strictly Causal Previous-Draw Strategies across 6 Families:
        // Group A (0..7): Exact Lag Repeats (Lag 1,2,3,4,5,6,12,26)
        // Group B (8..15): Conditional Lag Drag Top-5 (Lag 1,2,3,4,5,6,12,26)
        // Group C (16..24): Geometric / Arithmetic / Modular Transforms
        //   16: Lag-1 Neighbor ±1
        //   17: Lag-1 Neighbor ±2
        //   18: Lag-1 Mirror (40-x)
        //   19: Lag-1 Same-Tail Extension
        //   20: Lag-1 Pairwise Trigger ("雙星拖牌" - all C(5,2)=10 prev pairs -> next ball!)
        //   21: Lag-1 Co-Occurrence Lift Top-5
        //   22: Appear-Order Pos-1 & Pos-5 Drag ("落球第1球/第5球拖牌")
        //   23: Sum Mean-Reversion (PrevSum>105->Low Hot, <95->High Hot, else Mid Hot)
        //   24: Lag-1/2/3/6 Multi-Lag Decay Drag (0.40/0.25/0.15/0.20)
        // Group D (25..32): Rolling Window Hot Momentum (W = 3,5,10,20,30,50,100,200)
        // Group E (33..38): Rolling Window Cold / Omission Reversion (W = 10,20,30,50,100 + Longest Gap)
        // Group F (39..41): Adaptive Online Meta-Rules (Zero-Leakage Selector over strategies 0..38)
        //   39: Rolling 78-Draw Best Strategy Selector
        //   40: Rolling 316-Draw Best Strategy Selector
        //   41: Online Hedge MWU Vote-Weighted Ensemble over all 39 Base Strategies

        const int N_BASE = 39;
        const int S = 42;
        int[] lagList = new int[] { 1, 2, 3, 4, 5, 6, 12, 26 };
        int[] hotWin  = new int[] { 3, 5, 10, 20, 30, 50, 100, 200 };
        int[] coldWin = new int[] { 10, 20, 30, 50, 100 };

        string[] ids = new string[S];
        string[] names = new string[S];
        string[] groups = new string[S];

        for (int i = 0; i < 8; i++)
        {
            ids[i] = "repeat_lag" + lagList[i];
            names[i] = string.Format("前 {0} 期原封照抄 (Lag-{0} Repeat)", lagList[i]);
            groups[i] = "A.跨期連莊";

            ids[8 + i] = "drag_lag" + lagList[i];
            names[8 + i] = string.Format("前 {0} 期歷史條件拖牌 (Lag-{0} Drag)", lagList[i]);
            groups[8 + i] = "B.條件拖牌";
        }

        ids[16] = "neighbor_pm1";     names[16] = "上期左右鄰號 (±1)";                  groups[16] = "C.幾何/雙星/落球";
        ids[17] = "neighbor_pm2";     names[17] = "上期次鄰號 (±2)";                    groups[17] = "C.幾何/雙星/落球";
        ids[18] = "mirror_40x";       names[18] = "上期鏡像對稱號 (40−x)";              groups[18] = "C.幾何/雙星/落球";
        ids[19] = "same_tail_lag1";   names[19] = "上期同尾數延伸";                     groups[19] = "C.幾何/雙星/落球";
        ids[20] = "pair_drag_lag1";   names[20] = "上期雙星合拖牌 (C(5,2)=10組雙號拖)";  groups[20] = "C.幾何/雙星/落球";
        ids[21] = "cooccur_lag1";     names[21] = "上期強共現球對關聯";                 groups[21] = "C.幾何/雙星/落球";
        ids[22] = "appear_pos15_drag";names[22] = "落球序首尾球拖牌 (第1球+第5球)";      groups[22] = "C.幾何/雙星/落球";
        ids[23] = "sum_reversion";    names[23] = "上期和值高低均值回歸";               groups[23] = "C.幾何/雙星/落球";
        ids[24] = "multilag_1236";    names[24] = "多階衰減拖牌 (Lag-1/2/3/6)";         groups[24] = "C.幾何/雙星/落球";

        for (int i = 0; i < 8; i++)
        {
            ids[25 + i] = "hot_w" + hotWin[i];
            names[25 + i] = string.Format("近 {0} 期熱門動能 Top-5", hotWin[i]);
            groups[25 + i] = "D.滾動熱號";
        }
        for (int i = 0; i < 5; i++)
        {
            ids[33 + i] = "cold_w" + coldWin[i];
            names[33 + i] = string.Format("近 {0} 期低頻冷號回補 Top-5", coldWin[i]);
            groups[33 + i] = "E.滾動冷號/遺漏";
        }
        ids[38] = "longest_gap";      names[38] = "最久未開遺漏期數 Top-5";             groups[38] = "E.滾動冷號/遺漏";
        ids[39] = "meta_roll78";      names[39] = "動態自適應：近 78 期最強前開規則";    groups[39] = "F.自適應元策略";
        ids[40] = "meta_roll316";     names[40] = "動態自適應：近 316 期最強前開規則";   groups[40] = "F.自適應元策略";
        ids[41] = "meta_hedge_39";    names[41] = "線上 Hedge 權重集成 (39 規則投票)";   groups[41] = "F.自適應元策略";

        bool[,] yBin = new bool[nDraws, N_BALLS];
        int[,] prefCnt = new int[nDraws + 1, N_BALLS]; // prefix sums for O(1) rolling window counts!
        for (int t = 0; t < nDraws; t++)
        {
            for (int j = 0; j < N_BALLS; j++) prefCnt[t + 1, j] = prefCnt[t, j];
            for (int k = 0; k < 5; k++)
            {
                int b = flatNums[t * 5 + k] - 1;
                yBin[t, b] = true;
                prefCnt[t + 1, b]++;
            }
        }

        // Causal transition tables
        double[, ,] lagMat = new double[8, N_BALLS, N_BALLS];
        double[,] lagDen = new double[8, N_BALLS];
        double[,] coMat = new double[N_BALLS, N_BALLS];
        double[,] pos1Mat = new double[N_BALLS, N_BALLS];
        double[] pos1Den = new double[N_BALLS];
        double[,] pos5Mat = new double[N_BALLS, N_BALLS];
        double[] pos5Den = new double[N_BALLS];

        // Pairwise trigger table: 741 unordered pairs (a<b) -> 39 next balls
        int[,] pairIdMap = new int[N_BALLS, N_BALLS];
        int pCounter = 0;
        for (int a = 0; a < N_BALLS; a++)
            for (int b = a + 1; b < N_BALLS; b++)
                pairIdMap[a, b] = pCounter++;
        double[,] pairDragMat = new double[741, N_BALLS];
        double[] pairDragDen = new double[741];

        int[] lastSeen = new int[N_BALLS];
        for (int j = 0; j < N_BALLS; j++) lastSeen[j] = -1;

        int evalN = nDraws - warmup;
        int[,] hitHist = new int[S, evalN];
        int[] totHits = new int[S];
        int[,] stars = new int[S, 4];
        long[] totPrize = new long[S];

        // Calendar year tracking: 2015..2026 (12 complete calendar years)
        const int YR_BASE = 2015;
        const int N_YRS = 12;
        int[,] yrHits = new int[S, N_YRS];
        int[] yrDraws = new int[N_YRS];

        // Online Hedge weights over 39 base rules
        double[] hedgeW = new double[N_BASE];
        for (int i = 0; i < N_BASE; i++) hedgeW[i] = 1.0 / N_BASE;

        // Recent 20-draw ledger
        int ledgerStart = nDraws - 20;
        List<object> ledger = new List<object>();
        int[][] nextPicks = new int[S][];

        for (int t = 0; t <= nDraws; t++)
        {
            if (t >= warmup)
            {
                int ei = t - warmup;
                int[][] picks = new int[S][];

                // Group A & B: Lag repeats & conditional drags
                double[, ] lagScores = new double[8, N_BALLS];
                for (int li = 0; li < 8; li++)
                {
                    int L = lagList[li];
                    picks[li] = new int[5];
                    for (int k = 0; k < 5; k++) picks[li][k] = flatNums[(t - L) * 5 + k];
                    Array.Sort(picks[li]);

                    double[] sc = new double[N_BALLS];
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        double acc = 0.0;
                        for (int k = 0; k < 5; k++)
                        {
                            int pb = flatNums[(t - L) * 5 + k] - 1;
                            acc += (lagMat[li, pb, j] + 10.0 * THEO_P) / (lagDen[li, pb] + 10.0);
                        }
                        sc[j] = acc / 5.0;
                        lagScores[li, j] = sc[j];
                    }
                    picks[8 + li] = Top5(sc);
                }

                // 16: Neighbor ±1
                {
                    double[] sc = new double[N_BALLS];
                    for (int k = 0; k < 5; k++)
                    {
                        int b = flatNums[(t - 1) * 5 + k] - 1;
                        if (b - 1 >= 0) sc[b - 1] += 10.0;
                        if (b + 1 < N_BALLS) sc[b + 1] += 10.0;
                    }
                    for (int j = 0; j < N_BALLS; j++) sc[j] += (double)prefCnt[t, j] / t;
                    picks[16] = Top5(sc);
                }
                // 17: Neighbor ±2
                {
                    double[] sc = new double[N_BALLS];
                    for (int k = 0; k < 5; k++)
                    {
                        int b = flatNums[(t - 1) * 5 + k] - 1;
                        if (b - 2 >= 0) sc[b - 2] += 10.0;
                        if (b + 2 < N_BALLS) sc[b + 2] += 10.0;
                    }
                    for (int j = 0; j < N_BALLS; j++) sc[j] += (double)prefCnt[t, j] / t;
                    picks[17] = Top5(sc);
                }
                // 18: Mirror (40 - x)
                {
                    picks[18] = new int[5];
                    for (int k = 0; k < 5; k++) picks[18][k] = 40 - flatNums[(t - 1) * 5 + k];
                    Array.Sort(picks[18]);
                }
                // 19: Same-Tail Extension
                {
                    bool[] pTails = new bool[10];
                    bool[] inP = new bool[N_BALLS];
                    for (int k = 0; k < 5; k++)
                    {
                        int v = flatNums[(t - 1) * 5 + k];
                        pTails[v % 10] = true;
                        inP[v - 1] = true;
                    }
                    double[] sc = new double[N_BALLS];
                    for (int j = 0; j < N_BALLS; j++)
                        sc[j] = (pTails[(j + 1) % 10] ? (inP[j] ? 5.0 : 10.0) : 0.0) + (double)prefCnt[t, j] / t;
                    picks[19] = Top5(sc);
                }
                // 20: Pairwise Trigger ("雙星合拖牌": 10 pairs from Draw t-1 -> next ball)
                {
                    double[] sc = new double[N_BALLS];
                    for (int a = 0; a < 5; a++)
                    {
                        int ba = flatNums[(t - 1) * 5 + a] - 1;
                        for (int b = a + 1; b < 5; b++)
                        {
                            int bb = flatNums[(t - 1) * 5 + b] - 1;
                            int pid = pairIdMap[Math.Min(ba, bb), Math.Max(ba, bb)];
                            double den = pairDragDen[pid] + 6.0;
                            for (int j = 0; j < N_BALLS; j++)
                                sc[j] += (pairDragMat[pid, j] + 6.0 * THEO_P) / den;
                        }
                    }
                    picks[20] = Top5(sc);
                }
                // 21: Lag-1 Co-Occurrence Lift
                {
                    double[] sc = new double[N_BALLS];
                    double baseCo = 4.0 / 38.0;
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        double acc = 0.0;
                        for (int k = 0; k < 5; k++)
                        {
                            int pb = flatNums[(t - 1) * 5 + k] - 1;
                            acc += (pb == j) ? baseCo : (coMat[pb, j] + 10.0 * baseCo) / (prefCnt[t, pb] + 10.0);
                        }
                        sc[j] = acc / 5.0;
                    }
                    picks[21] = Top5(sc);
                }
                // 22: Appear-Order Pos-1 & Pos-5 Drag
                {
                    int a1 = flatApp[(t - 1) * 5 + 0] - 1;
                    int a5 = flatApp[(t - 1) * 5 + 4] - 1;
                    double[] sc = new double[N_BALLS];
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        double p1 = (pos1Mat[a1, j] + 10.0 * THEO_P) / (pos1Den[a1] + 10.0);
                        double p5 = (pos5Mat[a5, j] + 10.0 * THEO_P) / (pos5Den[a5] + 10.0);
                        sc[j] = 0.5 * p1 + 0.5 * p5;
                    }
                    picks[22] = Top5(sc);
                }
                // 23: Sum Mean-Reversion (PrevSum>105->Low 1-19 Hot, <95->High 20-39 Hot, else Mid 10-29 Hot)
                {
                    int pSum = 0;
                    for (int k = 0; k < 5; k++) pSum += flatNums[(t - 1) * 5 + k];
                    int lo = pSum > 105 ? 0 : (pSum < 95 ? 19 : 9);
                    int hi = pSum > 105 ? 18 : (pSum < 95 ? 38 : 28);
                    double[] sc = new double[N_BALLS];
                    for (int j = lo; j <= hi; j++)
                        sc[j] = 10.0 + (prefCnt[t, j] - prefCnt[t - 30, j]) + 0.001 * prefCnt[t, j];
                    picks[23] = Top5(sc);
                }
                // 24: Multi-Lag Decay Drag (Lag-1:0.40, Lag-2:0.25, Lag-3:0.15, Lag-6:0.20)
                {
                    double[] sc = new double[N_BALLS];
                    for (int j = 0; j < N_BALLS; j++)
                        sc[j] = 0.40 * lagScores[0, j] + 0.25 * lagScores[1, j] + 0.15 * lagScores[2, j] + 0.20 * lagScores[5, j];
                    picks[24] = Top5(sc);
                }

                // Group D (25..32): Rolling Hot Windows
                for (int i = 0; i < 8; i++)
                {
                    int W = hotWin[i];
                    double[] sc = new double[N_BALLS];
                    for (int j = 0; j < N_BALLS; j++)
                        sc[j] = (prefCnt[t, j] - prefCnt[t - W, j]) + 0.0001 * prefCnt[t, j];
                    picks[25 + i] = Top5(sc);
                }
                // Group E (33..37): Rolling Cold Windows
                for (int i = 0; i < 5; i++)
                {
                    int W = coldWin[i];
                    double[] sc = new double[N_BALLS];
                    for (int j = 0; j < N_BALLS; j++)
                        sc[j] = -(prefCnt[t, j] - prefCnt[t - W, j]) - 0.0001 * prefCnt[t, j];
                    picks[33 + i] = Top5(sc);
                }
                // 38: Longest Gap
                {
                    double[] sc = new double[N_BALLS];
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        int g = lastSeen[j] < 0 ? t : (t - lastSeen[j]);
                        sc[j] = (double)g - 0.0001 * prefCnt[t, j];
                    }
                    picks[38] = Top5(sc);
                }

                // Group F (39..41): Adaptive Online Meta-Rules (STRICTLY using past ei' < ei!)
                // 39: Rolling 78-draw best base rule
                int best78 = 24, best316 = 24;
                if (ei >= 10)
                {
                    int s78 = Math.Max(0, ei - 78);
                    int maxH78 = -1;
                    for (int m = 0; m < N_BASE; m++)
                    {
                        int sh = 0;
                        for (int q = s78; q < ei; q++) sh += hitHist[m, q];
                        if (sh > maxH78) { maxH78 = sh; best78 = m; }
                    }
                    int s316 = Math.Max(0, ei - 316);
                    int maxH316 = -1;
                    for (int m = 0; m < N_BASE; m++)
                    {
                        int sh = 0;
                        for (int q = s316; q < ei; q++) sh += hitHist[m, q];
                        if (sh > maxH316) { maxH316 = sh; best316 = m; }
                    }
                }
                picks[39] = picks[best78];
                picks[40] = picks[best316];

                // 41: Online Hedge MWU Vote-Weighted Ensemble over all 39 Base Rules
                {
                    double[] vote = new double[N_BALLS];
                    for (int m = 0; m < N_BASE; m++)
                        for (int k = 0; k < 5; k++) vote[picks[m][k] - 1] += hedgeW[m];
                    picks[41] = Top5(vote);
                }

                if (t == nDraws)
                {
                    for (int s = 0; s < S; s++) nextPicks[s] = picks[s];
                    break;
                }

                // Score draw t strictly out-of-sample
                int yrIdx = years[t] - YR_BASE;
                if (yrIdx >= 0 && yrIdx < N_YRS) yrDraws[yrIdx]++;

                int[] curHits = new int[S];
                for (int s = 0; s < S; s++)
                {
                    int h = 0;
                    for (int k = 0; k < 5; k++) if (yBin[t, picks[s][k] - 1]) h++;
                    curHits[s] = h;
                    hitHist[s, ei] = h;
                    totHits[s] += h;
                    if (h >= 2) { stars[s, h - 2]++; totPrize[s] += PRIZE_MAP[h]; }
                    if (yrIdx >= 0 && yrIdx < N_YRS) yrHits[s, yrIdx] += h;
                }

                // Update Hedge weights AFTER observing draw t outcomes
                double wSum = 0.0;
                for (int m = 0; m < N_BASE; m++)
                {
                    hedgeW[m] *= Math.Exp(0.08 * (curHits[m] - THEO_MEAN));
                    if (hedgeW[m] < 1e-4) hedgeW[m] = 1e-4;
                    wSum += hedgeW[m];
                }
                for (int m = 0; m < N_BASE; m++) hedgeW[m] /= wSum;

                if (t >= ledgerStart)
                {
                    int[] act = new int[5];
                    for (int k = 0; k < 5; k++) act[k] = flatNums[t * 5 + k];
                    Dictionary<string, object> row = new Dictionary<string, object>();
                    row["period"] = periods[t];
                    row["date"] = dates[t];
                    row["actual"] = act;
                    row["pairDragPick"] = picks[20];
                    row["pairDragHits"] = curHits[20];
                    row["lag6DragPick"] = picks[13];
                    row["lag6DragHits"] = curHits[13];
                    row["hot10Pick"] = picks[27];
                    row["hot10Hits"] = curHits[27];
                    row["coldGapPick"] = picks[38];
                    row["coldGapHits"] = curHits[38];
                    row["hedgePick"] = picks[41];
                    row["hedgeHits"] = curHits[41];
                    ledger.Add(row);
                }
            }

            if (t == nDraws) break;

            // Update causal tables with draw t outcomes
            for (int k = 0; k < 5; k++)
            {
                int b = flatNums[t * 5 + k] - 1;
                lastSeen[b] = t;
                for (int k2 = 0; k2 < 5; k2++)
                    if (k != k2) coMat[b, flatNums[t * 5 + k2] - 1] += 1.0;
            }
            for (int li = 0; li < 8; li++)
            {
                int L = lagList[li];
                if (t >= L)
                {
                    for (int k = 0; k < 5; k++)
                    {
                        int pb = flatNums[(t - L) * 5 + k] - 1;
                        lagDen[li, pb] += 1.0;
                        for (int k2 = 0; k2 < 5; k2++) lagMat[li, pb, flatNums[t * 5 + k2] - 1] += 1.0;
                    }
                }
            }
            if (t >= 1)
            {
                // Pairwise drag update
                for (int a = 0; a < 5; a++)
                {
                    int ba = flatNums[(t - 1) * 5 + a] - 1;
                    for (int b = a + 1; b < 5; b++)
                    {
                        int bb = flatNums[(t - 1) * 5 + b] - 1;
                        int pid = pairIdMap[Math.Min(ba, bb), Math.Max(ba, bb)];
                        pairDragDen[pid] += 1.0;
                        for (int k = 0; k < 5; k++) pairDragMat[pid, flatNums[t * 5 + k] - 1] += 1.0;
                    }
                }
                // Appear-order Pos-1 and Pos-5 update
                int p1b = flatApp[(t - 1) * 5 + 0] - 1;
                int p5b = flatApp[(t - 1) * 5 + 4] - 1;
                pos1Den[p1b] += 1.0;
                pos5Den[p5b] += 1.0;
                for (int k = 0; k < 5; k++)
                {
                    int cb = flatNums[t * 5 + k] - 1;
                    pos1Mat[p1b, cb] += 1.0;
                    pos5Mat[p5b, cb] += 1.0;
                }
            }
        }

        double[] pVals = new double[S];
        double[] zVals = new double[S];
        for (int s = 0; s < S; s++)
        {
            double avg = (double)totHits[s] / evalN;
            zVals[s] = (avg - THEO_MEAN) / (THEO_SD / Math.Sqrt(evalN));
            pVals[s] = NormalTwoSidedP(zVals[s]);
        }
        double[] qVals = BhFdr(pVals);

        // 1,000-run Monte Carlo Random Baseline over exact evalN draws
        Random rng = new Random(20270102);
        int[] deck = new int[N_BALLS];
        for (int j = 0; j < N_BALLS; j++) deck[j] = j;
        const int MC = 1000;
        double mcAvgH = 0.0, mcWin2 = 0.0, mcRoiNoJp = 0.0;
        for (int r = 0; r < MC; r++)
        {
            int th = 0, w2 = 0; long pNoJp = 0;
            for (int t = warmup; t < nDraws; t++)
            {
                int h = 0;
                for (int k = 0; k < 5; k++)
                {
                    int sw = rng.Next(k, N_BALLS);
                    int tmp = deck[k]; deck[k] = deck[sw]; deck[sw] = tmp;
                    if (yBin[t, deck[k]]) h++;
                }
                th += h;
                if (h >= 2) { w2++; if (h < 5) pNoJp += PRIZE_MAP[h]; }
            }
            mcAvgH += (double)th / evalN;
            mcWin2 += 100.0 * w2 / evalN;
            mcRoiNoJp += 100.0 * (pNoJp - evalN * 50.0) / (evalN * 50.0);
        }

        List<object> stratList = new List<object>();
        int rawSig = 0, bonfSig = 0, fdrSig = 0, maxBeatYrs = 0;
        for (int s = 0; s < S; s++)
        {
            if (pVals[s] < 0.05) rawSig++;
            if (pVals[s] < (0.05 / S)) bonfSig++;
            if (qVals[s] < 0.05) fdrSig++;

            int beatYrs = 0;
            for (int yi = 0; yi < N_YRS; yi++)
                if (yrDraws[yi] > 0 && ((double)yrHits[s, yi] / yrDraws[yi]) > THEO_MEAN) beatYrs++;
            if (beatYrs > maxBeatYrs) maxBeatYrs = beatYrs;

            double avg = (double)totHits[s] / evalN;
            int w2Cnt = stars[s, 0] + stars[s, 1] + stars[s, 2] + stars[s, 3];
            long cost = (long)evalN * 50L;
            double roi = 100.0 * (totPrize[s] - cost) / (double)cost;

            Dictionary<string, object> so = new Dictionary<string, object>();
            so["id"] = ids[s];
            so["name"] = names[s];
            so["group"] = groups[s];
            so["evalDraws"] = evalN;
            so["avgHits"] = Math.Round(avg, 4);
            so["win2Pct"] = Math.Round(100.0 * w2Cnt / evalN, 2);
            so["zScore"] = Math.Round(zVals[s], 2);
            so["pValue"] = Math.Round(pVals[s], 4);
            so["qValue"] = Math.Round(qVals[s], 4);
            so["beatYearsOf12"] = beatYrs;
            so["h2"] = stars[s, 0];
            so["h3"] = stars[s, 1];
            so["h4"] = stars[s, 2];
            so["h5"] = stars[s, 3];
            so["totalPrize"] = totPrize[s];
            so["totalCost"] = cost;
            so["roiPct"] = Math.Round(roi, 2);
            so["nextPick"] = nextPicks[s];
            stratList.Add(so);
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["totalDraws"] = nDraws;
        res["warmup"] = warmup;
        res["evalDraws"] = evalN;
        res["evalStartDate"] = dates[warmup];
        res["evalEndDate"] = dates[nDraws - 1];
        res["strategyCount"] = S;
        res["theoAvgHits"] = Math.Round(THEO_MEAN, 4);
        res["theoWin2Pct"] = 11.40;
        res["theoRoiWithJp"] = -44.16;
        res["theoRoiNoJp"] = -71.95;
        res["mcAvgHits"] = Math.Round(mcAvgH / MC, 4);
        res["mcWin2Pct"] = Math.Round(mcWin2 / MC, 2);
        res["mcRoiNoJp"] = Math.Round(mcRoiNoJp / MC, 2);
        res["rawSig"] = rawSig;
        res["bonfSig"] = bonfSig;
        res["fdrSig"] = fdrSig;
        res["maxBeatYearsOf12"] = maxBeatYrs;
        res["strategies"] = stratList;
        res["recent20Ledger"] = ledger;
        return res;
    }
}
"@

Add-Type -TypeDefinition $csCode -Language CSharp

Write-Host "Running 42-Strategy Deep Previous-Draw Backtest Suite across $nDraws draws (Warmup=$Warmup)..."
$res = [GoalPrevDrawSuiteEngine]::RunSuite($periods, $dates, $years, $flatNums, $flatApp, $nDraws, $Warmup)

$latestDraw = $allDraws[$nDraws - 1]
$latestDt = [datetime]::ParseExact($latestDraw.date, "yyyy-MM-dd", $null)
$nextDt = $latestDt.AddDays(1)
while ($nextDt.DayOfWeek -eq [DayOfWeek]::Sunday) { $nextDt = $nextDt.AddDays(1) }
$dowNames = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$nextDateStr = $nextDt.ToString("yyyy-MM-dd")
$nextDowStr  = $dowNames[[int]$nextDt.DayOfWeek]

$res["generatedAt"] = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
$res["nextDate"] = $nextDateStr
$res["nextWeekday"] = $nextDowStr
$res["latestPeriod"] = $latestDraw.period
$res["latestDate"] = $latestDraw.date
$res["latestNums"] = @($latestDraw.nums | ForEach-Object { [int]$_ })

$outJsonFull = if ([System.IO.Path]::IsPathRooted($OutJsonPath)) { $OutJsonPath } else { Join-Path (Get-Location) $OutJsonPath }
$outDir = Split-Path -Parent $outJsonFull
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
[System.IO.File]::WriteAllText($outJsonFull, ($res | ConvertTo-Json -Depth 8 -Compress), $utf8NoBom)

# Sort strategies by avgHits descending for report presentation
$sortedStrats = @($res["strategies"] | Sort-Object -Property @{Expression={$_["avgHits"]};Descending=$true})

$bt = '`'
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("# 今彩539「前期開獎號碼 42 大規則全景回測」13 年（$($res['evalDraws']) 期）深度實證報告")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("- **回測區間**：$($res['evalStartDate']) ～ $($res['evalEndDate'])（嚴格樣本外 **$($res['evalDraws']) 期**，前 $Warmup 期暖機，每期 1 注 NT`$50，總成本 NT`$$([string]::Format('{0:N0}', $res['evalDraws'] * 50))）")
[void]$sb.AppendLine("- **測試規模**：6 大類共 **42 種純前期開獎推演規則**（跨期連莊、條件拖牌、雙星合拖、落球首尾拖、幾何鄰號/鏡像/同尾、和值回歸、8 種滾動熱號、6 種滾動冷號/遺漏、3 種自適應元策略）")
[void]$sb.AppendLine("- **理論與 1,000 次隨機基準**：理論均中 **0.6410**、2 星+ **11.40%**、含頭獎 ROI **-44.16%**、**不含頭獎理論 ROI 基準 -71.95%**；1,000 次隨機實測均中 **$($res['mcAvgHits'])**、2 星+ **$($res['mcWin2Pct'])%**、不含頭獎均 ROI **$($res['mcRoiNoJp'])%**")
[void]$sb.AppendLine("- **全域多重檢定（42 策略）**：未校正 p < 0.05：**$($res['rawSig'])/42**；Bonferroni（p < 0.00119）：**$($res['bonfSig'])/42**；**BH-FDR（q < 0.05）：$($res['fdrSig'])/42**；12 個完整年度（2015–2026）最高勝出年數：**$($res['maxBeatYearsOf12'])/12 年**")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("## 一、全 42 種前期開獎規則回測排行榜（依均命中排序）")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("| 排名 | 類別 | 策略名稱 | 均中 | 2星+ | z (p) | BH-FDR q | 勝出年數(2015-26) | 2/3/4/5星 | ROI | 下期($nextDateStr)推演 |")
[void]$sb.AppendLine("| :---: | :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |")
$rk = 1
foreach ($st in $sortedStrats) {
    $np = ($st["nextPick"] | ForEach-Object { $_.ToString("00") }) -join " "
    [void]$sb.AppendLine("| $rk | $($st['group']) | **$($st['name'])** | $($st['avgHits']) | $($st['win2Pct'])% | $($st['zScore']) ($($st['pValue'])) | $($st['qValue']) | $($st['beatYearsOf12'])/12 | $($st['h2'])/$($st['h3'])/$($st['h4'])/$($st['h5']) | $($st['roiPct'])% | ${bt}$np${bt} |")
    $rk++
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine("## 二、最近 20 期逐期真實對獎明細（嚴格以當期前開獎號碼推演）")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("| 期別 / 日期 | 真實開獎 | 上期雙星合拖 (中) | Lag-6 拖牌 (中) | 近10期熱號 (中) | 最久遺漏冷號 (中) | 39規則 Hedge 集成 (中) |")
[void]$sb.AppendLine("| :--- | :---: | :---: | :---: | :---: | :---: | :---: |")
foreach ($row in $res["recent20Ledger"]) {
    $act = ($row["actual"] | ForEach-Object { $_.ToString("00") }) -join " "
    $p2  = ($row["pairDragPick"] | ForEach-Object { $_.ToString("00") }) -join " "
    $p6  = ($row["lag6DragPick"] | ForEach-Object { $_.ToString("00") }) -join " "
    $ph  = ($row["hot10Pick"] | ForEach-Object { $_.ToString("00") }) -join " "
    $pc  = ($row["coldGapPick"] | ForEach-Object { $_.ToString("00") }) -join " "
    $pg  = ($row["hedgePick"] | ForEach-Object { $_.ToString("00") }) -join " "
    [void]$sb.AppendLine("| $($row['period']) ($($row['date'])) | ${bt}$act${bt} | ${bt}$p2${bt} ($($row['pairDragHits'])) | ${bt}$p6${bt} ($($row['lag6DragHits'])) | ${bt}$ph${bt} ($($row['hot10Hits'])) | ${bt}$pc${bt} ($($row['coldGapHits'])) | ${bt}$pg${bt} ($($row['hedgeHits'])) |")
}

$outRepFull = if ([System.IO.Path]::IsPathRooted($OutReportPath)) { $OutReportPath } else { Join-Path (Get-Location) $OutReportPath }
[System.IO.File]::WriteAllText($outRepFull, $sb.ToString(), $utf8NoBom)

Write-Host ("42-Strategy Suite Complete! Eval={0} draws ({1}..{2}) | MC Avg={3}, NoJpROI={4}%" -f $res['evalDraws'], $res['evalStartDate'], $res['evalEndDate'], $res['mcAvgHits'], $res['mcRoiNoJp'])
Write-Host ("Multiple Testing (42 strategies): rawSig={0}/42 | bonfSig={1}/42 | fdrSig={2}/42 | maxBeatYears={3}/12" -f $res['rawSig'], $res['bonfSig'], $res['fdrSig'], $res['maxBeatYearsOf12'])
Write-Host "Top 8 by AvgHits:"
for ($i = 0; $i -lt 8; $i++) {
    $st = $sortedStrats[$i]
    $np = ($st["nextPick"] | ForEach-Object { $_.ToString("00") }) -join ","
    Write-Host ("  #{0} {1,-22} | Avg={2:F4} | Win2+={3:F2}% | z={4,5:F2} (p={5:F4}, q={6:F4}) | Yrs={7}/12 | ROI={8,7:F2}% | Next={9}" -f ($i+1), $st['id'], $st['avgHits'], $st['win2Pct'], $st['zScore'], $st['pValue'], $st['qValue'], $st['beatYearsOf12'], $st['roiPct'], $np)
}
