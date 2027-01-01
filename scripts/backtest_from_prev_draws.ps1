param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutJsonPath = "results/prev_draw_backtest.json",
    [string]$OutReportPath = "reports/539-prev-draw-backtest.md",
    [int]$Warmup = 100
)

$ErrorActionPreference = "Stop"

$raw = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allDraws = @($raw | Sort-Object period)
$nDraws = $allDraws.Count
if ($nDraws -le ($Warmup + 20)) { throw "Not enough draws: $nDraws" }

$periods  = New-Object 'long[]' $nDraws
$dates    = New-Object 'string[]' $nDraws
$flatNums = New-Object 'int[]' ($nDraws * 5)
for ($i = 0; $i -lt $nDraws; $i++) {
    $d = $allDraws[$i]
    $periods[$i] = [long]$d.period
    $dates[$i]   = [string]$d.date
    for ($k = 0; $k -lt 5; $k++) { $flatNums[$i * 5 + $k] = [int]$d.nums[$k] }
}

$csCode = @"
using System;
using System.Collections.Generic;

public class PrevDrawBacktestEngine
{
    public const int N_BALLS = 39;
    public const double THEO_MEAN = 25.0 / 39.0;
    public const double THEO_VAR = (25.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0);
    public static readonly double THEO_SD = Math.Sqrt(THEO_VAR);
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

    public static Dictionary<string, object> Run(long[] periods, string[] dates, int[] flatNums, int nDraws, int warmup)
    {
        const int S = 12;
        string[] ids = new string[] {
            "lag1_repeat", "lag1_neighbor", "lag1_mirror", "lag1_same_tail",
            "lag6_repeat", "last2_hot", "lag1_drag_top5", "lag6_drag_top5",
            "lag123_decay_drag", "lag1_cooccur", "last10_hot5", "longest_gap_cold5"
        };
        string[] names = new string[] {
            "上期原封連莊 (Lag-1)",
            "上期左右鄰號 (±1)",
            "上期鏡像對稱號 (40−x)",
            "上期同尾號延伸",
            "上週同期原號 (Lag-6)",
            "近 2 期重疊與熱號",
            "上期歷史拖牌 Top-5 (Lag-1 Drag)",
            "上週同期歷史拖牌 Top-5 (Lag-6 Drag)",
            "近 3 期衰減加權拖牌 (0.5/0.3/0.2)",
            "上期強共現關聯 Top-5",
            "近 10 期熱門號碼 Top-5",
            "最久未開遺漏冷號 Top-5"
        };

        // Strictly causal state updated ONLY AFTER predicting draw t
        double[] cumBall = new double[N_BALLS];
        int[] lastSeen = new int[N_BALLS];
        for (int j = 0; j < N_BALLS; j++) lastSeen[j] = -1;
        double[,] lag1Mat = new double[N_BALLS, N_BALLS];
        double[] lag1Den = new double[N_BALLS];
        double[,] lag2Mat = new double[N_BALLS, N_BALLS];
        double[] lag2Den = new double[N_BALLS];
        double[,] lag3Mat = new double[N_BALLS, N_BALLS];
        double[] lag3Den = new double[N_BALLS];
        double[,] lag6Mat = new double[N_BALLS, N_BALLS];
        double[] lag6Den = new double[N_BALLS];
        double[,] coMat   = new double[N_BALLS, N_BALLS];

        bool[,] yBin = new bool[nDraws, N_BALLS];
        for (int t = 0; t < nDraws; t++)
            for (int k = 0; k < 5; k++) yBin[t, flatNums[t * 5 + k] - 1] = true;

        int evalN = nDraws - warmup;
        int[] totHits = new int[S];
        int[,] stars = new int[S, 4]; // 2,3,4,5
        long[] totPrize = new long[S];

        // Also track 2026+ recent subset (year >= 2026) and last 15 draws ledger
        int recentStart = Math.Max(warmup, nDraws - 317); // 2026 + 2027-01-01
        int recentN = nDraws - recentStart;
        int[] recHits = new int[S];
        int[] recWin2 = new int[S];
        long[] recPrize = new long[S];

        int ledgerStart = nDraws - 15;
        List<object> ledger = new List<object>();

        int[][] nextPicks = new int[S][];

        // Loop t = 0 .. nDraws (where t == nDraws produces next draw 2027-01-02 prediction!)
        for (int t = 0; t <= nDraws; t++)
        {
            if (t >= warmup)
            {
                int[][] picks = new int[S][];

                // 0: Lag-1 Exact Repeat
                picks[0] = new int[5];
                for (int k = 0; k < 5; k++) picks[0][k] = flatNums[(t - 1) * 5 + k];
                Array.Sort(picks[0]);

                // 1: Lag-1 Neighbor (+/-1), ranked by neighbor multiplicity + historical freq
                double[] sc1 = new double[N_BALLS];
                for (int k = 0; k < 5; k++)
                {
                    int b = flatNums[(t - 1) * 5 + k] - 1;
                    if (b - 1 >= 0) sc1[b - 1] += 10.0;
                    if (b + 1 < N_BALLS) sc1[b + 1] += 10.0;
                }
                for (int j = 0; j < N_BALLS; j++) sc1[j] += cumBall[j] / Math.Max(1.0, (double)t);
                picks[1] = Top5(sc1);

                // 2: Lag-1 Mirror (40 - x)
                picks[2] = new int[5];
                for (int k = 0; k < 5; k++) picks[2][k] = 40 - flatNums[(t - 1) * 5 + k];
                Array.Sort(picks[2]);

                // 3: Lag-1 Same-Tail Extension (non-exact-repeat balls sharing tails of prev draw, ranked by cum freq)
                bool[] prevTails = new bool[10];
                bool[] inPrev = new bool[N_BALLS];
                for (int k = 0; k < 5; k++)
                {
                    int num = flatNums[(t - 1) * 5 + k];
                    prevTails[num % 10] = true;
                    inPrev[num - 1] = true;
                }
                double[] sc3 = new double[N_BALLS];
                for (int j = 0; j < N_BALLS; j++)
                {
                    int num = j + 1;
                    double baseScore = prevTails[num % 10] ? (inPrev[j] ? 5.0 : 10.0) : 0.0;
                    sc3[j] = baseScore + cumBall[j] / Math.Max(1.0, (double)t);
                }
                picks[3] = Top5(sc3);

                // 4: Lag-6 Same-Weekday Repeat
                picks[4] = new int[5];
                for (int k = 0; k < 5; k++) picks[4][k] = flatNums[(t - 6) * 5 + k];
                Array.Sort(picks[4]);

                // 5: Last 2 Draws Union/Overlap + Recent 30-Draw Hot Tie-Break
                double[] sc5 = new double[N_BALLS];
                for (int k = 0; k < 5; k++)
                {
                    sc5[flatNums[(t - 1) * 5 + k] - 1] += 10.0;
                    sc5[flatNums[(t - 2) * 5 + k] - 1] += 10.0;
                }
                int w30s = Math.Max(0, t - 30);
                for (int i = w30s; i < t; i++)
                    for (int k = 0; k < 5; k++) sc5[flatNums[i * 5 + k] - 1] += 0.25;
                picks[5] = Top5(sc5);

                // 6: Lag-1 Conditional Drag Top-5 (strictly causal Laplace-smoothed P(j | prev draw))
                double[] sc6 = new double[N_BALLS];
                double p0 = 5.0 / 39.0;
                for (int j = 0; j < N_BALLS; j++)
                {
                    double acc = 0.0;
                    for (int k = 0; k < 5; k++)
                    {
                        int pb = flatNums[(t - 1) * 5 + k] - 1;
                        acc += (lag1Mat[pb, j] + 10.0 * p0) / (lag1Den[pb] + 10.0);
                    }
                    sc6[j] = acc / 5.0;
                }
                picks[6] = Top5(sc6);

                // 7: Lag-6 Conditional Drag Top-5
                double[] sc7 = new double[N_BALLS];
                for (int j = 0; j < N_BALLS; j++)
                {
                    double acc = 0.0;
                    for (int k = 0; k < 5; k++)
                    {
                        int pb = flatNums[(t - 6) * 5 + k] - 1;
                        acc += (lag6Mat[pb, j] + 10.0 * p0) / (lag6Den[pb] + 10.0);
                    }
                    sc7[j] = acc / 5.0;
                }
                picks[7] = Top5(sc7);

                // 8: Lag-1/2/3 Decay Weighted Drag (0.50 / 0.30 / 0.20)
                double[] sc8 = new double[N_BALLS];
                for (int j = 0; j < N_BALLS; j++)
                {
                    double a1 = 0.0, a2 = 0.0, a3 = 0.0;
                    for (int k = 0; k < 5; k++)
                    {
                        int p1 = flatNums[(t - 1) * 5 + k] - 1;
                        int p2 = flatNums[(t - 2) * 5 + k] - 1;
                        int p3 = flatNums[(t - 3) * 5 + k] - 1;
                        a1 += (lag1Mat[p1, j] + 10.0 * p0) / (lag1Den[p1] + 10.0);
                        a2 += (lag2Mat[p2, j] + 10.0 * p0) / (lag2Den[p2] + 10.0);
                        a3 += (lag3Mat[p3, j] + 10.0 * p0) / (lag3Den[p3] + 10.0);
                    }
                    sc8[j] = 0.50 * (a1 / 5.0) + 0.30 * (a2 / 5.0) + 0.20 * (a3 / 5.0);
                }
                picks[8] = Top5(sc8);

                // 9: Lag-1 Co-Occurrence Lift Top-5
                double[] sc9 = new double[N_BALLS];
                double baseCo = 4.0 / 38.0;
                for (int j = 0; j < N_BALLS; j++)
                {
                    double acc = 0.0;
                    for (int k = 0; k < 5; k++)
                    {
                        int pb = flatNums[(t - 1) * 5 + k] - 1;
                        if (pb == j) acc += baseCo;
                        else acc += (coMat[pb, j] + 10.0 * baseCo) / (cumBall[pb] + 10.0);
                    }
                    sc9[j] = acc / 5.0;
                }
                picks[9] = Top5(sc9);

                // 10: Last 10 Draws Hot Top-5
                double[] sc10 = new double[N_BALLS];
                for (int i = t - 10; i < t; i++)
                    for (int k = 0; k < 5; k++) sc10[flatNums[i * 5 + k] - 1] += 10.0;
                for (int j = 0; j < N_BALLS; j++) sc10[j] += cumBall[j] / Math.Max(1.0, (double)t);
                picks[10] = Top5(sc10);

                // 11: Longest Gap Cold Top-5
                double[] sc11 = new double[N_BALLS];
                for (int j = 0; j < N_BALLS; j++)
                {
                    int g = lastSeen[j] < 0 ? t : (t - lastSeen[j]);
                    sc11[j] = (double)g - 0.0001 * cumBall[j];
                }
                picks[11] = Top5(sc11);

                if (t == nDraws)
                {
                    for (int s = 0; s < S; s++) nextPicks[s] = picks[s];
                    break;
                }

                int[] hitRow = new int[S];
                for (int s = 0; s < S; s++)
                {
                    int h = 0;
                    for (int k = 0; k < 5; k++) if (yBin[t, picks[s][k] - 1]) h++;
                    hitRow[s] = h;
                    totHits[s] += h;
                    if (h >= 2) { stars[s, h - 2]++; totPrize[s] += PRIZE_MAP[h]; }
                    if (t >= recentStart)
                    {
                        recHits[s] += h;
                        if (h >= 2) { recWin2[s]++; recPrize[s] += PRIZE_MAP[h]; }
                    }
                }

                if (t >= ledgerStart)
                {
                    int[] actual = new int[5];
                    for (int k = 0; k < 5; k++) actual[k] = flatNums[t * 5 + k];
                    Dictionary<string, object> row = new Dictionary<string, object>();
                    row["period"] = periods[t];
                    row["date"] = dates[t];
                    row["actual"] = actual;
                    row["lag1DragPick"] = picks[6];
                    row["lag1DragHits"] = hitRow[6];
                    row["lag123DragPick"] = picks[8];
                    row["lag123DragHits"] = hitRow[8];
                    row["hot10Pick"] = picks[10];
                    row["hot10Hits"] = hitRow[10];
                    row["coldGapPick"] = picks[11];
                    row["coldGapHits"] = hitRow[11];
                    row["lag1RepeatHits"] = hitRow[0];
                    ledger.Add(row);
                }
            }

            if (t == nDraws) break;

            // Update causal state with draw t outcomes
            for (int k = 0; k < 5; k++)
            {
                int b = flatNums[t * 5 + k] - 1;
                cumBall[b] += 1.0;
                lastSeen[b] = t;
                for (int k2 = 0; k2 < 5; k2++)
                    if (k != k2) coMat[b, flatNums[t * 5 + k2] - 1] += 1.0;
            }
            if (t >= 1)
                for (int k = 0; k < 5; k++)
                {
                    int pb = flatNums[(t - 1) * 5 + k] - 1;
                    lag1Den[pb] += 1.0;
                    for (int k2 = 0; k2 < 5; k2++) lag1Mat[pb, flatNums[t * 5 + k2] - 1] += 1.0;
                }
            if (t >= 2)
                for (int k = 0; k < 5; k++)
                {
                    int pb = flatNums[(t - 2) * 5 + k] - 1;
                    lag2Den[pb] += 1.0;
                    for (int k2 = 0; k2 < 5; k2++) lag2Mat[pb, flatNums[t * 5 + k2] - 1] += 1.0;
                }
            if (t >= 3)
                for (int k = 0; k < 5; k++)
                {
                    int pb = flatNums[(t - 3) * 5 + k] - 1;
                    lag3Den[pb] += 1.0;
                    for (int k2 = 0; k2 < 5; k2++) lag3Mat[pb, flatNums[t * 5 + k2] - 1] += 1.0;
                }
            if (t >= 6)
                for (int k = 0; k < 5; k++)
                {
                    int pb = flatNums[(t - 6) * 5 + k] - 1;
                    lag6Den[pb] += 1.0;
                    for (int k2 = 0; k2 < 5; k2++) lag6Mat[pb, flatNums[t * 5 + k2] - 1] += 1.0;
                }
        }

        // Compute p-values and BH-FDR across all 12 strategies
        double[] pVals = new double[S];
        double[] zVals = new double[S];
        for (int s = 0; s < S; s++)
        {
            double avg = (double)totHits[s] / evalN;
            zVals[s] = (avg - THEO_MEAN) / (THEO_SD / Math.Sqrt(evalN));
            pVals[s] = NormalTwoSidedP(zVals[s]);
        }
        double[] qVals = BhFdr(pVals);

        // 1,000-run Monte Carlo random selection over exact same evalN (3,977 draws)
        Random rng = new Random(20270102);
        int[] deck = new int[N_BALLS];
        for (int j = 0; j < N_BALLS; j++) deck[j] = j;
        const int MC = 1000;
        double mcAvgH = 0.0, mcWin2 = 0.0, mcRoiAll = 0.0, mcRoiNoJp = 0.0;
        for (int r = 0; r < MC; r++)
        {
            int th = 0, w2 = 0; long pAll = 0, pNoJp = 0;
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
                if (h >= 2)
                {
                    w2++;
                    pAll += PRIZE_MAP[h];
                    if (h < 5) pNoJp += PRIZE_MAP[h];
                }
            }
            mcAvgH += (double)th / evalN;
            mcWin2 += 100.0 * w2 / evalN;
            mcRoiAll += 100.0 * (pAll - evalN * 50.0) / (evalN * 50.0);
            mcRoiNoJp += 100.0 * (pNoJp - evalN * 50.0) / (evalN * 50.0);
        }

        List<object> stratList = new List<object>();
        int rawSig = 0, bonfSig = 0, fdrSig = 0;
        for (int s = 0; s < S; s++)
        {
            if (pVals[s] < 0.05) rawSig++;
            if (pVals[s] < (0.05 / S)) bonfSig++;
            if (qVals[s] < 0.05) fdrSig++;
            double avg = (double)totHits[s] / evalN;
            int w2Cnt = stars[s, 0] + stars[s, 1] + stars[s, 2] + stars[s, 3];
            long cost = (long)evalN * 50L;
            double roi = 100.0 * (totPrize[s] - cost) / (double)cost;

            Dictionary<string, object> so = new Dictionary<string, object>();
            so["id"] = ids[s];
            so["name"] = names[s];
            so["evalDraws"] = evalN;
            so["avgHits"] = Math.Round(avg, 4);
            so["win2Pct"] = Math.Round(100.0 * w2Cnt / evalN, 2);
            so["zScore"] = Math.Round(zVals[s], 2);
            so["pValue"] = Math.Round(pVals[s], 4);
            so["qValue"] = Math.Round(qVals[s], 4);
            so["h2"] = stars[s, 0];
            so["h3"] = stars[s, 1];
            so["h4"] = stars[s, 2];
            so["h5"] = stars[s, 3];
            so["totalPrize"] = totPrize[s];
            so["totalCost"] = cost;
            so["roiPct"] = Math.Round(roi, 2);
            so["recentAvgHits"] = Math.Round((double)recHits[s] / recentN, 4);
            so["recentWin2Pct"] = Math.Round(100.0 * recWin2[s] / recentN, 2);
            so["recentRoiPct"] = Math.Round(100.0 * (recPrize[s] - recentN * 50.0) / (recentN * 50.0), 2);
            so["nextPick"] = nextPicks[s];
            stratList.Add(so);
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["totalDraws"] = nDraws;
        res["warmup"] = warmup;
        res["evalDraws"] = evalN;
        res["evalStartDate"] = dates[warmup];
        res["evalEndDate"] = dates[nDraws - 1];
        res["recentDraws"] = recentN;
        res["recentStartDate"] = dates[recentStart];
        res["theoAvgHits"] = Math.Round(THEO_MEAN, 4);
        res["theoWin2Pct"] = 11.40;
        res["theoRoiWithJp"] = -44.16;
        res["theoRoiNoJp"] = -71.95;
        res["mcAvgHits"] = Math.Round(mcAvgH / MC, 4);
        res["mcWin2Pct"] = Math.Round(mcWin2 / MC, 2);
        res["mcRoiWithJp"] = Math.Round(mcRoiAll / MC, 2);
        res["mcRoiNoJp"] = Math.Round(mcRoiNoJp / MC, 2);
        res["rawSig"] = rawSig;
        res["bonfSig"] = bonfSig;
        res["fdrSig"] = fdrSig;
        res["strategies"] = stratList;
        res["recent15Ledger"] = ledger;
        return res;
    }
}
"@

Add-Type -TypeDefinition $csCode -Language CSharp

Write-Host "Running 12-Strategy Previous-Draw Out-of-Sample Backtest across $nDraws official draws..."
$res = [PrevDrawBacktestEngine]::Run($periods, $dates, $flatNums, $nDraws, $Warmup)

$latestDraw = $allDraws[$nDraws - 1]
$latestDt = [datetime]::ParseExact($latestDraw.date, "yyyy-MM-dd", $null)
$nextDt = $latestDt.AddDays(1)
while ($nextDt.DayOfWeek -eq [DayOfWeek]::Sunday) { $nextDt = $nextDt.AddDays(1) }
$dowNames = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$nextDateStr = $nextDt.ToString("yyyy-MM-dd")
$nextDowStr  = $dowNames[[int]$nextDt.DayOfWeek]

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$outJsonFull = if ([System.IO.Path]::IsPathRooted($OutJsonPath)) { $OutJsonPath } else { Join-Path (Get-Location) $OutJsonPath }
$outDir = Split-Path -Parent $outJsonFull
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
[System.IO.File]::WriteAllText($outJsonFull, ($res | ConvertTo-Json -Depth 8), $utf8NoBom)

# Generate Markdown Report
$bt = '`'
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("# 今彩539「從前期開獎號碼直接推演」12 大策略 13 年（$($res['evalDraws']) 期）逐期回測報告")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("- **回測區間**：$($res['evalStartDate']) ～ $($res['evalEndDate'])（嚴格樣本外 **$($res['evalDraws']) 期**，前 $Warmup 期僅作初始統計暖機，每期 1 注 NT`$50，總成本 NT`$$([string]::Format('{0:N0}', $res['evalDraws'] * 50))）")
[void]$sb.AppendLine("- **理論與 1,000 次隨機對照**：理論均中 **0.6410**、2 星+ **11.40%**、含頭獎理論 ROI **-44.16%**、**不含頭獎理論 ROI 基準 -71.95%**；1,000 次蒙地卡羅隨機實測均中 **$($res['mcAvgHits'])**、2 星+ **$($res['mcWin2Pct'])%**、不含頭獎隨機均 ROI **$($res['mcRoiNoJp'])%**")
[void]$sb.AppendLine("- **多重檢定總結（12 策略）**：未校正 p < 0.05：**$($res['rawSig'])/12**；Bonferroni（p < 0.0042）：**$($res['bonfSig'])/12**；**BH-FDR（q < 0.05）：$($res['fdrSig'])/12**")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("## 一、12 種前期開獎號碼策略全 13 年（$($res['evalDraws']) 期）嚴格回測總表")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("| 策略名稱 | 全期均中 | 2星+勝率 | z (原始 p) | BH-FDR q | 2/3/4/5星 | 總獎金 (NT$) | 全期 ROI | 近1年($($res['recentDraws'])期)均中/ROI | 下一期 ($nextDateStr) 推演號碼 |")
[void]$sb.AppendLine("| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |")
foreach ($st in $res["strategies"]) {
    $npStr = ($st["nextPick"] | ForEach-Object { $_.ToString("00") }) -join " "
    [void]$sb.AppendLine("| **$($st['name'])** | $($st['avgHits']) | $($st['win2Pct'])% | $($st['zScore']) ($($st['pValue'])) | $($st['qValue']) | $($st['h2'])/$($st['h3'])/$($st['h4'])/$($st['h5']) | $([string]::Format('{0:N0}', $st['totalPrize'])) | $($st['roiPct'])% | $($st['recentAvgHits']) / $($st['recentRoiPct'])% | ${bt}$npStr${bt} |")
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine("## 二、最近 15 期逐期真實對獎明細（嚴格用前期號碼預測當期）")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("| 期別 / 日期 | 真實開獎號碼 | 上期原號連莊 | 上期歷史拖牌 Top-5 (中球) | 近3期衰減拖牌 Top-5 (中球) | 近10期熱號 Top-5 (中球) | 最久遺漏冷號 Top-5 (中球) |")
[void]$sb.AppendLine("| :--- | :---: | :---: | :---: | :---: | :---: | :---: |")
foreach ($row in $res["recent15Ledger"]) {
    $act = ($row["actual"] | ForEach-Object { $_.ToString("00") }) -join " "
    $p1  = ($row["lag1DragPick"] | ForEach-Object { $_.ToString("00") }) -join " "
    $p3  = ($row["lag123DragPick"] | ForEach-Object { $_.ToString("00") }) -join " "
    $ph  = ($row["hot10Pick"] | ForEach-Object { $_.ToString("00") }) -join " "
    $pc  = ($row["coldGapPick"] | ForEach-Object { $_.ToString("00") }) -join " "
    [void]$sb.AppendLine("| $($row['period']) ($($row['date'])) | ${bt}$act${bt} | 中 $($row['lag1RepeatHits']) | ${bt}$p1${bt} (中$($row['lag1DragHits'])) | ${bt}$p3${bt} (中$($row['lag123DragHits'])) | ${bt}$ph${bt} (中$($row['hot10Hits'])) | ${bt}$pc${bt} (中$($row['coldGapHits'])) |")
}

$outRepFull = if ([System.IO.Path]::IsPathRooted($OutReportPath)) { $OutReportPath } else { Join-Path (Get-Location) $OutReportPath }
[System.IO.File]::WriteAllText($outRepFull, $sb.ToString(), $utf8NoBom)

Write-Host "Done! Saved $OutJsonPath & $OutReportPath"
Write-Host ("Eval={0} draws ({1}..{2}) | MC Random: Avg={3}, Win2+={4}%, NoJpROI={5}% | FDR={6}/12" -f $res['evalDraws'], $res['evalStartDate'], $res['evalEndDate'], $res['mcAvgHits'], $res['mcWin2Pct'], $res['mcRoiNoJp'], $res['fdrSig'])
foreach ($st in $res["strategies"]) {
    $npStr = ($st["nextPick"] | ForEach-Object { $_.ToString("00") }) -join ","
    Write-Host ("  {0,-20} | Avg={1:F4} | Win2+={2:F2}% | z={3,5:F2} (p={4:F4}, q={5:F4}) | 2/3/4/5={6}/{7}/{8}/{9} | ROI={10,7:F2}% | Next={11}" -f $st['id'], $st['avgHits'], $st['win2Pct'], $st['zScore'], $st['pValue'], $st['qValue'], $st['h2'], $st['h3'], $st['h4'], $st['h5'], $st['roiPct'], $npStr)
}
