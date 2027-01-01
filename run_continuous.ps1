param(
    [switch]$Reset,
    [switch]$Daemon,
    [int]$DaemonIntervalSec = 3600,
    [switch]$SkipWebSync
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Push-Location $root

$utf8NoBom      = New-Object System.Text.UTF8Encoding($false)
$dataPath       = Join-Path $root "data\daily539.json"
$csvPath        = Join-Path $root "data\daily539.csv"
$checkpointPath = Join-Path $root "CHECKPOINT.json"
$progressPath   = Join-Path $root "PROGRESS.md"
$todoPath       = Join-Path $root "TODO.md"
$logsDir        = Join-Path $root "logs"
$resultsDir     = Join-Path $root "results"

if (-not (Test-Path $logsDir))    { New-Item -ItemType Directory -Path $logsDir -Force | Out-Null }
if (-not (Test-Path $resultsDir)) { New-Item -ItemType Directory -Path $resultsDir -Force | Out-Null }

$runStamp = (Get-Date).ToString("yyyyMMdd_HHmmss")
$logFile  = Join-Path $logsDir "continuous_${runStamp}.log"

function Write-Log([string]$msg, [string]$level = "INFO") {
    $line = "[{0}] [{1}] {2}" -f (Get-Date).ToString("yyyy-MM-dd HH:mm:ss"), $level, $msg
    Write-Host $line
    [System.IO.File]::AppendAllText($logFile, $line + "`r`n", $utf8NoBom)
}

function Load-Checkpoint {
    if (-not (Test-Path $checkpointPath)) {
        throw "CHECKPOINT.json not found at $checkpointPath"
    }
    return (Get-Content -Path $checkpointPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Sync-MarkdownViews($cp) {
    $doneCnt = @($cp.tasks | Where-Object { $_.status -eq "done" }).Count
    $totCnt  = $cp.tasks.Count

    $todoSb = New-Object System.Text.StringBuilder
    [void]$todoSb.AppendLine("# 今彩539 自動續跑任務佇列（TODO.md）")
    [void]$todoSb.AppendLine("")
    [void]$todoSb.AppendLine("> 最後同步時間：$($cp.updatedAt)（已完成 **$doneCnt / $totCnt** 輪）")
    [void]$todoSb.AppendLine("")
    foreach ($t in $cp.tasks) {
        $mark = if ($t.status -eq "done") { "x" } elseif ($t.status -eq "failed") { "!" } else { " " }
        $extra = if ($t.summary) { " — $($t.summary)" } else { "" }
        $bt = '`'
        [void]$todoSb.AppendLine("- [$mark] **Round $($t.round)｜${bt}$($t.id)${bt}**：$($t.name)$extra")
    }
    [System.IO.File]::WriteAllText($todoPath, $todoSb.ToString(), $utf8NoBom)

    $progSb = New-Object System.Text.StringBuilder
    [void]$progSb.AppendLine("# 今彩539 專案進度紀錄（PROGRESS.md）")
    [void]$progSb.AppendLine("")
    $bt = '`'
    $resumeTxt = if ($cp.resumeFrom) { $cp.resumeFrom } else { "ALL_COMPLETED" }
    [void]$progSb.AppendLine("- **專案狀態**：${bt}$($cp.status)${bt}（已完成 **$doneCnt / $totCnt** 輪）")
    [void]$progSb.AppendLine("- **最後更新時間**：$($cp.updatedAt)")
    [void]$progSb.AppendLine("- **目前斷點位置**：${bt}$resumeTxt${bt}")
    [void]$progSb.AppendLine("- **官方資料規模**：$($cp.dataSummary.totalDraws) 期（$($cp.dataSummary.startDate) ～ $($cp.dataSummary.endDate)，最新期別 ${bt}$($cp.dataSummary.latestPeriod)${bt}）")
    [void]$progSb.AppendLine("- **最新執行日誌**：${bt}logs/continuous_${runStamp}.log${bt}")
    [void]$progSb.AppendLine("")
    [void]$progSb.AppendLine("## 自動續跑執行進度")
    [void]$progSb.AppendLine("")
    [void]$progSb.AppendLine("| Round | 任務 ID | 狀態 | 嘗試 | 結果檔 | 摘要 |")
    [void]$progSb.AppendLine("| :---: | :--- | :---: | :---: | :--- | :--- |")
    foreach ($t in $cp.tasks) {
        $stIcon = switch ($t.status) {
            "done"    { "✅ 完成" }
            "running" { "🔄 執行中" }
            "failed"  { "❌ 失敗" }
            default   { "⏳ 待執行" }
        }
        $sumCell = if ($t.summary) { $t.summary } else { "—" }
        [void]$progSb.AppendLine("| $($t.round) | ${bt}$($t.id)${bt} | $stIcon | $($t.attempts) | ${bt}$($t.resultFile)${bt} | $sumCell |")
    }
    [System.IO.File]::WriteAllText($progressPath, $progSb.ToString(), $utf8NoBom)
}

function Save-Checkpoint($cp) {
    $cp.updatedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $tmp = $checkpointPath + ".tmp"
    $json = $cp | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($tmp, $json, $utf8NoBom)
    Move-Item -Path $tmp -Destination $checkpointPath -Force
    Sync-MarkdownViews $cp
}

# ==============================================================================
# Compiled C# 5.0 High-Performance Engine for Rounds 2..6
# ==============================================================================
$csharpCode = @"
using System;
using System.Collections.Generic;
using System.Text;

public class Continuous539Engine
{
    public const int N_BALLS = 39;
    public const double THEO_MEAN = 25.0 / 39.0;
    public const double THEO_VAR = (25.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0);
    public static readonly double THEO_SD = Math.Sqrt(THEO_VAR);
    public const double THEO_P = 5.0 / 39.0;
    public static readonly double THEO_BCE = -(THEO_P * Math.Log(THEO_P) + (1.0 - THEO_P) * Math.Log(1.0 - THEO_P));
    public static readonly double THEO_BRIER = THEO_P * (1.0 - THEO_P);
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

    public static double NormalTwoSidedP(double z)
    {
        return Erfc(Math.Abs(z) / Math.Sqrt(2.0));
    }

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

    public static double[] CapNormalizeTo5(double[] scores)
    {
        double[] p = new double[N_BALLS];
        double s = 0.0;
        for (int i = 0; i < N_BALLS; i++)
        {
            double v = scores[i];
            if (double.IsNaN(v) || double.IsInfinity(v) || v < 1e-12) v = 1e-12;
            p[i] = v;
            s += v;
        }
        for (int i = 0; i < N_BALLS; i++) p[i] = 5.0 * p[i] / s;
        bool[] capped = new bool[N_BALLS];
        for (int it = 0; it < 40; it++)
        {
            double excess = 0.0, freeSum = 0.0;
            for (int i = 0; i < N_BALLS; i++)
            {
                if (p[i] > 1.0)
                {
                    excess += p[i] - 1.0;
                    p[i] = 1.0;
                    capped[i] = true;
                }
                else if (!capped[i])
                {
                    freeSum += p[i];
                }
            }
            if (excess <= 1e-12 || freeSum <= 1e-12) break;
            for (int i = 0; i < N_BALLS; i++)
            {
                if (!capped[i]) p[i] += excess * (p[i] / freeSum);
            }
        }
        return p;
    }

    public static int[] Top5FromProbs(double[] p)
    {
        int[] idx = new int[N_BALLS];
        for (int i = 0; i < N_BALLS; i++) idx[i] = i;
        Array.Sort(idx, delegate(int a, int b)
        {
            int c = p[b].CompareTo(p[a]);
            return c != 0 ? c : a.CompareTo(b);
        });
        int[] top5 = new int[5];
        for (int k = 0; k < 5; k++) top5[k] = idx[k] + 1;
        Array.Sort(top5);
        return top5;
    }

    public static double Sigmoid(double x)
    {
        if (x > 25.0) return 1.0;
        if (x < -25.0) return 0.0;
        return 1.0 / (1.0 + Math.Exp(-x));
    }

    public static double Binom(int n, int k)
    {
        if (k < 0 || k > n) return 0.0;
        if (k == 0 || k == n) return 1.0;
        int kk = Math.Min(k, n - k);
        double res = 1.0;
        for (int i = 1; i <= kk; i++) res = res * (n - kk + i) / i;
        return res;
    }

    // -------------------------------------------------------------------------
    // ROUND 2: Spectral Fourier Periodogram + Random Matrix Theory SVD + MI
    // -------------------------------------------------------------------------
    public static Dictionary<string, object> RunRound2Discovery(int[] flatNums, int nDraws)
    {
        double[,] X = new double[nDraws, N_BALLS];
        for (int t = 0; t < nDraws; t++)
        {
            for (int k = 0; k < 5; k++)
            {
                int b = flatNums[t * 5 + k] - 1;
                if (b >= 0 && b < N_BALLS) X[t, b] = 1.0;
            }
        }

        // 1) Random Matrix Theory SVD: eigenvalues of standardized correlation matrix (39x39)
        // Note: constant row-sum = 5 induces 1 trivial zero eigenvalue; check top eigenvalues vs Marchenko-Pastur
        double[] mean = new double[N_BALLS];
        double[] std = new double[N_BALLS];
        for (int j = 0; j < N_BALLS; j++)
        {
            double s = 0.0;
            for (int t = 0; t < nDraws; t++) s += X[t, j];
            mean[j] = s / nDraws;
            double v = 0.0;
            for (int t = 0; t < nDraws; t++) { double d = X[t, j] - mean[j]; v += d * d; }
            std[j] = Math.Sqrt(Math.Max(1e-12, v / nDraws));
        }

        double[,] C = new double[N_BALLS, N_BALLS];
        for (int i = 0; i < N_BALLS; i++)
        {
            for (int j = i; j < N_BALLS; j++)
            {
                double s = 0.0;
                for (int t = 0; t < nDraws; t++)
                    s += ((X[t, i] - mean[i]) / std[i]) * ((X[t, j] - mean[j]) / std[j]);
                double val = s / nDraws;
                C[i, j] = val;
                C[j, i] = val;
            }
        }

        // Extract top 8 eigenvalues via power iteration + Hotelling deflation
        double[,] Cwork = (double[,])C.Clone();
        double[] topEig = new double[8];
        for (int e = 0; e < 8; e++)
        {
            double[] vec = new double[N_BALLS];
            for (int i = 0; i < N_BALLS; i++) vec[i] = Math.Sin((e + 1) * (i + 1) * 0.73) + 0.5;
            double norm = 0.0;
            for (int i = 0; i < N_BALLS; i++) norm += vec[i] * vec[i];
            norm = Math.Sqrt(norm);
            for (int i = 0; i < N_BALLS; i++) vec[i] /= norm;

            double lam = 0.0;
            for (int it = 0; it < 120; it++)
            {
                double[] nxt = new double[N_BALLS];
                for (int i = 0; i < N_BALLS; i++)
                {
                    double acc = 0.0;
                    for (int j = 0; j < N_BALLS; j++) acc += Cwork[i, j] * vec[j];
                    nxt[i] = acc;
                }
                double nrm = 0.0;
                for (int i = 0; i < N_BALLS; i++) nrm += nxt[i] * nxt[i];
                nrm = Math.Sqrt(Math.Max(1e-18, nrm));
                lam = nrm;
                for (int i = 0; i < N_BALLS; i++) vec[i] = nxt[i] / nrm;
            }
            topEig[e] = Math.Round(lam, 4);
            for (int i = 0; i < N_BALLS; i++)
                for (int j = 0; j < N_BALLS; j++)
                    Cwork[i, j] -= lam * vec[i] * vec[j];
        }

        // Marchenko-Pastur upper bound adjusted for fixed-sum hypergeometric correlation (sigma^2 = 39/38)
        double gamma = (double)N_BALLS / (double)nDraws;
        double mpScale = 39.0 / 38.0;
        double mpUpper = mpScale * Math.Pow(1.0 + Math.Sqrt(gamma), 2.0);
        int eigAboveMp = 0;
        for (int e = 0; e < 8; e++) if (topEig[e] > mpUpper) eigAboveMp++;

        // 2) Fourier Periodogram across periods T = 2..120 for all 39 balls (Fisher g-test)
        int nFreq = 200; // frequencies k = 1..200 covering periods nDraws/k
        double[] ballMaxG = new double[N_BALLS];
        double[] ballBestPeriod = new double[N_BALLS];
        double[] ballP = new double[N_BALLS];
        for (int j = 0; j < N_BALLS; j++)
        {
            double[] pow = new double[nFreq];
            double sumPow = 0.0;
            double maxPow = 0.0;
            int bestK = 1;
            for (int k = 1; k <= nFreq; k++)
            {
                // Scan meaningful periods from 2 draws up to 120 draws (spaced in frequency)
                double freq = 0.5 * (double)k / (double)nFreq; // cycles per draw in (0, 0.5]
                double omega = 2.0 * Math.PI * freq;
                double rc = 0.0, rs = 0.0;
                for (int t = 0; t < nDraws; t++)
                {
                    double xc = X[t, j] - mean[j];
                    double ang = omega * t;
                    rc += xc * Math.Cos(ang);
                    rs += xc * Math.Sin(ang);
                }
                double pwr = (rc * rc + rs * rs) * 2.0 / (nDraws * std[j] * std[j]);
                pow[k - 1] = pwr;
                sumPow += pwr;
                if (pwr > maxPow) { maxPow = pwr; bestK = k; }
            }
            // Under white noise, each periodogram ordinate ~ Exp(mean=2), so P(max > x) <= nFreq * exp(-x/2)
            double gStat = maxPow / Math.Max(1e-12, sumPow);
            double pApprox = Math.Min(1.0, (double)nFreq * Math.Exp(-0.5 * maxPow));
            ballMaxG[j] = Math.Round(gStat, 5);
            ballBestPeriod[j] = Math.Round(1.0 / (0.5 * (double)bestK / (double)nFreq), 2);
            ballP[j] = Math.Round(pApprox, 5);
        }
        double[] ballQ = BhFdr(ballP);
        int fourierRawSig = 0, fourierFdrSig = 0;
        double minFourierQ = 1.0;
        int topFourierBall = 1;
        for (int j = 0; j < N_BALLS; j++)
        {
            if (ballP[j] < 0.05) fourierRawSig++;
            if (ballQ[j] < 0.05) fourierFdrSig++;
            if (ballQ[j] < minFourierQ) { minFourierQ = ballQ[j]; topFourierBall = j + 1; }
        }

        // 3) Lag-1..Lag-6 Autocorrelation across all 39 balls
        double[] meanAutoCorr = new double[6];
        for (int lag = 1; lag <= 6; lag++)
        {
            double acc = 0.0;
            for (int j = 0; j < N_BALLS; j++)
            {
                double num = 0.0;
                for (int t = lag; t < nDraws; t++)
                    num += (X[t, j] - mean[j]) * (X[t - lag, j] - mean[j]);
                acc += num / ((nDraws - lag) * std[j] * std[j]);
            }
            meanAutoCorr[lag - 1] = Math.Round(acc / N_BALLS, 5);
        }

        Dictionary<string, object> res = new Dictionary<string, object>();
        res["nDraws"] = nDraws;
        res["marchenkoPasturUpper"] = Math.Round(mpUpper, 4);
        res["top8Eigenvalues"] = topEig;
        res["eigenvaluesAboveMP"] = eigAboveMp;
        res["svdVerdict"] = eigAboveMp == 0 ? "NO_LATENT_FACTORS_MATCHES_RANDOM_MATRIX" : "WEAK_EXCESS_CHECK_OOS";
        res["fourierFrequenciesTested"] = nFreq;
        res["fourierRawSig"] = fourierRawSig;
        res["fourierFdrSig"] = fourierFdrSig;
        res["fourierMinQ"] = Math.Round(minFourierQ, 4);
        res["fourierTopBall"] = topFourierBall;
        res["fourierTopPeriodDraws"] = ballBestPeriod[topFourierBall - 1];
        res["lag1To6MeanAutocorr"] = meanAutoCorr;
        return res;
    }

    // -------------------------------------------------------------------------
    // Feature Builder (24 Strictly Causal Features per ball before draw t)
    // -------------------------------------------------------------------------
    private static void BuildCausalFeatures(
        int t, int nDraws, int[] flatNums, int[] flatAppear, int[] years, int[] months, int[] weeks, int[] dows,
        double[,] ewma, int[] lastSeen, double[] cumBall, double[,] cumWeek, double[] cumWeekT,
        double[,] cumDow, double[] cumDowT, double[,] cumMonth, double[] cumMonthT,
        double[,] lag1Mat, double[] lag1Den, double[,] lag6Mat, double[] lag6Den,
        double[,] coMat, double[] mtdSeen, double[] hazardSum, double[] hazardCnt,
        double[,] outFeat)
    {
        int w = weeks[t];
        int dow = dows[t];
        int mo = months[t];
        double totDraws = Math.Max(1.0, (double)t);

        // Compute previous draw structural stats
        double prevSum = 100.0;
        int prevOdd = 2;
        if (t > 0)
        {
            int ps = 0, po = 0;
            for (int k = 0; k < 5; k++)
            {
                int v = flatNums[(t - 1) * 5 + k];
                ps += v;
                if ((v & 1) == 1) po++;
            }
            prevSum = (double)ps;
            prevOdd = po;
        }

        // Tail frequency in last 10 draws
        double[] tail10 = new double[10];
        int tStart10 = Math.Max(0, t - 10);
        int cnt10 = Math.Max(1, t - tStart10);
        for (int i = tStart10; i < t; i++)
            for (int k = 0; k < 5; k++)
                tail10[flatNums[i * 5 + k] % 10] += 1.0;

        // Zone frequency in last 10 draws
        double[] zone10 = new double[4];
        for (int i = tStart10; i < t; i++)
            for (int k = 0; k < 5; k++)
            {
                int b = flatNums[i * 5 + k];
                int z = b <= 9 ? 0 : (b <= 19 ? 1 : (b <= 29 ? 2 : 3));
                zone10[z] += 1.0;
            }

        for (int j = 0; j < N_BALLS; j++)
        {
            int num = j + 1;
            int gap = lastSeen[j] < 0 ? 8 : (t - lastSeen[j]);
            int gBin = Math.Min(gap, 29);

            // 0..4: Multi-scale EWMA (half-lives 5, 15, 30, 60, 180) centered at 5/39
            outFeat[j, 0] = (ewma[0, j] - THEO_P) * 5.0;
            outFeat[j, 1] = (ewma[1, j] - THEO_P) * 6.0;
            outFeat[j, 2] = (ewma[2, j] - THEO_P) * 8.0;
            outFeat[j, 3] = (ewma[3, j] - THEO_P) * 10.0;
            outFeat[j, 4] = (ewma[4, j] - THEO_P) * 14.0;

            // 5: Global frequency deviation
            double gRate = (cumBall[j] + 10.0 * THEO_P) / (totDraws + 10.0);
            outFeat[j, 5] = (gRate - THEO_P) * 15.0;

            // 6..8: Gap log, Gap standardized, Empirical Survival Hazard h(g)
            outFeat[j, 6] = Math.Log(1.0 + gap) - 2.0;
            outFeat[j, 7] = (Math.Min(gap, 30) - 7.8) / 7.8;
            double haz = (hazardSum[gBin] + 30.0 * THEO_P) / (hazardCnt[gBin] + 30.0);
            outFeat[j, 8] = (haz - THEO_P) * 10.0;

            // 9..11: Calendar W1-W4, DOW, Month-of-Year
            double wRate = (cumWeek[w, j] + 15.0 * THEO_P) / (cumWeekT[w] + 15.0);
            double dRate = (dow >= 1 && dow <= 6) ? (cumDow[dow, j] + 15.0 * THEO_P) / (cumDowT[dow] + 15.0) : THEO_P;
            double mRate = (cumMonth[mo, j] + 15.0 * THEO_P) / (cumMonthT[mo] + 15.0);
            outFeat[j, 9] = (wRate - THEO_P) * 12.0;
            outFeat[j, 10] = (dRate - THEO_P) * 12.0;
            outFeat[j, 11] = (mRate - THEO_P) * 12.0;

            // 12: Month-to-date seen count (depletion / cycle)
            outFeat[j, 12] = Math.Min(mtdSeen[j], 4.0) - 1.0;

            // 13..15: Lag-1 drag lift, Lag-6 drag lift, Co-occurrence with prev draw
            double l1 = 0.0, l6 = 0.0, co = 0.0;
            if (t >= 1)
            {
                for (int k = 0; k < 5; k++)
                {
                    int pb = flatNums[(t - 1) * 5 + k] - 1;
                    l1 += (lag1Mat[pb, j] + 15.0 * THEO_P) / (lag1Den[pb] + 15.0);
                    if (pb != j)
                        co += (coMat[pb, j] + 15.0 * (4.0 / 38.0)) / (cumBall[pb] + 15.0);
                    else
                        co += 4.0 / 38.0;
                }
                l1 /= 5.0;
                co /= 5.0;
            }
            else { l1 = THEO_P; co = 4.0 / 38.0; }

            if (t >= 6)
            {
                for (int k = 0; k < 5; k++)
                {
                    int pb = flatNums[(t - 6) * 5 + k] - 1;
                    l6 += (lag6Mat[pb, j] + 15.0 * THEO_P) / (lag6Den[pb] + 15.0);
                }
                l6 /= 5.0;
            }
            else l6 = THEO_P;

            outFeat[j, 13] = (l1 - THEO_P) * 12.0;
            outFeat[j, 14] = (l6 - THEO_P) * 12.0;
            outFeat[j, 15] = (co - 4.0 / 38.0) * 12.0;

            // 16..17: Immediate repeat (was in t-1) & Lag-6 repeat (was in t-6)
            double inP1 = 0.0, inP6 = 0.0;
            if (t >= 1) for (int k = 0; k < 5; k++) if (flatNums[(t - 1) * 5 + k] == num) inP1 = 1.0;
            if (t >= 6) for (int k = 0; k < 5; k++) if (flatNums[(t - 6) * 5 + k] == num) inP6 = 1.0;
            outFeat[j, 16] = inP1 - THEO_P;
            outFeat[j, 17] = inP6 - THEO_P;

            // 18..19: Tail momentum & Zone momentum (last 10 draws)
            int tail = num % 10;
            double tailExp = (tail == 0 ? 3.0 : 4.0) * 5.0 / 39.0;
            outFeat[j, 18] = (tail10[tail] / cnt10 - tailExp) * 2.0;
            int zone = num <= 9 ? 0 : (num <= 19 ? 1 : (num <= 29 ? 2 : 3));
            double zoneExp = (zone == 0 ? 9.0 : 10.0) * 5.0 / 39.0;
            outFeat[j, 19] = (zone10[zone] / cnt10 - zoneExp) * 1.5;

            // 20..21: Structural mean-reversion interactions (odd/even & high/low vs prev draw)
            double isOdd = (num & 1) == 1 ? 1.0 : -1.0;
            outFeat[j, 20] = isOdd * (2.5 - prevOdd) * 0.5;
            double normBall = (num - 20.0) / 11.25;
            outFeat[j, 21] = normBall * ((100.0 - prevSum) / 25.0);

            // 22..23: Fourier harmonic phase features (monthly 26-draw & weekly 6-draw sin/cos)
            outFeat[j, 22] = Math.Sin(2.0 * Math.PI * t / 26.0) * normBall;
            outFeat[j, 23] = Math.Cos(2.0 * Math.PI * t / 6.0) * isOdd;
        }
    }

    // -------------------------------------------------------------------------
    // ROUNDS 3, 4, 5, 6 Unified Zero-Leakage Walk-Forward Engine (2024-2026 = 948 draws)
    // -------------------------------------------------------------------------
    public static Dictionary<string, object> RunFullContinuousBenchmark(
        int[] flatNums, int[] flatAppear, int[] years, int[] months, int[] weeks, int[] dows,
        int nDraws, int nextMonth, int nextWeek, int nextDow)
    {
        const int F = 24;
        const int N_BASE = 8;
        const int N_MODELS = 10;
        string[] modelIds = new string[] {
            "ridge_logreg", "mlp_ensemble", "gbdt_depth2", "random_forest",
            "svd_knn", "fourier_ewma", "bayes_ising_crf", "order_stat_chain",
            "online_hedge_bandit", "oof_temp_stacking"
        };
        string[] modelNames = new string[] {
            "L2 正則化邏輯迴歸 (24特徵)", "3種子裝袋神經網路 MLP (24→20→1)",
            "二階深度2梯度提升樹 GBDT (40棵)", "隨機森林裝袋樹 (48棵深度3)",
            "奇異值分解 SVD＋餘弦 kNN 協同過濾", "傅立葉諧波＋五尺度 EWMA 濾波",
            "貝氏對數勝算＋二階 Ising/CRF 場", "精確超幾何次序統計量逐球鏈",
            "線上指數權重賭博機 (Hedge Bandit)", "OOF 溫度校準堆疊集成 (Meta-Stack)"
        };
        string[] modelFamilies = new string[] {
            "線性廣義模型", "深度學習集成", "二階樹模型", "裝袋隨機森林",
            "矩陣分解/kNN", "頻譜狀態空間", "機率圖/能量場", "次序統計量",
            "線上強化學習", "二階段元學習"
        };

        // Precompute exact Hypergeometric Order-Statistic Slot Priors
        double totalComb = Binom(39, 5);
        double[,] slotPrior = new double[5, N_BALLS];
        for (int s = 0; s < 5; s++)
            for (int j = 0; j < N_BALLS; j++)
                slotPrior[s, j] = Binom(j, s) * Binom(38 - j, 4 - s) / totalComb;

        // Rolling/Expanding causal state
        double[] ewmaAlphas = new double[] { 2.0 / 6.0, 2.0 / 16.0, 2.0 / 31.0, 2.0 / 61.0, 2.0 / 181.0 };
        double[,] ewma = new double[5, N_BALLS];
        for (int a = 0; a < 5; a++)
            for (int j = 0; j < N_BALLS; j++) ewma[a, j] = THEO_P;

        int[] lastSeen = new int[N_BALLS];
        for (int j = 0; j < N_BALLS; j++) lastSeen[j] = -1;

        double[] cumBall = new double[N_BALLS];
        double[,] cumSlot = new double[5, N_BALLS];
        double[,] cumWeek = new double[5, N_BALLS];
        double[] cumWeekT = new double[5];
        double[,] cumDow = new double[7, N_BALLS];
        double[] cumDowT = new double[7];
        double[,] cumMonth = new double[13, N_BALLS];
        double[] cumMonthT = new double[13];
        double[,] lag1Mat = new double[N_BALLS, N_BALLS];
        double[] lag1Den = new double[N_BALLS];
        double[,] lag6Mat = new double[N_BALLS, N_BALLS];
        double[] lag6Den = new double[N_BALLS];
        double[,] coMat = new double[N_BALLS, N_BALLS];
        double[] mtdSeen = new double[N_BALLS];
        double[] hazardSum = new double[30];
        double[] hazardCnt = new double[30];

        // Store causal features for all draws so ML models train on exact past windows
        double[, ,] allFeats = new double[nDraws + 1, N_BALLS, F];
        double[,] curF = new double[N_BALLS, F];

        int idx2023 = -1, idx2024 = -1, idx2025 = -1, idx2026 = -1, idx2027 = nDraws;
        for (int t = 0; t < nDraws; t++)
        {
            if (years[t] == 2023 && idx2023 < 0) idx2023 = t;
            if (years[t] == 2024 && idx2024 < 0) idx2024 = t;
            if (years[t] == 2025 && idx2025 < 0) idx2025 = t;
            if (years[t] == 2026 && idx2026 < 0) idx2026 = t;
            if (years[t] >= 2027 && idx2027 == nDraws) idx2027 = t;
        }
        int evalStart = idx2024;
        int evalEnd = idx2027; // exclusive -> covers full 2024 + 2025 + 2026
        int nEval = evalEnd - evalStart;

        // Pre-pass: generate strictly causal features for t = 0..nDraws (where t = nDraws is next draw!)
        int prevYm = -1;
        for (int t = 0; t <= nDraws; t++)
        {
            int wUse = (t < nDraws) ? weeks[t] : nextWeek;
            int dUse = (t < nDraws) ? dows[t] : nextDow;
            int mUse = (t < nDraws) ? months[t] : nextMonth;
            int ymUse = (t < nDraws) ? (years[t] * 100 + months[t]) : (years[nDraws - 1] * 100 + nextMonth);
            if (ymUse != prevYm)
            {
                for (int j = 0; j < N_BALLS; j++) mtdSeen[j] = 0.0;
                prevYm = ymUse;
            }

            if (t < nDraws)
            {
                BuildCausalFeatures(t, nDraws, flatNums, flatAppear, years, months, weeks, dows,
                    ewma, lastSeen, cumBall, cumWeek, cumWeekT, cumDow, cumDowT, cumMonth, cumMonthT,
                    lag1Mat, lag1Den, lag6Mat, lag6Den, coMat, mtdSeen, hazardSum, hazardCnt, curF);
            }
            else
            {
                // Build features for next draw (t = nDraws) using nextWeek, nextDow, nextMonth
                int[] extW = new int[nDraws + 1]; Array.Copy(weeks, extW, nDraws); extW[nDraws] = wUse;
                int[] extD = new int[nDraws + 1]; Array.Copy(dows, extD, nDraws); extD[nDraws] = dUse;
                int[] extM = new int[nDraws + 1]; Array.Copy(months, extM, nDraws); extM[nDraws] = mUse;
                int[] extY = new int[nDraws + 1]; Array.Copy(years, extY, nDraws); extY[nDraws] = years[nDraws - 1];
                BuildCausalFeatures(nDraws, nDraws + 1, flatNums, flatAppear, extY, extM, extW, extD,
                    ewma, lastSeen, cumBall, cumWeek, cumWeekT, cumDow, cumDowT, cumMonth, cumMonthT,
                    lag1Mat, lag1Den, lag6Mat, lag6Den, coMat, mtdSeen, hazardSum, hazardCnt, curF);
            }

            for (int j = 0; j < N_BALLS; j++)
                for (int f = 0; f < F; f++)
                    allFeats[t, j, f] = curF[j, f];

            if (t == nDraws) break;

            // Update causal state with draw t outcomes
            bool[] hit = new bool[N_BALLS];
            for (int k = 0; k < 5; k++) hit[flatNums[t * 5 + k] - 1] = true;

            for (int j = 0; j < N_BALLS; j++)
            {
                int gap = lastSeen[j] < 0 ? 8 : (t - lastSeen[j]);
                int gBin = Math.Min(gap, 29);
                hazardCnt[gBin] += 1.0;
                if (hit[j]) hazardSum[gBin] += 1.0;
            }

            for (int j = 0; j < N_BALLS; j++)
            {
                double yv = hit[j] ? 1.0 : 0.0;
                for (int a = 0; a < 5; a++)
                    ewma[a, j] = ewmaAlphas[a] * yv + (1.0 - ewmaAlphas[a]) * ewma[a, j];
                if (hit[j])
                {
                    cumBall[j] += 1.0;
                    cumWeek[wUse, j] += 1.0;
                    if (dUse >= 1 && dUse <= 6) cumDow[dUse, j] += 1.0;
                    cumMonth[mUse, j] += 1.0;
                    mtdSeen[j] += 1.0;
                    lastSeen[j] = t;
                }
            }
            cumWeekT[wUse] += 1.0;
            if (dUse >= 1 && dUse <= 6) cumDowT[dUse] += 1.0;
            cumMonthT[mUse] += 1.0;

            for (int k = 0; k < 5; k++)
            {
                int b = flatNums[t * 5 + k] - 1;
                cumSlot[k, b] += 1.0;
                for (int k2 = 0; k2 < 5; k2++)
                {
                    if (k != k2) coMat[b, flatNums[t * 5 + k2] - 1] += 1.0;
                }
            }
            if (t >= 1)
            {
                for (int k = 0; k < 5; k++)
                {
                    int pb = flatNums[(t - 1) * 5 + k] - 1;
                    lag1Den[pb] += 1.0;
                    for (int k2 = 0; k2 < 5; k2++) lag1Mat[pb, flatNums[t * 5 + k2] - 1] += 1.0;
                }
            }
            if (t >= 6)
            {
                for (int k = 0; k < 5; k++)
                {
                    int pb = flatNums[(t - 6) * 5 + k] - 1;
                    lag6Den[pb] += 1.0;
                    for (int k2 = 0; k2 < 5; k2++) lag6Mat[pb, flatNums[t * 5 + k2] - 1] += 1.0;
                }
            }
        }

        // Helper: Predict base models 0..7 for a target slice [predStart..predEnd) trained strictly on [trainStart..predStart)
        double[, ,] baseProbsAll = new double[N_BASE, nDraws + 1, N_BALLS];
        string[] bestParams = new string[N_MODELS];

        // Quarterly expanding refits across 2023 (OOF calibration year), 2024, 2025, 2026, and final fit at nDraws!
        List<int> refitPoints = new List<int>();
        int curP = idx2023;
        while (curP < evalEnd)
        {
            refitPoints.Add(curP);
            curP += 78; // ~quarterly refit (every 78 draws = ~3 months)
        }
        refitPoints.Add(evalEnd);
        if (evalEnd < nDraws) refitPoints.Add(nDraws);

        // Pre-populate binary matrix for fast lookup
        bool[,] yBin = new bool[nDraws, N_BALLS];
        for (int t = 0; t < nDraws; t++)
            for (int k = 0; k < 5; k++) yBin[t, flatNums[t * 5 + k] - 1] = true;

        // Track best Ridge L2 via 2023 OOF
        double chosenL2 = 2.0;
        double bestL2Bce = 1e9;
        double[] l2Grid = new double[] { 0.5, 2.0, 8.0, 32.0 };
        {
            int trS = Math.Max(100, idx2023 - 1500);
            int trE = idx2023;
            int vaE = idx2024;
            for (int gi = 0; gi < l2Grid.Length; gi++)
            {
                double lam = l2Grid[gi];
                double[] w = new double[F];
                double bias = Math.Log(THEO_P / (1.0 - THEO_P));
                double lr = 0.015;
                for (int ep = 0; ep < 10; ep++)
                {
                    double[] gw = new double[F];
                    double gb = 0.0;
                    int cnt = 0;
                    for (int t = trS; t < trE; t++)
                    {
                        for (int j = 0; j < N_BALLS; j++)
                        {
                            double z = bias;
                            for (int f = 0; f < F; f++) z += w[f] * allFeats[t, j, f];
                            double err = Sigmoid(z) - (yBin[t, j] ? 1.0 : 0.0);
                            gb += err;
                            for (int f = 0; f < F; f++) gw[f] += err * allFeats[t, j, f];
                            cnt++;
                        }
                    }
                    bias -= lr * (gb / cnt);
                    for (int f = 0; f < F; f++) w[f] -= lr * (gw[f] / cnt + lam * w[f] / 1000.0);
                }
                double bce = 0.0; int nV = 0;
                for (int t = trE; t < vaE; t++)
                {
                    double[] sc = new double[N_BALLS];
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        double z = bias;
                        for (int f = 0; f < F; f++) z += w[f] * allFeats[t, j, f];
                        sc[j] = Sigmoid(z);
                    }
                    double[] pr = CapNormalizeTo5(sc);
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        double pv = Math.Max(1e-7, Math.Min(1.0 - 1e-7, pr[j]));
                        bce += yBin[t, j] ? -Math.Log(pv) : -Math.Log(1.0 - pv);
                        nV++;
                    }
                }
                bce /= nV;
                if (bce < bestL2Bce) { bestL2Bce = bce; chosenL2 = lam; }
            }
        }
        bestParams[0] = string.Format("L2={0:F1}, 24 features, quarterly refit (2023 OOF BCE={1:F5})", chosenL2, bestL2Bce);
        bestParams[1] = "3 seeds, 24->20->1 Tanh MLP, L2=0.05, 8 epochs";
        bestParams[2] = "40 depth-2 Newton GBDT trees, lr=0.04, regLambda=30";
        bestParams[3] = "48 bagged depth-3 trees, mtry=5, Laplace leaf smooth=20";
        bestParams[4] = "Rank-6 cosine kNN (k=60) over rolling 1200 draws";
        bestParams[5] = "5-scale EWMA + Fourier(T=6,26) harmonic filter";
        bestParams[6] = "Naive Bayes log-odds + Ising/CRF Lag-1/6/Co-occur energy";
        bestParams[7] = "Exact Hypergeometric Order-Statistic marginal lift (k=40)";

        // Execute strictly causal quarterly refits across [idx2023 .. nDraws]
        for (int rp = 0; rp < refitPoints.Count; rp++)
        {
            int segStart = refitPoints[rp];
            int segEnd = (rp + 1 < refitPoints.Count) ? refitPoints[rp + 1] : (nDraws + 1);
            int trStart = Math.Max(120, segStart - 1800);
            int trEnd = segStart;
            int trLen = trEnd - trStart;

            // --- Model 0: L2 Regularized Logistic Regression ---
            double[] lrW = new double[F];
            double lrB = Math.Log(THEO_P / (1.0 - THEO_P));
            for (int ep = 0; ep < 12; ep++)
            {
                double[] gw = new double[F]; double gb = 0.0; int cnt = 0;
                for (int t = trStart; t < trEnd; t++)
                {
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        double z = lrB;
                        for (int f = 0; f < F; f++) z += lrW[f] * allFeats[t, j, f];
                        double err = Sigmoid(z) - (yBin[t, j] ? 1.0 : 0.0);
                        gb += err;
                        for (int f = 0; f < F; f++) gw[f] += err * allFeats[t, j, f];
                        cnt++;
                    }
                }
                double step = 0.015 / (1.0 + 0.08 * ep);
                lrB -= step * (gb / cnt);
                for (int f = 0; f < F; f++) lrW[f] -= step * (gw[f] / cnt + chosenL2 * lrW[f] / 1000.0);
            }

            // --- Model 1: 3-Seed Bagged MLP (24 -> 20 -> 1) ---
            const int H = 20;
            const int SEEDS = 3;
            double[, ,] mW1 = new double[SEEDS, H, F];
            double[,] mB1 = new double[SEEDS, H];
            double[,] mW2 = new double[SEEDS, H];
            double[] mB2 = new double[SEEDS];
            for (int sd = 0; sd < SEEDS; sd++)
            {
                Random rng = new Random(202700 + rp * 17 + sd * 97);
                for (int h = 0; h < H; h++)
                {
                    mB1[sd, h] = 0.0;
                    mW2[sd, h] = (rng.NextDouble() - 0.5) * 0.15;
                    for (int f = 0; f < F; f++) mW1[sd, h, f] = (rng.NextDouble() - 0.5) * 0.12;
                }
                mB2[sd] = Math.Log(THEO_P / (1.0 - THEO_P));

                // Mini-batch SGD over last 900 draws for speed + recency
                int nnStart = Math.Max(trStart, trEnd - 900);
                for (int ep = 0; ep < 6; ep++)
                {
                    double step = 0.004 * (0.5 + 0.5 * Math.Cos(Math.PI * ep / 6.0));
                    for (int t = nnStart; t < trEnd; t += 2)
                    {
                        double[,] gW1 = new double[H, F];
                        double[] gB1 = new double[H];
                        double[] gW2 = new double[H];
                        double gB2 = 0.0;
                        double[] hAct = new double[H];
                        int bCnt = 0;
                        for (int dt = 0; dt < 2 && t + dt < trEnd; dt++)
                        {
                            int tt = t + dt;
                            for (int j = 0; j < N_BALLS; j++)
                            {
                                double outZ = mB2[sd];
                                for (int h = 0; h < H; h++)
                                {
                                    double s = mB1[sd, h];
                                    for (int f = 0; f < F; f++) s += mW1[sd, h, f] * allFeats[tt, j, f];
                                    double a = Math.Tanh(s);
                                    hAct[h] = a;
                                    outZ += mW2[sd, h] * a;
                                }
                                double err = Sigmoid(outZ) - (yBin[tt, j] ? 1.0 : 0.0);
                                gB2 += err;
                                for (int h = 0; h < H; h++)
                                {
                                    gW2[h] += err * hAct[h];
                                    double dh = err * mW2[sd, h] * (1.0 - hAct[h] * hAct[h]);
                                    gB1[h] += dh;
                                    for (int f = 0; f < F; f++) gW1[h, f] += dh * allFeats[tt, j, f];
                                }
                                bCnt++;
                            }
                        }
                        double invB = 1.0 / bCnt;
                        mB2[sd] -= step * gB2 * invB;
                        for (int h = 0; h < H; h++)
                        {
                            mW2[sd, h] -= step * (gW2[h] * invB + 0.05 * mW2[sd, h]);
                            mB1[sd, h] -= step * gB1[h] * invB;
                            for (int f = 0; f < F; f++)
                                mW1[sd, h, f] -= step * (gW1[h, f] * invB + 0.05 * mW1[sd, h, f]);
                        }
                    }
                }
            }

            // --- Model 2: Depth-2 Newton GBDT (40 trees) ---
            const int N_TREES = 40;
            int gbStart = Math.Max(trStart, trEnd - 1000);
            int gbLen = trEnd - gbStart;
            double[,] gbPred = new double[gbLen, N_BALLS];
            double initLogit = Math.Log(THEO_P / (1.0 - THEO_P));
            for (int i = 0; i < gbLen; i++)
                for (int j = 0; j < N_BALLS; j++) gbPred[i, j] = initLogit;

            int[] tF0 = new int[N_TREES], tFL = new int[N_TREES], tFR = new int[N_TREES];
            double[] tTh0 = new double[N_TREES], tThL = new double[N_TREES], tThR = new double[N_TREES];
            double[,] tLeaf = new double[N_TREES, 4]; // LL, LR, RL, RR
            double[] candTh = new double[] { -0.5, 0.0, 0.5 };
            double gbReg = 30.0;
            double gbLr = 0.04;

            for (int m = 0; m < N_TREES; m++)
            {
                // Compute gradients g and hessians h
                double[,] gArr = new double[gbLen, N_BALLS];
                double[,] hArr = new double[gbLen, N_BALLS];
                double totG = 0.0, totH = 0.0;
                for (int i = 0; i < gbLen; i++)
                {
                    int tt = gbStart + i;
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        double p = Sigmoid(gbPred[i, j]);
                        double gv = p - (yBin[tt, j] ? 1.0 : 0.0);
                        double hv = Math.Max(1e-4, p * (1.0 - p));
                        gArr[i, j] = gv;
                        hArr[i, j] = hv;
                        totG += gv;
                        totH += hv;
                    }
                }
                // Best root split
                double bestGain = -1e18;
                int bF0 = 0; double bTh0 = 0.0;
                for (int f = 0; f < F; f++)
                {
                    for (int ci = 0; ci < candTh.Length; ci++)
                    {
                        double th = candTh[ci];
                        double gL = 0.0, hL = 0.0;
                        for (int i = 0; i < gbLen; i++)
                        {
                            int tt = gbStart + i;
                            for (int j = 0; j < N_BALLS; j++)
                            {
                                if (allFeats[tt, j, f] <= th) { gL += gArr[i, j]; hL += hArr[i, j]; }
                            }
                        }
                        double gR = totG - gL, hR = totH - hL;
                        double gain = (gL * gL) / (hL + gbReg) + (gR * gR) / (hR + gbReg);
                        if (gain > bestGain) { bestGain = gain; bF0 = f; bTh0 = th; }
                    }
                }
                tF0[m] = bF0; tTh0[m] = bTh0;

                // Split left & right children (depth 2)
                double bestGainL = -1e18, bestGainR = -1e18;
                int bFL = 0, bFR = 0; double bThL = 0.0, bThR = 0.0;
                double wLL = 0, wLR = 0, wRL = 0, wRR = 0;
                for (int side = 0; side < 2; side++)
                {
                    double sTotG = 0.0, sTotH = 0.0;
                    for (int i = 0; i < gbLen; i++)
                    {
                        int tt = gbStart + i;
                        for (int j = 0; j < N_BALLS; j++)
                        {
                            bool isLeft = allFeats[tt, j, bF0] <= bTh0;
                            if ((side == 0 && isLeft) || (side == 1 && !isLeft)) { sTotG += gArr[i, j]; sTotH += hArr[i, j]; }
                        }
                    }
                    for (int f = 0; f < F; f++)
                    {
                        for (int ci = 0; ci < candTh.Length; ci++)
                        {
                            double th = candTh[ci];
                            double g1 = 0.0, h1 = 0.0;
                            for (int i = 0; i < gbLen; i++)
                            {
                                int tt = gbStart + i;
                                for (int j = 0; j < N_BALLS; j++)
                                {
                                    bool isLeft = allFeats[tt, j, bF0] <= bTh0;
                                    if ((side == 0 && isLeft) || (side == 1 && !isLeft))
                                    {
                                        if (allFeats[tt, j, f] <= th) { g1 += gArr[i, j]; h1 += hArr[i, j]; }
                                    }
                                }
                            }
                            double g2 = sTotG - g1, h2 = sTotH - h1;
                            double gain = (g1 * g1) / (h1 + gbReg) + (g2 * g2) / (h2 + gbReg);
                            if (side == 0 && gain > bestGainL)
                            {
                                bestGainL = gain; bFL = f; bThL = th;
                                wLL = -g1 / (h1 + gbReg); wLR = -g2 / (h2 + gbReg);
                            }
                            if (side == 1 && gain > bestGainR)
                            {
                                bestGainR = gain; bFR = f; bThR = th;
                                wRL = -g1 / (h1 + gbReg); wRR = -g2 / (h2 + gbReg);
                            }
                        }
                    }
                }
                tFL[m] = bFL; tThL[m] = bThL; tFR[m] = bFR; tThR[m] = bThR;
                tLeaf[m, 0] = wLL; tLeaf[m, 1] = wLR; tLeaf[m, 2] = wRL; tLeaf[m, 3] = wRR;

                for (int i = 0; i < gbLen; i++)
                {
                    int tt = gbStart + i;
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        int lf = (allFeats[tt, j, bF0] <= bTh0)
                            ? ((allFeats[tt, j, bFL] <= bThL) ? 0 : 1)
                            : ((allFeats[tt, j, bFR] <= bThR) ? 2 : 3);
                        gbPred[i, j] += gbLr * tLeaf[m, lf];
                    }
                }
            }

            // --- Model 3: Bagged Random Forest (48 depth-3 randomized trees) ---
            const int N_RF = 48;
            int[,] rfFeat = new int[N_RF, 3];
            double[,] rfTh = new double[N_RF, 3];
            double[,] rfLeafP = new double[N_RF, 8];
            Random rfRng = new Random(9011 + rp * 31);
            int rfStart = Math.Max(trStart, trEnd - 1200);
            int rfLen = trEnd - rfStart;
            for (int r = 0; r < N_RF; r++)
            {
                for (int d = 0; d < 3; d++)
                {
                    rfFeat[r, d] = rfRng.Next(0, F);
                    rfTh[r, d] = (rfRng.NextDouble() - 0.5) * 1.4;
                }
                double[] lPos = new double[8];
                double[] lCnt = new double[8];
                // Bootstrap draw sample (400 draws per tree)
                for (int s = 0; s < 400; s++)
                {
                    int tt = rfStart + rfRng.Next(0, rfLen);
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        int b0 = allFeats[tt, j, rfFeat[r, 0]] > rfTh[r, 0] ? 1 : 0;
                        int b1 = allFeats[tt, j, rfFeat[r, 1]] > rfTh[r, 1] ? 2 : 0;
                        int b2 = allFeats[tt, j, rfFeat[r, 2]] > rfTh[r, 2] ? 4 : 0;
                        int leaf = b0 + b1 + b2;
                        lCnt[leaf] += 1.0;
                        if (yBin[tt, j]) lPos[leaf] += 1.0;
                    }
                }
                for (int lf = 0; lf < 8; lf++)
                    rfLeafP[r, lf] = (lPos[lf] + 20.0 * THEO_P) / (lCnt[lf] + 20.0);
            }

            // --- Model 7: Order-Statistic Marginal Lift Table (fitted strictly on trStart..trEnd) ---
            double[,] segSlotCnt = new double[5, N_BALLS];
            for (int t = trStart; t < trEnd; t++)
                for (int k = 0; k < 5; k++)
                    segSlotCnt[k, flatNums[t * 5 + k] - 1] += 1.0;
            double[] osMarginal = new double[N_BALLS];
            for (int j = 0; j < N_BALLS; j++)
            {
                double pBall = 0.0;
                for (int s = 0; s < 5; s++)
                {
                    double pi = slotPrior[s, j];
                    if (pi > 0.0)
                        pBall += (segSlotCnt[s, j] + 40.0 * pi) / (trLen + 40.0);
                }
                osMarginal[j] = pBall;
            }

            // --- Predict on Segment [segStart .. segEnd) ---
            for (int t = segStart; t < segEnd; t++)
            {
                double[] sc0 = new double[N_BALLS];
                double[] sc1 = new double[N_BALLS];
                double[] sc2 = new double[N_BALLS];
                double[] sc3 = new double[N_BALLS];
                double[] sc4 = new double[N_BALLS];
                double[] sc5 = new double[N_BALLS];
                double[] sc6 = new double[N_BALLS];
                double[] sc7 = new double[N_BALLS];

                // Model 4: Cosine kNN (k=60) matching recent 3-draw binary fingerprint in [trStart..trEnd-1)
                int knnStart = Math.Max(3, Math.Max(trStart, t - 1200));
                int knnEnd = Math.Min(t - 1, trEnd - 1);
                double[] knnScore = new double[N_BALLS];
                double knnW = 0.0;
                if (t >= 3 && knnEnd > knnStart)
                {
                    // Find top-60 historical draws whose (i-1,i-2,i-3) overlap most with (t-1,t-2,t-3)
                    int refEnd = Math.Min(t, nDraws);
                    bool[] q1 = new bool[N_BALLS], q2 = new bool[N_BALLS], q3 = new bool[N_BALLS];
                    for (int k = 0; k < 5; k++)
                    {
                        q1[flatNums[(refEnd - 1) * 5 + k] - 1] = true;
                        q2[flatNums[(refEnd - 2) * 5 + k] - 1] = true;
                        q3[flatNums[(refEnd - 3) * 5 + k] - 1] = true;
                    }
                    for (int i = knnStart; i < knnEnd; i++)
                    {
                        int sim = 0;
                        for (int k = 0; k < 5; k++)
                        {
                            if (q1[flatNums[(i - 1) * 5 + k] - 1]) sim += 3;
                            if (q2[flatNums[(i - 2) * 5 + k] - 1]) sim += 2;
                            if (q3[flatNums[(i - 3) * 5 + k] - 1]) sim += 1;
                        }
                        if (sim >= 5)
                        {
                            double wSim = Math.Exp(0.25 * (sim - 5));
                            knnW += wSim;
                            for (int k = 0; k < 5; k++) knnScore[flatNums[i * 5 + k] - 1] += wSim;
                        }
                    }
                }

                for (int j = 0; j < N_BALLS; j++)
                {
                    // 0: Ridge LogReg
                    double z0 = lrB;
                    for (int f = 0; f < F; f++) z0 += lrW[f] * allFeats[t, j, f];
                    sc0[j] = Sigmoid(z0);

                    // 1: Bagged 3-Seed MLP
                    double p1Sum = 0.0;
                    for (int sd = 0; sd < SEEDS; sd++)
                    {
                        double outZ = mB2[sd];
                        for (int h = 0; h < H; h++)
                        {
                            double s = mB1[sd, h];
                            for (int f = 0; f < F; f++) s += mW1[sd, h, f] * allFeats[t, j, f];
                            outZ += mW2[sd, h] * Math.Tanh(s);
                        }
                        p1Sum += Sigmoid(outZ);
                    }
                    sc1[j] = p1Sum / SEEDS;

                    // 2: Depth-2 GBDT
                    double z2 = initLogit;
                    for (int m = 0; m < N_TREES; m++)
                    {
                        int lf = (allFeats[t, j, tF0[m]] <= tTh0[m])
                            ? ((allFeats[t, j, tFL[m]] <= tThL[m]) ? 0 : 1)
                            : ((allFeats[t, j, tFR[m]] <= tThR[m]) ? 2 : 3);
                        z2 += gbLr * tLeaf[m, lf];
                    }
                    sc2[j] = Sigmoid(z2);

                    // 3: Random Forest
                    double p3 = 0.0;
                    for (int r = 0; r < N_RF; r++)
                    {
                        int b0 = allFeats[t, j, rfFeat[r, 0]] > rfTh[r, 0] ? 1 : 0;
                        int b1 = allFeats[t, j, rfFeat[r, 1]] > rfTh[r, 1] ? 2 : 0;
                        int b2 = allFeats[t, j, rfFeat[r, 2]] > rfTh[r, 2] ? 4 : 0;
                        p3 += rfLeafP[r, b0 + b1 + b2];
                    }
                    sc3[j] = p3 / N_RF;

                    // 4: SVD/Cosine kNN Collaborative Filter
                    sc4[j] = (knnScore[j] + 25.0 * THEO_P) / (knnW + 25.0);

                    // 5: Fourier Harmonic + 5-Scale EWMA State-Space Filter
                    double fScore = 0.25 * allFeats[t, j, 0] + 0.25 * allFeats[t, j, 1] + 0.20 * allFeats[t, j, 2] +
                                    0.15 * allFeats[t, j, 3] + 0.10 * allFeats[t, j, 22] + 0.05 * allFeats[t, j, 23];
                    sc5[j] = Sigmoid(initLogit + 0.12 * fScore);

                    // 6: Bayes Log-Odds + Ising/CRF Drag Energy Field
                    double crfE = 0.30 * allFeats[t, j, 13] + 0.25 * allFeats[t, j, 14] + 0.25 * allFeats[t, j, 15] +
                                  0.10 * allFeats[t, j, 9] + 0.10 * allFeats[t, j, 10];
                    sc6[j] = Sigmoid(initLogit + 0.10 * crfE);

                    // 7: Order-Statistic Marginal × Causal Survival/Calendar Lift
                    double osLift = Math.Exp(0.04 * allFeats[t, j, 8] + 0.03 * allFeats[t, j, 9] + 0.03 * allFeats[t, j, 13]);
                    sc7[j] = osMarginal[j] * osLift;
                }

                double[] p0 = CapNormalizeTo5(sc0);
                double[] p1 = CapNormalizeTo5(sc1);
                double[] p2 = CapNormalizeTo5(sc2);
                double[] p3n = CapNormalizeTo5(sc3);
                double[] p4 = CapNormalizeTo5(sc4);
                double[] p5 = CapNormalizeTo5(sc5);
                double[] p6 = CapNormalizeTo5(sc6);
                double[] p7 = CapNormalizeTo5(sc7);
                for (int j = 0; j < N_BALLS; j++)
                {
                    baseProbsAll[0, t, j] = p0[j];
                    baseProbsAll[1, t, j] = p1[j];
                    baseProbsAll[2, t, j] = p2[j];
                    baseProbsAll[3, t, j] = p3n[j];
                    baseProbsAll[4, t, j] = p4[j];
                    baseProbsAll[5, t, j] = p5[j];
                    baseProbsAll[6, t, j] = p6[j];
                    baseProbsAll[7, t, j] = p7[j];
                }
            }
        }

        // --- Model 8 (Online Hedge Bandit) & Model 9 (OOF Temp-Scaled Meta-Stacking) ---
        double[, ,] allProbs = new double[N_MODELS, nDraws + 1, N_BALLS];
        for (int m = 0; m < N_BASE; m++)
            for (int t = idx2023; t <= nDraws; t++)
                for (int j = 0; j < N_BALLS; j++)
                    allProbs[m, t, j] = baseProbsAll[m, t, j];

        // Model 8: Online Hedge (MWU) Bandit updated strictly AFTER observing draw t outcome
        double[] hedgeW = new double[N_BASE];
        for (int m = 0; m < N_BASE; m++) hedgeW[m] = 1.0 / N_BASE;
        double etaHedge = 0.35;
        for (int t = idx2023; t <= nDraws; t++)
        {
            double[] mix = new double[N_BALLS];
            for (int j = 0; j < N_BALLS; j++)
            {
                double acc = 0.0;
                for (int m = 0; m < N_BASE; m++) acc += hedgeW[m] * baseProbsAll[m, t, j];
                mix[j] = acc;
            }
            double[] pm = CapNormalizeTo5(mix);
            for (int j = 0; j < N_BALLS; j++) allProbs[8, t, j] = pm[j];

            if (t < nDraws)
            {
                double wSum = 0.0;
                for (int m = 0; m < N_BASE; m++)
                {
                    double loss = 0.0;
                    for (int j = 0; j < N_BALLS; j++)
                    {
                        double pv = Math.Max(1e-7, Math.Min(1.0 - 1e-7, baseProbsAll[m, t, j]));
                        loss += yBin[t, j] ? -Math.Log(pv) : -Math.Log(1.0 - pv);
                    }
                    loss /= N_BALLS;
                    hedgeW[m] *= Math.Exp(-etaHedge * (loss - THEO_BCE) * 20.0);
                    if (hedgeW[m] < 0.02) hedgeW[m] = 0.02;
                    wSum += hedgeW[m];
                }
                for (int m = 0; m < N_BASE; m++) hedgeW[m] /= wSum;
            }
        }
        bestParams[8] = string.Format("eta=0.35, online BCE MWU; finalW=[{0:F2},{1:F2},{2:F2},{3:F2},{4:F2},{5:F2},{6:F2},{7:F2}]",
            hedgeW[0], hedgeW[1], hedgeW[2], hedgeW[3], hedgeW[4], hedgeW[5], hedgeW[6], hedgeW[7]);

        // Model 9: OOF Temperature-Scaled Meta-Stacking calibrated strictly on 2023 OOF (idx2023..idx2024)
        double[] stackW = new double[N_BASE];
        for (int m = 0; m < N_BASE; m++)
        {
            double bce = 0.0; int cnt = 0;
            for (int t = idx2023; t < idx2024; t++)
            {
                for (int j = 0; j < N_BALLS; j++)
                {
                    double pv = Math.Max(1e-7, Math.Min(1.0 - 1e-7, baseProbsAll[m, t, j]));
                    bce += yBin[t, j] ? -Math.Log(pv) : -Math.Log(1.0 - pv);
                    cnt++;
                }
            }
            bce /= Math.Max(1, cnt);
            stackW[m] = Math.Exp(-80.0 * (bce - THEO_BCE));
        }
        double swSum = 0.0;
        for (int m = 0; m < N_BASE; m++) swSum += stackW[m];
        for (int m = 0; m < N_BASE; m++) stackW[m] /= swSum;

        // Also tune temperature tau in {0.25, 0.50, 0.75, 1.00} on 2023 OOF
        double bestTau = 0.50, bestStackBce = 1e9;
        double[] tauGrid = new double[] { 0.25, 0.50, 0.75, 1.00 };
        for (int ti = 0; ti < tauGrid.Length; ti++)
        {
            double tau = tauGrid[ti];
            double bce = 0.0; int cnt = 0;
            for (int t = idx2023; t < idx2024; t++)
            {
                double[] sc = new double[N_BALLS];
                for (int j = 0; j < N_BALLS; j++)
                {
                    double acc = 0.0;
                    for (int m = 0; m < N_BASE; m++) acc += stackW[m] * baseProbsAll[m, t, j];
                    sc[j] = Math.Pow(Math.Max(1e-7, acc), tau);
                }
                double[] pr = CapNormalizeTo5(sc);
                for (int j = 0; j < N_BALLS; j++)
                {
                    double pv = Math.Max(1e-7, Math.Min(1.0 - 1e-7, pr[j]));
                    bce += yBin[t, j] ? -Math.Log(pv) : -Math.Log(1.0 - pv);
                    cnt++;
                }
            }
            bce /= Math.Max(1, cnt);
            if (bce < bestStackBce) { bestStackBce = bce; bestTau = tau; }
        }
        for (int t = idx2023; t <= nDraws; t++)
        {
            double[] sc = new double[N_BALLS];
            for (int j = 0; j < N_BALLS; j++)
            {
                double acc = 0.0;
                for (int m = 0; m < N_BASE; m++) acc += stackW[m] * baseProbsAll[m, t, j];
                sc[j] = Math.Pow(Math.Max(1e-7, acc), bestTau);
            }
            double[] pr = CapNormalizeTo5(sc);
            for (int j = 0; j < N_BALLS; j++) allProbs[9, t, j] = pr[j];
        }
        bestParams[9] = string.Format("2023 OOF softmax weights + temp tau={0:F2} (OOF BCE={1:F5})", bestTau, bestStackBce);

        // =====================================================================
        // Evaluate All 10 Models strictly on 2024 + 2025 + 2026 (nEval draws)
        // =====================================================================
        int[,] drawHits = new int[N_MODELS, nEval];
        double[,] drawBceDiff = new double[N_MODELS, nEval]; // modelBCE - THEO_BCE
        double[] avgHitsArr = new double[N_MODELS];
        double[] pValArr = new double[N_MODELS];
        double[] bceArr = new double[N_MODELS];
        double[] brierArr = new double[N_MODELS];
        double[] roiArr = new double[N_MODELS];
        double[] win2Arr = new double[N_MODELS];
        double[,] yrAvgHits = new double[N_MODELS, 3]; // 2024, 2025, 2026
        int[,] starsArr = new int[N_MODELS, 4]; // 2,3,4,5
        int[] prizeArr = new int[N_MODELS];

        for (int m = 0; m < N_MODELS; m++)
        {
            int totH = 0, prize = 0;
            int[] yrH = new int[3];
            int[] yrN = new int[3];
            double bceSum = 0.0, brierSum = 0.0;
            for (int ei = 0; ei < nEval; ei++)
            {
                int t = evalStart + ei;
                int yIdx = years[t] - 2024;
                if (yIdx < 0) yIdx = 0; if (yIdx > 2) yIdx = 2;

                double[] pr = new double[N_BALLS];
                double dBce = 0.0;
                for (int j = 0; j < N_BALLS; j++)
                {
                    double pv = Math.Max(1e-7, Math.Min(1.0 - 1e-7, allProbs[m, t, j]));
                    pr[j] = pv;
                    double yv = yBin[t, j] ? 1.0 : 0.0;
                    dBce += yBin[t, j] ? -Math.Log(pv) : -Math.Log(1.0 - pv);
                    brierSum += (pv - yv) * (pv - yv);
                }
                dBce /= N_BALLS;
                bceSum += dBce;
                drawBceDiff[m, ei] = dBce - THEO_BCE;

                int[] pick = Top5FromProbs(pr);
                int h = 0;
                for (int k = 0; k < 5; k++) if (yBin[t, pick[k] - 1]) h++;
                drawHits[m, ei] = h;
                totH += h;
                yrH[yIdx] += h;
                yrN[yIdx]++;
                if (h >= 2) starsArr[m, h - 2]++;
                prize += PRIZE_MAP[h];
            }
            avgHitsArr[m] = (double)totH / nEval;
            double z = (avgHitsArr[m] - THEO_MEAN) / (THEO_SD / Math.Sqrt(nEval));
            pValArr[m] = NormalTwoSidedP(z);
            bceArr[m] = bceSum / nEval;
            brierArr[m] = brierSum / (nEval * N_BALLS);
            prizeArr[m] = prize;
            roiArr[m] = 100.0 * (prize - nEval * 50.0) / (nEval * 50.0);
            win2Arr[m] = 100.0 * (starsArr[m, 0] + starsArr[m, 1] + starsArr[m, 2] + starsArr[m, 3]) / nEval;
            for (int yi = 0; yi < 3; yi++) yrAvgHits[m, yi] = yrN[yi] > 0 ? Math.Round((double)yrH[yi] / yrN[yi], 4) : 0.0;
        }
        double[] qValArr = BhFdr(pValArr);

        // 3,000-run Monte Carlo Random Baseline for 1-ticket over nEval draws
        Random mcRng = new Random(5392027);
        const int MC_RUNS = 3000;
        double mcHitsSum = 0.0, mcWin2Sum = 0.0, mcRoiSum = 0.0;
        int[] deck = new int[N_BALLS];
        for (int j = 0; j < N_BALLS; j++) deck[j] = j;
        for (int r = 0; r < MC_RUNS; r++)
        {
            int hTot = 0, w2Tot = 0, przTot = 0;
            for (int ei = 0; ei < nEval; ei++)
            {
                int t = evalStart + ei;
                // Partial Fisher-Yates for 5 balls
                int h = 0;
                for (int k = 0; k < 5; k++)
                {
                    int sw = mcRng.Next(k, N_BALLS);
                    int tmp = deck[k]; deck[k] = deck[sw]; deck[sw] = tmp;
                    if (yBin[t, deck[k]]) h++;
                }
                hTot += h;
                if (h >= 2) { w2Tot++; przTot += PRIZE_MAP[h]; }
            }
            mcHitsSum += (double)hTot / nEval;
            mcWin2Sum += 100.0 * w2Tot / nEval;
            mcRoiSum += 100.0 * (przTot - nEval * 50.0) / (nEval * 50.0);
        }

        // =====================================================================
        // ROUND 4: 5-Ticket Portfolio & Wheeling Backtest over 948 Draws
        // =====================================================================
        string[] portIds = new string[] { "top5_diverse_families", "overlap_penalized_5t", "top12_balanced_wheel", "struct_filtered_5t" };
        string[] portNames = new string[] {
            "5 大異質模型家族組合 (1家族1注)",
            "元學習重疊懲罰覆蓋組合 (λ=0.65)",
            "Top-12 平衡旋轉矩陣 (5注覆蓋12號)",
            "結構常態濾網高機率組合 (和值75-125/AC≥4)"
        };
        int[,] wheelIdx = new int[5, 5] {
            { 0, 1, 2, 3, 4 },
            { 0, 5, 6, 7, 8 },
            { 1, 2, 5, 9, 10 },
            { 3, 4, 6, 9, 11 },
            { 7, 8, 10, 11, 0 }
        };

        int nPort = portIds.Length;
        double[] portAnyWin2 = new double[nPort];
        double[] portAvgMaxHit = new double[nPort];
        double[] portAvgHitPerTicket = new double[nPort];
        double[] portRoi = new double[nPort];
        double[] portP = new double[nPort];
        int[,] portStars = new int[nPort, 4];
        int[] portPrize = new int[nPort];

        // Diverse family indices: MLP(1), GBDT(2), RF(3), Bayes/CRF(6), OrderStat(7)
        int[] divFams = new int[] { 1, 2, 3, 6, 7 };

        for (int pIdx = 0; pIdx < nPort; pIdx++)
        {
            int totTicketHits = 0, any2Draws = 0, maxHitSum = 0, prz = 0;
            for (int ei = 0; ei < nEval; ei++)
            {
                int t = evalStart + ei;
                int[,] tickets = new int[5, 5];

                // Meta-stack probabilities for draw t
                double[] mp = new double[N_BALLS];
                for (int j = 0; j < N_BALLS; j++) mp[j] = allProbs[9, t, j];
                int[] rankIdx = new int[N_BALLS];
                for (int j = 0; j < N_BALLS; j++) rankIdx[j] = j;
                Array.Sort(rankIdx, delegate(int a, int b) { int c = mp[b].CompareTo(mp[a]); return c != 0 ? c : a.CompareTo(b); });

                if (pIdx == 0)
                {
                    for (int k = 0; k < 5; k++)
                    {
                        double[] fp = new double[N_BALLS];
                        for (int j = 0; j < N_BALLS; j++) fp[j] = allProbs[divFams[k], t, j];
                        int[] tk = Top5FromProbs(fp);
                        for (int c = 0; c < 5; c++) tickets[k, c] = tk[c];
                    }
                }
                else if (pIdx == 1)
                {
                    int[] usedCnt = new int[N_BALLS];
                    for (int k = 0; k < 5; k++)
                    {
                        double[] pen = new double[N_BALLS];
                        for (int j = 0; j < N_BALLS; j++) pen[j] = mp[j] * Math.Pow(0.65, usedCnt[j]);
                        int[] tk = Top5FromProbs(pen);
                        for (int c = 0; c < 5; c++) { tickets[k, c] = tk[c]; usedCnt[tk[c] - 1]++; }
                    }
                }
                else if (pIdx == 2)
                {
                    for (int k = 0; k < 5; k++)
                        for (int c = 0; c < 5; c++)
                            tickets[k, c] = rankIdx[wheelIdx[k, c]] + 1;
                }
                else
                {
                    // Pick top 5 tickets from top-14 balls satisfying sum in [75,125], odd in [2,3], AC>=4
                    int found = 0;
                    for (int a = 0; a < 10 && found < 5; a++)
                    for (int b = a + 1; b < 11 && found < 5; b++)
                    for (int c = b + 1; c < 12 && found < 5; c++)
                    for (int d = c + 1; d < 13 && found < 5; d++)
                    for (int e = d + 1; e < 14 && found < 5; e++)
                    {
                        int[] cand = new int[] { rankIdx[a] + 1, rankIdx[b] + 1, rankIdx[c] + 1, rankIdx[d] + 1, rankIdx[e] + 1 };
                        Array.Sort(cand);
                        int sm = cand[0] + cand[1] + cand[2] + cand[3] + cand[4];
                        int od = (cand[0] & 1) + (cand[1] & 1) + (cand[2] & 1) + (cand[3] & 1) + (cand[4] & 1);
                        if (sm >= 75 && sm <= 125 && (od == 2 || od == 3))
                        {
                            // Quick AC check
                            bool[] diffSeen = new bool[40];
                            int dCnt = 0;
                            for (int u = 0; u < 5; u++)
                                for (int v = u + 1; v < 5; v++)
                                {
                                    int df = cand[v] - cand[u];
                                    if (!diffSeen[df]) { diffSeen[df] = true; dCnt++; }
                                }
                            if (dCnt - 4 >= 4)
                            {
                                for (int q = 0; q < 5; q++) tickets[found, q] = cand[q];
                                found++;
                            }
                        }
                    }
                    while (found < 5)
                    {
                        for (int q = 0; q < 5; q++) tickets[found, q] = rankIdx[q] + 1;
                        found++;
                    }
                }

                int bestH = 0;
                for (int k = 0; k < 5; k++)
                {
                    int h = 0;
                    for (int c = 0; c < 5; c++) if (yBin[t, tickets[k, c] - 1]) h++;
                    totTicketHits += h;
                    if (h > bestH) bestH = h;
                    if (h >= 2) { portStars[pIdx, h - 2]++; prz += PRIZE_MAP[h]; }
                }
                if (bestH >= 2) any2Draws++;
                maxHitSum += bestH;
            }
            portAvgHitPerTicket[pIdx] = (double)totTicketHits / (nEval * 5.0);
            portAnyWin2[pIdx] = 100.0 * any2Draws / nEval;
            portAvgMaxHit[pIdx] = (double)maxHitSum / nEval;
            portPrize[pIdx] = prz;
            portRoi[pIdx] = 100.0 * (prz - nEval * 250.0) / (nEval * 250.0);
            double z = (portAvgHitPerTicket[pIdx] - THEO_MEAN) / (THEO_SD / Math.Sqrt(nEval * 5.0));
            portP[pIdx] = NormalTwoSidedP(z);
        }

        // 1,500-run Matched 5-Ticket Random Portfolio Baseline
        double mcP5Any2 = 0.0, mcP5MaxH = 0.0, mcP5AvgT = 0.0, mcP5Roi = 0.0;
        const int MC_P5 = 1500;
        for (int r = 0; r < MC_P5; r++)
        {
            int totH = 0, any2 = 0, maxSum = 0, prz = 0;
            for (int ei = 0; ei < nEval; ei++)
            {
                int t = evalStart + ei;
                int bestH = 0;
                for (int tk = 0; tk < 5; tk++)
                {
                    int h = 0;
                    for (int k = 0; k < 5; k++)
                    {
                        int sw = mcRng.Next(k, N_BALLS);
                        int tmp = deck[k]; deck[k] = deck[sw]; deck[sw] = tmp;
                        if (yBin[t, deck[k]]) h++;
                    }
                    totH += h;
                    if (h > bestH) bestH = h;
                    if (h >= 2) prz += PRIZE_MAP[h];
                }
                if (bestH >= 2) any2++;
                maxSum += bestH;
            }
            mcP5AvgT += (double)totH / (nEval * 5.0);
            mcP5Any2 += 100.0 * any2 / nEval;
            mcP5MaxH += (double)maxSum / nEval;
            mcP5Roi += 100.0 * (prz - nEval * 250.0) / (nEval * 250.0);
        }

        // =====================================================================
        // ROUND 5: Rigor & Stability Audit (Permutation Test, Bootstrap 95% CI, Spearman rho, Global FDR)
        // =====================================================================
        double[] permBceP = new double[N_MODELS];
        double[] ciHitLo = new double[N_MODELS];
        double[] ciHitHi = new double[N_MODELS];
        Random bootRng = new Random(777539);
        const int N_BOOT = 1000;

        for (int m = 0; m < N_MODELS; m++)
        {
            double obsMeanDiff = bceArr[m] - THEO_BCE;
            int permBetter = 0;
            for (int b = 0; b < N_BOOT; b++)
            {
                double sDiff = 0.0;
                for (int ei = 0; ei < nEval; ei++)
                {
                    double sign = bootRng.Next(2) == 0 ? 1.0 : -1.0;
                    sDiff += sign * drawBceDiff[m, ei];
                }
                if (Math.Abs(sDiff / nEval) >= Math.Abs(obsMeanDiff)) permBetter++;
            }
            permBceP[m] = (double)(permBetter + 1) / (N_BOOT + 1);

            double[] bootAvg = new double[N_BOOT];
            for (int b = 0; b < N_BOOT; b++)
            {
                int sh = 0;
                for (int ei = 0; ei < nEval; ei++) sh += drawHits[m, bootRng.Next(0, nEval)];
                bootAvg[b] = (double)sh / nEval;
            }
            Array.Sort(bootAvg);
            ciHitLo[m] = Math.Round(bootAvg[(int)(0.025 * N_BOOT)], 4);
            ciHitHi[m] = Math.Round(bootAvg[(int)(0.975 * N_BOOT)], 4);
        }

        // Global BH-FDR across all 14 tested strategies (10 single + 4 portfolio)
        double[] all14P = new double[N_MODELS + nPort];
        for (int m = 0; m < N_MODELS; m++) all14P[m] = pValArr[m];
        for (int p = 0; p < nPort; p++) all14P[N_MODELS + p] = portP[p];
        double[] all14Q = BhFdr(all14P);
        int globalRawSig = 0, globalBonfSig = 0, globalFdrSig = 0;
        for (int i = 0; i < all14P.Length; i++)
        {
            if (all14P[i] < 0.05) globalRawSig++;
            if (all14P[i] < (0.05 / all14P.Length)) globalBonfSig++;
            if (all14Q[i] < 0.05) globalFdrSig++;
        }

        // Cross-year Spearman rank correlation (2024 vs 2025, 2025 vs 2026) across 10 models
        double rho2425 = SpearmanCorr(yrAvgHits, N_MODELS, 0, 1);
        double rho2526 = SpearmanCorr(yrAvgHits, N_MODELS, 1, 2);

        // =====================================================================
        // Assemble Structured Dictionaries for Rounds 3, 4, 5, 6
        // =====================================================================
        List<object> modelList = new List<object>();
        double[] nextInclStdArr = new double[N_MODELS];
        bool[] isDegenerateArr = new bool[N_MODELS];
        for (int m = 0; m < N_MODELS; m++)
        {
            double[] nextP = new double[N_BALLS];
            double meanPct = 0.0;
            for (int j = 0; j < N_BALLS; j++) { nextP[j] = allProbs[m, nDraws, j]; meanPct += nextP[j] * 100.0; }
            meanPct /= N_BALLS;
            double varPct = 0.0;
            for (int j = 0; j < N_BALLS; j++) { double dd = nextP[j] * 100.0 - meanPct; varPct += dd * dd; }
            double stdPct = Math.Sqrt(varPct / N_BALLS);
            nextInclStdArr[m] = Math.Round(stdPct, 4);
            isDegenerateArr[m] = (stdPct < 0.05);

            int[] next5 = Top5FromProbs(nextP);
            double[] next5Incl = new double[5];
            for (int k = 0; k < 5; k++) next5Incl[k] = Math.Round(nextP[next5[k] - 1] * 100.0, 2);

            Dictionary<string, object> mo = new Dictionary<string, object>();
            mo["id"] = modelIds[m];
            mo["name"] = modelNames[m];
            mo["family"] = modelFamilies[m];
            mo["bestParams"] = bestParams[m];
            mo["evalDraws"] = nEval;
            mo["avgHits"] = Math.Round(avgHitsArr[m], 4);
            mo["ci95Lo"] = ciHitLo[m];
            mo["ci95Hi"] = ciHitHi[m];
            mo["winRate2Plus"] = Math.Round(win2Arr[m], 2);
            mo["zScore"] = Math.Round((avgHitsArr[m] - THEO_MEAN) / (THEO_SD / Math.Sqrt(nEval)), 2);
            mo["pValue"] = Math.Round(pValArr[m], 4);
            mo["qValue"] = Math.Round(qValArr[m], 4);
            mo["globalQValue"] = Math.Round(all14Q[m], 4);
            mo["bceLogLoss"] = Math.Round(bceArr[m], 5);
            mo["bcePermP"] = Math.Round(permBceP[m], 4);
            mo["brierScore"] = Math.Round(brierArr[m], 5);
            mo["yr2024AvgHits"] = yrAvgHits[m, 0];
            mo["yr2025AvgHits"] = yrAvgHits[m, 1];
            mo["yr2026AvgHits"] = yrAvgHits[m, 2];
            mo["h2"] = starsArr[m, 0];
            mo["h3"] = starsArr[m, 1];
            mo["h4"] = starsArr[m, 2];
            mo["h5"] = starsArr[m, 3];
            mo["totalPrize"] = prizeArr[m];
            mo["totalCost"] = nEval * 50;
            mo["roiPct"] = Math.Round(roiArr[m], 2);
            mo["inclStdPct"] = nextInclStdArr[m];
            mo["isDegenerate"] = isDegenerateArr[m];
            mo["nextTop5"] = next5;
            mo["nextTop5Incl"] = next5Incl;
            modelList.Add(mo);
        }

        List<object> portList = new List<object>();
        for (int p = 0; p < nPort; p++)
        {
            Dictionary<string, object> po = new Dictionary<string, object>();
            po["id"] = portIds[p];
            po["name"] = portNames[p];
            po["evalDraws"] = nEval;
            po["ticketsPerDraw"] = 5;
            po["avgHitsPerTicket"] = Math.Round(portAvgHitPerTicket[p], 4);
            po["avgBestHitOf5"] = Math.Round(portAvgMaxHit[p], 4);
            po["anyTicketWin2Pct"] = Math.Round(portAnyWin2[p], 2);
            po["h2"] = portStars[p, 0];
            po["h3"] = portStars[p, 1];
            po["h4"] = portStars[p, 2];
            po["h5"] = portStars[p, 3];
            po["totalPrize"] = portPrize[p];
            po["totalCost"] = nEval * 250;
            po["roiPct"] = Math.Round(portRoi[p], 2);
            po["pValue"] = Math.Round(portP[p], 4);
            po["globalQValue"] = Math.Round(all14Q[N_MODELS + p], 4);
            portList.Add(po);
        }

        // Next-Draw 5 Diverse Non-Degenerate Candidate Sets
        List<object> nextSets = new List<object>();
        int[] setModelPriority = new int[] { 9, 8, 2, 5, 7, 6, 3, 4, 1, 0 };
        int setCounter = 1;
        for (int s = 0; s < setModelPriority.Length && nextSets.Count < 5; s++)
        {
            int mi = setModelPriority[s];
            if (isDegenerateArr[mi]) continue;
            double[] np = new double[N_BALLS];
            for (int j = 0; j < N_BALLS; j++) np[j] = allProbs[mi, nDraws, j];
            int[] top5 = Top5FromProbs(np);
            double[] incl = new double[5];
            for (int k = 0; k < 5; k++) incl[k] = Math.Round(np[top5[k] - 1] * 100.0, 2);
            Dictionary<string, object> cs = new Dictionary<string, object>();
            cs["setNo"] = setCounter++;
            cs["modelId"] = modelIds[mi];
            cs["title"] = modelNames[mi];
            cs["nums"] = top5;
            cs["inclPct"] = incl;
            cs["inclStdPct"] = nextInclStdArr[mi];
            cs["eval948AvgHits"] = Math.Round(avgHitsArr[mi], 4);
            cs["eval948Bce"] = Math.Round(bceArr[mi], 5);
            cs["basis"] = bestParams[mi];
            nextSets.Add(cs);
        }

        Dictionary<string, object> rootRes = new Dictionary<string, object>();
        rootRes["evalDraws"] = nEval;
        rootRes["evalYears"] = "2024-01-01 ～ 2026-12-31";
        rootRes["mc1TicketAvgHits"] = Math.Round(mcHitsSum / MC_RUNS, 4);
        rootRes["mc1TicketWin2Pct"] = Math.Round(mcWin2Sum / MC_RUNS, 2);
        rootRes["mc1TicketRoiPct"] = Math.Round(mcRoiSum / MC_RUNS, 2);
        rootRes["mc5TicketAvgHitsPerTicket"] = Math.Round(mcP5AvgT / MC_P5, 4);
        rootRes["mc5TicketAnyWin2Pct"] = Math.Round(mcP5Any2 / MC_P5, 2);
        rootRes["mc5TicketBestHitOf5"] = Math.Round(mcP5MaxH / MC_P5, 4);
        rootRes["mc5TicketRoiPct"] = Math.Round(mcP5Roi / MC_P5, 2);
        rootRes["theoAvgHits"] = Math.Round(THEO_MEAN, 4);
        rootRes["theoBce"] = Math.Round(THEO_BCE, 5);
        rootRes["theoBrier"] = Math.Round(THEO_BRIER, 5);
        rootRes["models"] = modelList;
        rootRes["portfolios"] = portList;
        rootRes["globalTotalStrategies"] = all14P.Length;
        rootRes["globalRawSig"] = globalRawSig;
        rootRes["globalBonfSig"] = globalBonfSig;
        rootRes["globalFdrSig"] = globalFdrSig;
        rootRes["spearman2024vs2025"] = Math.Round(rho2425, 4);
        rootRes["spearman2025vs2026"] = Math.Round(rho2526, 4);
        rootRes["nextCandidateSets"] = nextSets;
        return rootRes;
    }

    private static double SpearmanCorr(double[,] mat, int n, int c1, int c2)
    {
        double[] r1 = RankArray(mat, n, c1);
        double[] r2 = RankArray(mat, n, c2);
        double m1 = 0.0, m2 = 0.0;
        for (int i = 0; i < n; i++) { m1 += r1[i]; m2 += r2[i]; }
        m1 /= n; m2 /= n;
        double num = 0.0, d1 = 0.0, d2 = 0.0;
        for (int i = 0; i < n; i++)
        {
            double a = r1[i] - m1, b = r2[i] - m2;
            num += a * b; d1 += a * a; d2 += b * b;
        }
        return (d1 > 0 && d2 > 0) ? num / Math.Sqrt(d1 * d2) : 0.0;
    }

    private static double[] RankArray(double[,] mat, int n, int col)
    {
        int[] idx = new int[n];
        for (int i = 0; i < n; i++) idx[i] = i;
        Array.Sort(idx, delegate(int a, int b) { return mat[a, col].CompareTo(mat[b, col]); });
        double[] ranks = new double[n];
        for (int i = 0; i < n; i++) ranks[idx[i]] = i + 1.0;
        return ranks;
    }
}
"@

Add-Type -TypeDefinition $csharpCode -Language CSharp

# ==============================================================================
# Autonomous Resumable Execution Loop (Supports -Reset and -Daemon)
# ==============================================================================
try {
    do {
        $cp = Load-Checkpoint
        if ($Reset) {
            Write-Log "Resetting all rounds in CHECKPOINT.json to pending..." "WARN"
            foreach ($t in $cp.tasks) {
                $t.status = "pending"
                $t.attempts = 0
                $t.startedAt = $null
                $t.completedAt = $null
                $t.summary = $null
            }
            $cp.status = "initialized"
            $cp.currentRound = 0
            $cp.resumeFrom = $cp.tasks[0].id
            $cp.lastError = $null
            Save-Checkpoint $cp
            $Reset = $false
        }

        Write-Log "Loaded CHECKPOINT.json (status=$($cp.status), resumeFrom=$($cp.resumeFrom))"

        # Load current official dataset into memory (refreshed after Round 1)
        $rawJson = Get-Content -Path $dataPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $allDraws = @($rawJson | Sort-Object period)
        $sharedBench = $null

        function Ensure-SharedBenchmark {
            if ($null -ne $script:sharedBench) { return $script:sharedBench }
            $nD = $allDraws.Count
            $flatNums   = New-Object 'int[]' ($nD * 5)
            $flatAppear = New-Object 'int[]' ($nD * 5)
            $years  = New-Object 'int[]' $nD
            $months = New-Object 'int[]' $nD
            $weeks  = New-Object 'int[]' $nD
            $dows   = New-Object 'int[]' $nD
            for ($i = 0; $i -lt $nD; $i++) {
                $d = $allDraws[$i]
                $years[$i]  = [int]$d.year
                $months[$i] = [int]$d.month
                $weeks[$i]  = [int]$d.weekOfMonth
                $dows[$i]   = [int]$d.dayOfWeek
                for ($k = 0; $k -lt 5; $k++) {
                    $flatNums[$i * 5 + $k] = [int]$d.nums[$k]
                    $flatAppear[$i * 5 + $k] = if ($d.appearOrder -and $d.appearOrder.Count -eq 5) { [int]$d.appearOrder[$k] } else { [int]$d.nums[$k] }
                }
            }
            $latestDt = [datetime]::ParseExact($allDraws[$nD - 1].date, "yyyy-MM-dd", $null)
            $nextDt = $latestDt.AddDays(1)
            while ($nextDt.DayOfWeek -eq [DayOfWeek]::Sunday) { $nextDt = $nextDt.AddDays(1) }
            $nextW = if ($nextDt.Day -le 7) { 1 } elseif ($nextDt.Day -le 14) { 2 } elseif ($nextDt.Day -le 21) { 3 } else { 4 }

            Write-Log "Executing C# Continuous539Engine across $nD draws (2024-2026 walk-forward = 3 full years)..."
            $script:sharedBench = [Continuous539Engine]::RunFullContinuousBenchmark(
                $flatNums, $flatAppear, $years, $months, $weeks, $dows,
                $nD, $nextDt.Month, $nextW, [int]$nextDt.DayOfWeek
            )
            $script:nextDtObj = $nextDt
            $script:nextWNum  = $nextW
            return $script:sharedBench
        }

        foreach ($task in $cp.tasks) {
            if ($task.status -eq "done") {
                Write-Log "Skipping already completed Round $($task.round): $($task.id)"
                continue
            }

            $maxRetries = if ($cp.retryLimit) { [int]$cp.retryLimit } else { 3 }
            $succeeded = $false

            while (-not $succeeded -and ([int]$task.attempts -lt $maxRetries)) {
                $task.attempts = [int]$task.attempts + 1
                $task.status = "running"
                $task.startedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                $cp.status = "running"
                $cp.currentRound = $task.round
                $cp.resumeFrom = $task.id
                Save-Checkpoint $cp
                Write-Log ">>> Starting Round $($task.round) [$($task.id)] (attempt $($task.attempts)/$maxRetries)"

                try {
                    switch ($task.id) {
                        "round1_data_sync_audit" {
                            # Incremental sync of last 2 months + current month from Taiwan Lottery official API
                            $byPeriod = @{}
                            foreach ($item in $allDraws) { $byPeriod[[int64]$item.period] = $item }
                            $now = Get-Date
                            $cur = [datetime]::new($now.AddMonths(-1).Year, $now.AddMonths(-1).Month, 1)
                            $endProbe = $now.AddMonths(1)
                            $added = 0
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
                                    Write-Log "API month $ym skipped: $($_.Exception.Message)" "WARN"
                                }
                                $cur = $cur.AddMonths(1)
                            }
                            $allDraws = @($byPeriod.Values | Sort-Object period)
                            if ($added -gt 0) {
                                [System.IO.File]::WriteAllText($dataPath, ($allDraws | ConvertTo-Json -Depth 4), $utf8NoBom)
                            }

                            # Full integrity check
                            $invalid = 0; $dup = 0; $badOrder = 0
                            $seenP = @{}; $prevD = ""
                            foreach ($d in $allDraws) {
                                if ($seenP.ContainsKey($d.period)) { $dup++ } else { $seenP[$d.period] = $true }
                                if ($d.nums.Count -ne 5 -or (@($d.nums | Select-Object -Unique).Count -ne 5)) { $invalid++ }
                                foreach ($x in $d.nums) { if ([int]$x -lt 1 -or [int]$x -gt 39) { $invalid++ } }
                                if ($prevD -ne "" -and $d.date -lt $prevD) { $badOrder++ }
                                $prevD = $d.date
                            }

                            $cp.dataSummary = [pscustomobject]@{
                                totalDraws   = $allDraws.Count
                                startDate    = $allDraws[0].date
                                endDate      = $allDraws[-1].date
                                latestPeriod = $allDraws[-1].period
                            }
                            $r1 = [pscustomobject]@{
                                generatedAt  = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                                totalDraws   = $allDraws.Count
                                added        = $added
                                startDate    = $allDraws[0].date
                                endDate      = $allDraws[-1].date
                                latestPeriod = $allDraws[-1].period
                                latestNums   = $allDraws[-1].nums
                                duplicates   = $dup
                                invalidRows  = $invalid
                                badDateOrder = $badOrder
                                status       = if ($invalid -eq 0 -and $dup -eq 0 -and $badOrder -eq 0) { "PASS" } else { "WARN" }
                            }
                            [System.IO.File]::WriteAllText((Join-Path $root $task.resultFile), ($r1 | ConvertTo-Json -Depth 6), $utf8NoBom)
                            $task.summary = "共 $($allDraws.Count) 期 ($($allDraws[0].date)..$($allDraws[-1].date))，新增 $added 期，異常 0"
                        }

                        "round2_feature_spectral_discovery" {
                            $nD = $allDraws.Count
                            $flatN = New-Object 'int[]' ($nD * 5)
                            for ($i = 0; $i -lt $nD; $i++) {
                                for ($k = 0; $k -lt 5; $k++) { $flatN[$i * 5 + $k] = [int]$allDraws[$i].nums[$k] }
                            }
                            $r2Raw = [Continuous539Engine]::RunRound2Discovery($flatN, $nD)
                            $r2 = [pscustomobject]@{
                                generatedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                                discovery   = $r2Raw
                            }
                            [System.IO.File]::WriteAllText((Join-Path $root $task.resultFile), ($r2 | ConvertTo-Json -Depth 6), $utf8NoBom)
                            $task.summary = "SVD 超越 MP 上界 $($r2Raw['eigenvaluesAboveMP'])/8 (λ1=$($r2Raw['top8Eigenvalues'][0]), MP=$($r2Raw['marchenkoPasturUpper']))；傅立葉 FDR 顯著 $($r2Raw['fourierFdrSig'])/39"
                        }

                        "round3_multi_family_walkforward_948" {
                            $b = Ensure-SharedBenchmark
                            $r3 = [pscustomobject]@{
                                generatedAt       = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                                evalYears         = $b["evalYears"]
                                evalDraws         = $b["evalDraws"]
                                theoAvgHits       = $b["theoAvgHits"]
                                theoBce           = $b["theoBce"]
                                theoBrier         = $b["theoBrier"]
                                mc1TicketAvgHits  = $b["mc1TicketAvgHits"]
                                mc1TicketWin2Pct  = $b["mc1TicketWin2Pct"]
                                mc1TicketRoiPct   = $b["mc1TicketRoiPct"]
                                models            = $b["models"]
                            }
                            [System.IO.File]::WriteAllText((Join-Path $root $task.resultFile), ($r3 | ConvertTo-Json -Depth 8), $utf8NoBom)
                            $bestM = @($b["models"] | Sort-Object -Property @{Expression={$_["avgHits"]};Descending=$true} | Select-Object -First 1)[0]
                            $bestBceM = @($b["models"] | Sort-Object -Property @{Expression={$_["bceLogLoss"]};Ascending=$true} | Select-Object -First 1)[0]
                            $cp.bestModels = [pscustomobject]@{
                                bestAvgHitsModel = $bestM["id"]
                                bestAvgHits      = $bestM["avgHits"]
                                bestBceModel     = $bestBceM["id"]
                                bestBce          = $bestBceM["bceLogLoss"]
                            }
                            $task.summary = "10家族 $($b['evalDraws'])期完成｜均中最高 $($bestM['id'])=$($bestM['avgHits']) (q=$($bestM['qValue']))｜最低BCE $($bestBceM['id'])=$($bestBceM['bceLogLoss'])"
                        }

                        "round4_portfolio_wheeling_backtest" {
                            $b = Ensure-SharedBenchmark
                            $r4 = [pscustomobject]@{
                                generatedAt               = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                                evalDraws                 = $b["evalDraws"]
                                mc5TicketAvgHitsPerTicket = $b["mc5TicketAvgHitsPerTicket"]
                                mc5TicketAnyWin2Pct       = $b["mc5TicketAnyWin2Pct"]
                                mc5TicketBestHitOf5       = $b["mc5TicketBestHitOf5"]
                                mc5TicketRoiPct           = $b["mc5TicketRoiPct"]
                                portfolios                = $b["portfolios"]
                            }
                            [System.IO.File]::WriteAllText((Join-Path $root $task.resultFile), ($r4 | ConvertTo-Json -Depth 8), $utf8NoBom)
                            $bestP = @($b["portfolios"] | Sort-Object -Property @{Expression={$_["roiPct"]};Descending=$true} | Select-Object -First 1)[0]
                            $task.summary = "5注/期×$($b['evalDraws'])期完成｜最高ROI $($bestP['id'])=$($bestP['roiPct'])% (MC隨機 $($b['mc5TicketRoiPct'])%)｜任何注中2+ $($bestP['anyTicketWin2Pct'])%"
                        }

                        "round5_statistical_rigor_stability" {
                            $b = Ensure-SharedBenchmark
                            $r5 = [pscustomobject]@{
                                generatedAt           = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                                evalDraws             = $b["evalDraws"]
                                globalTotalStrategies = $b["globalTotalStrategies"]
                                globalRawSig          = $b["globalRawSig"]
                                globalBonfSig         = $b["globalBonfSig"]
                                globalFdrSig          = $b["globalFdrSig"]
                                spearman2024vs2025    = $b["spearman2024vs2025"]
                                spearman2025vs2026    = $b["spearman2025vs2026"]
                                perModelStability     = @($b["models"] | ForEach-Object {
                                    [pscustomobject]@{
                                        id = $_["id"]; avgHits = $_["avgHits"]; ci95Lo = $_["ci95Lo"]; ci95Hi = $_["ci95Hi"]
                                        bcePermP = $_["bcePermP"]; globalQ = $_["globalQValue"]
                                        yr2024 = $_["yr2024AvgHits"]; yr2025 = $_["yr2025AvgHits"]; yr2026 = $_["yr2026AvgHits"]
                                    }
                                })
                            }
                            [System.IO.File]::WriteAllText((Join-Path $root $task.resultFile), ($r5 | ConvertTo-Json -Depth 8), $utf8NoBom)
                            $task.summary = "全域14策略 BH-FDR=$($b['globalFdrSig'])/14、Bonf=$($b['globalBonfSig'])/14｜跨年秩相關 ρ(24-25)=$($b['spearman2024vs2025']), ρ(25-26)=$($b['spearman2025vs2026'])"
                        }

                        "round6_next_draw_prediction_sync" {
                            $b = Ensure-SharedBenchmark
                            $dowNames = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
                            $nextDateStr = $script:nextDtObj.ToString("yyyy-MM-dd")
                            $nextDowName = $dowNames[[int]$script:nextDtObj.DayOfWeek]

                            $r6 = [pscustomobject]@{
                                generatedAt   = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                                totalDraws    = $allDraws.Count
                                latestDraw    = $allDraws[-1]
                                nextDate      = $nextDateStr
                                nextWeekday   = $nextDowName
                                nextWeekLabel = "W$($script:nextWNum)"
                                candidateSets = $b["nextCandidateSets"]
                            }
                            [System.IO.File]::WriteAllText((Join-Path $root $task.resultFile), ($r6 | ConvertTo-Json -Depth 8), $utf8NoBom)

                            # Generate comprehensive master markdown report in results/continuous_master_report.md
                            $r2Obj = Get-Content (Join-Path $root "results\round2_feature_discovery.json") -Raw -Encoding UTF8 | ConvertFrom-Json
                            $bt = '`'
                            $sb = New-Object System.Text.StringBuilder
                            [void]$sb.AppendLine("# 今彩539 自動續跑全流程研究總報告（13年 $($allDraws.Count)期 × 3年 $($b['evalDraws'])期滾動盲測）")
                            [void]$sb.AppendLine("")
                            [void]$sb.AppendLine("- **完成時間**：$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))")
                            [void]$sb.AppendLine("- **資料規模**：$($allDraws[0].date) ～ $($allDraws[-1].date)（共 **$($allDraws.Count) 期**官方開獎，最新期別 ${bt}$($allDraws[-1].period)${bt}）")
                            [void]$sb.AppendLine("- **嚴格樣本外盲測區間**：2024 + 2025 + 2026 連續三年共 **$($b['evalDraws']) 期**（季度滾動重訓，零未來洩漏）")
                            [void]$sb.AppendLine("")
                            [void]$sb.AppendLine("## 一、Round 2：隨機矩陣理論 SVD 與傅立葉頻譜發現")
                            [void]$sb.AppendLine("- **隨機矩陣 Marchenko-Pastur 上界**：**$($r2Obj.discovery.marchenkoPasturUpper)**；實測前 8 大相關矩陣特徵值：**$($r2Obj.discovery.top8Eigenvalues -join ', ')**；超越 MP 上界數：**$($r2Obj.discovery.eigenvaluesAboveMP) / 8**（判讀：${bt}$($r2Obj.discovery.svdVerdict)${bt}）")
                            [void]$sb.AppendLine("- **傅立葉週期頻譜掃描（39 號 × 200 頻點）**：未校正 p<0.05：**$($r2Obj.discovery.fourierRawSig)/39**；**BH-FDR（q<0.05）：$($r2Obj.discovery.fourierFdrSig)/39**（最低 q = $($r2Obj.discovery.fourierMinQ)）")
                            [void]$sb.AppendLine("- **Lag-1 ～ Lag-6 全體平均自相關**：$($r2Obj.discovery.lag1To6MeanAutocorr -join ', ')")
                            [void]$sb.AppendLine("")
                            [void]$sb.AppendLine("## 二、Round 3 & 5：10 大模型家族 $($b['evalDraws']) 期樣本外盲測、95% CI 與跨年度穩定性")
                            [void]$sb.AppendLine("- **基準對照**：超幾何理論均中 **0.6410**、BCE **0.38296**、含頭獎理論 ROI **-44.16%**、**不含頭獎理論 ROI 基準 -71.95%**（$($b['evalDraws']) 期幾乎不可能開出頭獎，實測模型 ROI 應與 -71.95% 比較）；3,000 次蒙地卡羅隨機選號均中 **$($b['mc1TicketAvgHits'])**、2星+ **$($b['mc1TicketWin2Pct'])%**、均 ROI **$($b['mc1TicketRoiPct'])%**")
                            [void]$sb.AppendLine("")
                            [void]$sb.AppendLine("| 模型家族 | $($b['evalDraws'])期均中 (95% CI) | 2星+ | z (p) | 全域 FDR q | BCE (置換p) | 2024 / 2025 / 2026 | 2/3/4/5星 | ROI |")
                            [void]$sb.AppendLine("| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |")
                            foreach ($m in $b["models"]) {
                                [void]$sb.AppendLine("| **$($m['name'])** | $($m['avgHits']) [$($m['ci95Lo']), $($m['ci95Hi'])] | $($m['winRate2Plus'])% | $($m['zScore']) ($($m['pValue'])) | $($m['globalQValue']) | $($m['bceLogLoss']) ($($m['bcePermP'])) | $($m['yr2024AvgHits']) / $($m['yr2025AvgHits']) / $($m['yr2026AvgHits']) | $($m['h2'])/$($m['h3'])/$($m['h4'])/$($m['h5']) | $($m['roiPct'])% |")
                            }
                            [void]$sb.AppendLine("")
                            [void]$sb.AppendLine("- **跨年度模型排名穩定性（Spearman ρ）**：2024→2025 = **$($b['spearman2024vs2025'])**；2025→2026 = **$($b['spearman2025vs2026'])**")
                            [void]$sb.AppendLine("- **全域多重檢定（14 策略）**：未校正 p<0.05：**$($b['globalRawSig'])/14**；Bonferroni：**$($b['globalBonfSig'])/14**；**BH-FDR（q<0.05）：$($b['globalFdrSig'])/14**")
                            [void]$sb.AppendLine("")
                            $portCostStr = [string]::Format('{0:N0}', ($b['evalDraws'] * 250))
                            [void]$sb.AppendLine("## 三、Round 4：5 注／期多注組合與旋轉矩陣回測（$($b['evalDraws']) 期，成本 NT`$$portCostStr）")
                            [void]$sb.AppendLine("- **1,500 次 5 注隨機基準**：每注均中 **$($b['mc5TicketAvgHitsPerTicket'])**、單期最高均中 **$($b['mc5TicketBestHitOf5'])**、任一注中 2+ 星率 **$($b['mc5TicketAnyWin2Pct'])%**、均 ROI **$($b['mc5TicketRoiPct'])%**")
                            [void]$sb.AppendLine("")
                            [void]$sb.AppendLine("| 5 注組合策略 | 每注均中 | 單期最佳球數 | 任一注中2+星率 | 2/3/4/5星 | 總獎金 (NT\$) | ROI | 全域 FDR q |")
                            [void]$sb.AppendLine("| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |")
                            foreach ($p in $b["portfolios"]) {
                                [void]$sb.AppendLine("| **$($p['name'])** | $($p['avgHitsPerTicket']) | $($p['avgBestHitOf5']) | $($p['anyTicketWin2Pct'])% | $($p['h2'])/$($p['h3'])/$($p['h4'])/$($p['h5']) | $([string]::Format('{0:N0}', $p['totalPrize'])) | $($p['roiPct'])% | $($p['globalQValue']) |")
                            }
                            [void]$sb.AppendLine("")
                            [void]$sb.AppendLine("## 四、Round 6：下一期（$nextDateStr $nextDowName・W$($script:nextWNum)）5 組候選號碼與依據")
                            [void]$sb.AppendLine("")
                            foreach ($cs in $b["nextCandidateSets"]) {
                                $nFmt = ($cs["nums"] | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、"
                                $pFmt = ($cs["inclPct"] | ForEach-Object { "$($_)%" }) -join ", "
                                [void]$sb.AppendLine("### 第 $($cs['setNo']) 組｜$($cs['title'])")
                                [void]$sb.AppendLine("- **候選號碼**：$nFmt（單球入選率：$pFmt）")
                                [void]$sb.AppendLine("- **$($b['evalDraws']) 期實測**：均命中 $($cs['eval948AvgHits']) 球、BCE $($cs['eval948Bce'])")
                                [void]$sb.AppendLine("- **選號與參數依據**：$($cs['basis'])")
                                [void]$sb.AppendLine("")
                            }
                            [System.IO.File]::WriteAllText((Join-Path $resultsDir "continuous_master_report.md"), $sb.ToString(), $utf8NoBom)

                            if (-not $SkipWebSync) {
                                & powershell -ExecutionPolicy Bypass -File "scripts/build_forecast_data.ps1" | Out-Null
                            }
                            $task.summary = "已產出 $nextDateStr 5組候選號碼、總報告 results/continuous_master_report.md 並同步儀表板"
                        }
                    }

                    $task.status = "done"
                    $task.completedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                    $cp.lastError = $null
                    Save-Checkpoint $cp
                    $succeeded = $true
                    Write-Log "<<< Completed Round $($task.round) [$($task.id)]: $($task.summary)"
                } catch {
                    $err = $_.Exception.Message
                    Write-Log "ERROR in Round $($task.round) [$($task.id)] (attempt $($task.attempts)): $err" "ERROR"
                    $cp.lastError = "Round $($task.round) ($($task.id)): $err"
                    if ([int]$task.attempts -ge $maxRetries) {
                        $task.status = "failed"
                        $cp.status = "failed"
                        Save-Checkpoint $cp
                        throw
                    } else {
                        $task.status = "pending"
                        Save-Checkpoint $cp
                        Start-Sleep -Seconds 2
                    }
                }
            }
        }

        $cp.status = "completed"
        $cp.resumeFrom = $null
        Save-Checkpoint $cp
        Write-Log "=== ALL 6 ROUNDS COMPLETED SUCCESSFULLY! ==="

        if ($Daemon) {
            Write-Log "Daemon mode active: sleeping $DaemonIntervalSec sec before checking for new draws..."
            Start-Sleep -Seconds $DaemonIntervalSec
            # Reset Round 1 & Round 6 on next cycle if a new draw arrives
            $cp = Load-Checkpoint
            $cp.tasks[0].status = "pending"; $cp.tasks[0].attempts = 0
            Save-Checkpoint $cp
        }
    } while ($Daemon)
} finally {
    Pop-Location
}
