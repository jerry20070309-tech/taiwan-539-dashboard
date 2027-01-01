param(
    [string]$DataPath = "data/daily539.json",
    [string]$OutJsonPath = "data/advanced_models.json",
    [string]$ReportPath = "reports/539-advanced-ml-report.md"
)

$ErrorActionPreference = "Stop"

$raw = Get-Content -Path $DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
$allDraws = @($raw | Sort-Object period)
$totalDraws = $allDraws.Count

$years    = New-Object 'int[]' $totalDraws
$months   = New-Object 'int[]' $totalDraws
$weeks    = New-Object 'int[]' $totalDraws
$dows     = New-Object 'int[]' $totalDraws
$flatNums = New-Object 'int[]' ($totalDraws * 5)
$flatApp  = New-Object 'int[]' ($totalDraws * 5)

for ($i = 0; $i -lt $totalDraws; $i++) {
    $d = $allDraws[$i]
    $years[$i]  = [int]$d.year
    $months[$i] = [int]$d.month
    $weeks[$i]  = [int]$d.weekOfMonth
    $dows[$i]   = [int]$d.dayOfWeek
    for ($k = 0; $k -lt 5; $k++) {
        $flatNums[$i * 5 + $k] = [int]$d.nums[$k]
        $flatApp[$i * 5 + $k]  = if ($d.appearOrder -and $d.appearOrder.Count -eq 5) { [int]$d.appearOrder[$k] } else { [int]$d.nums[$k] }
    }
}

$latestDraw = $allDraws[$totalDraws - 1]
$latestDt = [datetime]::ParseExact($latestDraw.date, "yyyy-MM-dd", $null)
$nextDt = $latestDt.AddDays(1)
while ($nextDt.DayOfWeek -eq [DayOfWeek]::Sunday) { $nextDt = $nextDt.AddDays(1) }
$dowNames = @("週日", "週一", "週二", "週三", "週四", "週五", "週六")
$nextDateStr = $nextDt.ToString("yyyy-MM-dd")
$nextWeekday = $dowNames[[int]$nextDt.DayOfWeek]
$nextWeekNum = if ($nextDt.Day -le 7) { 1 } elseif ($nextDt.Day -le 14) { 2 } elseif ($nextDt.Day -le 21) { 3 } else { 4 }
$nextDowInt  = [int]$nextDt.DayOfWeek

$csCode = @"
using System;
using System.Collections.Generic;

public class ModelBenchmark {
    public string Id;
    public string Name;
    public string Family;
    public int EvalDraws;
    public double AvgHits;
    public double WinRate2Plus;
    public double ZScore;
    public double PValue;
    public double QValue;
    public double BceLogLoss;
    public double BrierScore;
    public int H2;
    public int H3;
    public int H4;
    public int H5;
    public long TotalPrize;
    public long TotalCost;
    public double RoiPct;
    public double[] NextProbs39;
    public int[] NextTop5;
    public double[] NextTop5InclPct;
    public double NextInclStdPct;
    public bool IsDegenerate;
    public string NextRationale;
}

public class AdvRunOutput {
    public int TotalDraws;
    public int EvalDraws;
    public double McRandomAvgHits;
    public double McRandomWin2Pct;
    public double McRandomRoiPct;
    public double TheoBceLogLoss;
    public double TheoBrier;
    public List<ModelBenchmark> Models;
}

public static class Advanced539Engine {
    static double Erfc(double x) {
        double z = Math.Abs(x);
        double t = 1.0 / (1.0 + 0.3275911 * z);
        double poly = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))));
        double res = poly * Math.Exp(-z * z);
        return x < 0 ? 2.0 - res : res;
    }
    static double NormalTwoSidedP(double z) { return Erfc(Math.Abs(z) / Math.Sqrt(2.0)); }
    static long Prize(int h) { return h==5?8000000L : h==4?20000L : h==3?300L : h==2?50L : 0L; }
    static double Sigmoid(double z) {
        if (z > 20.0) return 1.0 / (1.0 + Math.Exp(-20.0));
        if (z < -20.0) return 1.0 / (1.0 + Math.Exp(20.0));
        return 1.0 / (1.0 + Math.Exp(-z));
    }

    static double[] NormalizeShare(double[] sc) {
        double minV = double.MaxValue, maxV = double.MinValue;
        for (int n = 1; n <= 39; n++) { if (sc[n] < minV) minV = sc[n]; if (sc[n] > maxV) maxV = sc[n]; }
        double[] p = new double[40];
        double s = 0.0;
        if (minV <= 0.0) {
            for (int n = 1; n <= 39; n++) { p[n] = Math.Exp(Math.Max(-20.0, sc[n] - maxV)); s += p[n]; }
        } else {
            for (int n = 1; n <= 39; n++) { p[n] = sc[n]; s += p[n]; }
        }
        for (int n = 1; n <= 39; n++) p[n] /= s;
        return p;
    }

    static double[] ShareToCappedInclusion(double[] sh) {
        double[] p = new double[40];
        bool[] cap = new bool[40];
        for (int n = 1; n <= 39; n++) p[n] = 5.0 * sh[n];
        for (int it = 0; it < 30; it++) {
            double ex = 0.0, fs = 0.0;
            for (int n = 1; n <= 39; n++) {
                if (p[n] > 1.0) { ex += (p[n] - 1.0); p[n] = 1.0; cap[n] = true; }
                else if (!cap[n]) fs += p[n];
            }
            if (ex <= 1e-12 || fs <= 1e-12) break;
            for (int n = 1; n <= 39; n++) if (!cap[n]) p[n] += ex * (p[n] / fs);
        }
        return p;
    }

    static int[] Top5Ascending(double[] sh) {
        int[] idx = new int[39];
        for (int i = 0; i < 39; i++) idx[i] = i + 1;
        Array.Sort(idx, (a, b) => {
            int c = sh[b].CompareTo(sh[a]);
            return c != 0 ? c : a.CompareTo(b);
        });
        int[] top = new int[5];
        for (int i = 0; i < 5; i++) top[i] = idx[i];
        Array.Sort(top);
        return top;
    }

    static double Binom(int n, int k) {
        if (k < 0 || k > n) return 0.0;
        if (k == 0 || k == n) return 1.0;
        int ku = Math.Min(k, n - k);
        double r = 1.0;
        for (int i = 1; i <= ku; i++) r = r * (n - ku + i) / i;
        return r;
    }

    public static AdvRunOutput RunAll(int totalDraws, int[] years, int[] months, int[] weeks, int[] dows,
                                      int[] flatNums, int[] flatApp, int nextWeek, int nextDow) {
        int idx2024Start = -1, idx2025Start = -1, idx2026End = -1;
        for (int i = 0; i < totalDraws; i++) {
            if (years[i] == 2024 && idx2024Start < 0) idx2024Start = i;
            if (years[i] == 2025 && idx2025Start < 0) idx2025Start = i;
            if (years[i] == 2026) idx2026End = i;
        }
        int evalStart = idx2025Start; // Strict 2-full-year out-of-sample blind evaluation: 2025 + 2026 (632 draws!)
        int evalEnd   = idx2026End;
        int evalN     = evalEnd - evalStart + 1;

        // Causal presence & prefix sums
        bool[,] pres = new bool[totalDraws, 40];
        int[,] pref = new int[totalDraws + 1, 40];
        for (int t = 0; t < totalDraws; t++) {
            for (int k = 0; k < 5; k++) pres[t, flatNums[t * 5 + k]] = true;
            for (int n = 1; n <= 39; n++) pref[t + 1, n] = pref[t, n] + (pres[t, n] ? 1 : 0);
        }

        // Build strictly causal 14-feature tensor X[t][n][0..13] for t = 0..totalDraws
        // 0:freq10, 1:freq30, 2:freq100, 3:freqAll, 4:gapNorm, 5:inLag1, 6:inLag2, 7:inLag6,
        // 8:w4Rate, 9:dowRate, 10:tailL1, 11:zoneRev, 12:ewmaShortMed, 13:appearPosBias
        double[][][] X = new double[totalDraws + 1][][];
        int[] lastSeen = new int[40];
        double[] ew10 = new double[40], ew30 = new double[40], ew90 = new double[40];
        for (int n = 1; n <= 39; n++) { lastSeen[n] = -1; ew10[n] = ew30[n] = ew90[n] = 5.0 / 39.0; }

        double[,] w4C = new double[5, 40]; double[] w4T = new double[5];
        double[,] dowC = new double[7, 40]; double[] dowT = new double[7];
        double[,] tailL1 = new double[10, 10]; double[] tailDen = new double[10];
        double[,] lag1C = new double[40, 40]; double[] lag1D = new double[40];
        double[,] lag6C = new double[40, 40]; double[] lag6D = new double[40];
        double[,] coC = new double[40, 40]; double[] ballC = new double[40];
        double[,] slotC = new double[5, 40];
        double[] gapAtRisk = new double[31]; double[] gapHit = new double[31];

        // Snapshot frozen matrices at evalStart-1 (strictly <= 2024 for zero leakage in 2025-2026) and full (for 2027-01-02)
        // Even better: for streaming statistical models we update strictly causally AFTER predicting t!
        double[][,] slotPrior = new double[1][,];
        double[,] piSlot = new double[5, 40];
        double totComb = Binom(39, 5);
        for (int s = 0; s < 5; s++) {
            for (int n = 1; n <= 39; n++) piSlot[s, n] = Binom(n - 1, s) * Binom(39 - n, 4 - s) / totComb;
        }
        double[,,] condOrder = new double[5, 40, 40];
        for (int s = 0; s < 5; s++) {
            for (int pv = 0; pv <= 39; pv++) {
                double den = Binom(39 - pv, 5 - s);
                if (den > 0) for (int cn = pv + 1; cn <= 39 - (4 - s); cn++) condOrder[s, pv, cn] = Binom(39 - cn, 4 - s) / den;
            }
        }

        // Store per-draw predicted shares for models 0..6 across idx2024Start..totalDraws (so Model 7 Stacking uses 2024 OOF!)
        double[][][] modShares = new double[7][][];
        for (int m = 0; m < 7; m++) modShares[m] = new double[totalDraws + 1][];

        for (int t = 0; t <= totalDraws; t++) {
            X[t] = new double[40][];
            int wCur = (t < totalDraws) ? weeks[t] : nextWeek;
            int dCur = (t < totalDraws) ? dows[t] : nextDow;

            double[] z5 = new double[4];
            int zS = Math.Max(0, t - 5); int zL = t - zS;
            for (int j = zS; j < t; j++) {
                for (int k = 0; k < 5; k++) {
                    int b = flatNums[j * 5 + k];
                    z5[b <= 9 ? 0 : (b <= 19 ? 1 : (b <= 29 ? 2 : 3))] += 1.0;
                }
            }
            double[] zExp = new double[] { 9.0 / 39.0, 10.0 / 39.0, 10.0 / 39.0, 10.0 / 39.0 };

            for (int n = 1; n <= 39; n++) {
                double[] f = new double[14];
                int s10 = Math.Max(0, t - 10); int l10 = Math.Max(1, t - s10);
                int s30 = Math.Max(0, t - 30); int l30 = Math.Max(1, t - s30);
                int s100 = Math.Max(0, t - 100); int l100 = Math.Max(1, t - s100);
                double p0 = 5.0 / 39.0;
                f[0] = ((pref[t, n] - pref[s10, n]) / (double)l10 - p0) / 0.10;
                f[1] = ((pref[t, n] - pref[s30, n]) / (double)l30 - p0) / 0.06;
                f[2] = ((pref[t, n] - pref[s100, n]) / (double)l100 - p0) / 0.035;
                f[3] = ((ballC[n] + 30.0 * p0) / (t + 30.0) - p0) / 0.02;
                double gap = lastSeen[n] < 0 ? 7.8 : (t - lastSeen[n]);
                f[4] = (Math.Min(gap, 30.0) - 7.8) / 7.8;
                f[5] = (t >= 1 && pres[t - 1, n]) ? 1.0 : 0.0;
                f[6] = (t >= 2 && pres[t - 2, n]) ? 1.0 : 0.0;
                f[7] = (t >= 6 && pres[t - 6, n]) ? 1.0 : 0.0;
                double pW4 = (w4C[wCur, n] + 25.0 * p0) / (w4T[wCur] + 25.0);
                f[8] = (pW4 - p0) / 0.03;
                double pDow = (dCur >= 1 && dCur <= 6) ? (dowC[dCur, n] + 25.0 * p0) / (dowT[dCur] + 25.0) : p0;
                f[9] = (pDow - p0) / 0.03;

                int tail = n % 10;
                double theoTail = (tail == 0) ? (3.0 / 39.0) : (4.0 / 39.0);
                double pTail = theoTail;
                if (t >= 1) {
                    double acc = 0.0;
                    for (int k = 0; k < 5; k++) {
                        int pt = flatNums[(t - 1) * 5 + k] % 10;
                        acc += (tailL1[pt, tail] + 40.0 * theoTail) / (tailDen[pt] + 40.0);
                    }
                    pTail = acc / 5.0;
                }
                f[10] = (pTail / theoTail - 1.0) * 5.0;
                int zi = n <= 9 ? 0 : (n <= 19 ? 1 : (n <= 29 ? 2 : 3));
                double obsZ = zL > 0 ? (z5[zi] / (zL * 5.0)) : zExp[zi];
                f[11] = (zExp[zi] - obsZ) * 10.0;
                f[12] = (ew10[n] - ew90[n]) * 10.0;
                // Lag-1 drag lift feature
                double dragL1 = p0;
                if (t >= 1) {
                    double acc = 0.0;
                    for (int k = 0; k < 5; k++) {
                        int u = flatNums[(t - 1) * 5 + k];
                        acc += (lag1C[u, n] + 25.0 * p0) / (lag1D[u] + 25.0);
                    }
                    dragL1 = acc / 5.0;
                }
                f[13] = (dragL1 / p0 - 1.0) * 4.0;
                X[t][n] = f;
            }

            // Streaming causal predictions for statistical models (0, 3, 4, 5, 6) once t >= idx2024Start
            if (t >= idx2024Start) {
                double p0 = 5.0 / 39.0;

                // Model 0: Multi-Horizon EWMA + Dirichlet Bayes
                double[] sc0 = new double[40];
                for (int n = 1; n <= 39; n++) {
                    double dirP = (ballC[n] + 60.0 * p0) / (t + 60.0);
                    sc0[n] = 0.35 * dirP + 0.25 * ew90[n] + 0.25 * ew30[n] + 0.15 * ew10[n];
                }
                modShares[0][t] = NormalizeShare(sc0);

                // Model 3: Naive Bayes Log-Odds Fusion (W4 + DOW + Tail + Lag1 + Lag6 + Zone)
                double[] sc3 = new double[40];
                for (int n = 1; n <= 39; n++) {
                    double[] f = X[t][n];
                    double logOdds = 0.25 * f[8] + 0.20 * f[9] + 0.20 * f[10] + 0.15 * f[11] + 0.20 * f[13];
                    // Add Lag-6 lift
                    double d6 = p0;
                    if (t >= 6) {
                        double acc = 0.0;
                        for (int k = 0; k < 5; k++) { int u = flatNums[(t - 6) * 5 + k]; acc += (lag6C[u, n] + 25.0 * p0) / (lag6D[u] + 25.0); }
                        d6 = acc / 5.0;
                    }
                    logOdds += 0.20 * ((d6 / p0 - 1.0) * 4.0);
                    sc3[n] = Math.Exp(Math.Max(-4.0, Math.Min(4.0, 0.25 * logOdds)));
                }
                modShares[3][t] = NormalizeShare(sc3);

                // Model 4: Pairwise CRF / Ising Co-occurrence & Drag Energy Field
                double[] sc4 = new double[40];
                double baseCo = 4.0 / 38.0;
                for (int n = 1; n <= 39; n++) {
                    double eField = 0.0;
                    if (t >= 1) {
                        for (int k = 0; k < 5; k++) {
                            int u = flatNums[(t - 1) * 5 + k];
                            double pL1 = (lag1C[u, n] + 20.0 * p0) / (lag1D[u] + 20.0);
                            eField += 0.55 * Math.Log(pL1 / p0);
                            if (u != n) {
                                double pCo = (coC[u, n] + 20.0 * baseCo) / (ballC[u] + 20.0);
                                eField += 0.25 * Math.Log(pCo / baseCo);
                            }
                        }
                    }
                    if (t >= 6) {
                        for (int k = 0; k < 5; k++) {
                            int u = flatNums[(t - 6) * 5 + k];
                            double pL6 = (lag6C[u, n] + 20.0 * p0) / (lag6D[u] + 20.0);
                            eField += 0.20 * Math.Log(pL6 / p0);
                        }
                    }
                    sc4[n] = Math.Exp(Math.Max(-4.0, Math.Min(4.0, eField / 5.0)));
                }
                modShares[4][t] = NormalizeShare(sc4);

                // Model 5: Exact Hypergeometric Order-Statistic 5-Slot Marginal Lift Projection
                double[] sc5 = new double[40];
                for (int n = 1; n <= 39; n++) {
                    double margP = 0.0;
                    for (int s = 0; s < 5; s++) {
                        double pi = piSlot[s, n];
                        if (pi > 0) margP += (slotC[s, n] + 50.0 * pi) / (t + 50.0);
                    }
                    sc5[n] = margP / 5.0;
                }
                modShares[5][t] = NormalizeShare(sc5);

                // Model 6: Dynamic Survival Hazard-Rate + Kalman EWMA Shrinkage
                double[] sc6 = new double[40];
                for (int n = 1; n <= 39; n++) {
                    int g = lastSeen[n] < 0 ? 8 : Math.Min(30, t - lastSeen[n]);
                    double hz = (gapHit[g] + 80.0 * p0) / (gapAtRisk[g] + 80.0);
                    double kalman = 0.65 * hz + 0.35 * ew30[n];
                    sc6[n] = kalman;
                }
                modShares[6][t] = NormalizeShare(sc6);
            }

            // Strictly causal state update AFTER t
            if (t < totalDraws) {
                // Update gap survival curve before updating lastSeen
                for (int n = 1; n <= 39; n++) {
                    if (lastSeen[n] >= 0) {
                        int g = Math.Min(30, t - lastSeen[n]);
                        gapAtRisk[g] += 1.0;
                        if (pres[t, n]) gapHit[g] += 1.0;
                    }
                }
                w4T[weeks[t]] += 1.0;
                if (dows[t] >= 1 && dows[t] <= 6) dowT[dows[t]] += 1.0;
                for (int k = 0; k < 5; k++) {
                    int b = flatNums[t * 5 + k];
                    ballC[b] += 1.0;
                    slotC[k, b] += 1.0;
                    lastSeen[b] = t;
                    w4C[weeks[t], b] += 1.0;
                    if (dows[t] >= 1 && dows[t] <= 6) dowC[dows[t], b] += 1.0;
                    for (int k2 = 0; k2 < 5; k2++) {
                        if (k != k2) coC[b, flatNums[t * 5 + k2]] += 1.0;
                    }
                }
                if (t >= 1) {
                    for (int pk = 0; pk < 5; pk++) {
                        int u = flatNums[(t - 1) * 5 + pk];
                        lag1D[u] += 1.0;
                        int pt = u % 10;
                        for (int ck = 0; ck < 5; ck++) {
                            int v = flatNums[t * 5 + ck];
                            lag1C[u, v] += 1.0;
                            tailL1[pt, v % 10] += 1.0;
                            tailDen[pt] += 1.0;
                        }
                    }
                }
                if (t >= 6) {
                    for (int pk = 0; pk < 5; pk++) {
                        int u = flatNums[(t - 6) * 5 + pk];
                        lag6D[u] += 1.0;
                        for (int ck = 0; ck < 5; ck++) lag6C[u, flatNums[t * 5 + ck]] += 1.0;
                    }
                }
                for (int n = 1; n <= 39; n++) {
                    double y = pres[t, n] ? 1.0 : 0.0;
                    ew10[n] = (2.0 / 11.0) * y + (9.0 / 11.0) * ew10[n];
                    ew30[n] = (2.0 / 31.0) * y + (29.0 / 31.0) * ew30[n];
                    ew90[n] = (2.0 / 91.0) * y + (89.0 / 91.0) * ew90[n];
                }
            }
        }

        // =====================================================================
        // MODEL 1: 2-Layer Neural Network (MLP 14 -> 16 tanh -> 1 sigmoid)
        // Walk-Forward Annual Refit: Train <=2023 -> Predict 2024 OOF;
        // Train <=2024 -> Predict 2025; Train <=2025 -> Predict 2026; Train ALL -> Predict 2027-01-02
        // =====================================================================
        Action<int, int, int, int> runMlpWindow = (trStart, trEnd, predStart, predEnd) => {
            Random rng = new Random(2027 + trEnd);
            int H = 16;
            double[,] W1 = new double[H, 14];
            double[] b1 = new double[H];
            double[] W2 = new double[H];
            double b2 = Math.Log(5.0 / 34.0);
            for (int h = 0; h < H; h++) {
                W2[h] = (rng.NextDouble() - 0.5) * 0.15;
                for (int j = 0; j < 14; j++) W1[h, j] = (rng.NextDouble() - 0.5) * 0.15;
            }
            double l2 = 0.02;
            double lr = 0.015;
            // Mini-batch SGD (batch = 39 balls of each draw) for 6 epochs
            for (int ep = 0; ep < 6; ep++) {
                for (int t = trStart; t <= trEnd; t++) {
                    double[,] gW1 = new double[H, 14];
                    double[] gb1 = new double[H];
                    double[] gW2 = new double[H];
                    double gb2 = 0.0;
                    for (int n = 1; n <= 39; n++) {
                        double[] f = X[t][n];
                        double[] hid = new double[H];
                        double z2 = b2;
                        for (int h = 0; h < H; h++) {
                            double z1 = b1[h];
                            for (int j = 0; j < 14; j++) z1 += W1[h, j] * f[j];
                            hid[h] = Math.Tanh(z1);
                            z2 += W2[h] * hid[h];
                        }
                        double p = Sigmoid(z2);
                        double d2 = p - (pres[t, n] ? 1.0 : 0.0);
                        gb2 += d2;
                        for (int h = 0; h < H; h++) {
                            gW2[h] += d2 * hid[h];
                            double d1 = d2 * W2[h] * (1.0 - hid[h] * hid[h]);
                            gb1[h] += d1;
                            for (int j = 0; j < 14; j++) gW1[h, j] += d1 * f[j];
                        }
                    }
                    b2 -= lr * (gb2 / 39.0);
                    for (int h = 0; h < H; h++) {
                        W2[h] -= lr * (gW2[h] / 39.0 + l2 * W2[h]);
                        b1[h] -= lr * (gb1[h] / 39.0);
                        for (int j = 0; j < 14; j++) W1[h, j] -= lr * (gW1[h, j] / 39.0 + l2 * W1[h, j]);
                    }
                }
            }
            for (int t = predStart; t <= predEnd; t++) {
                double[] sc = new double[40];
                for (int n = 1; n <= 39; n++) {
                    double[] f = X[t][n];
                    double z2 = b2;
                    for (int h = 0; h < H; h++) {
                        double z1 = b1[h];
                        for (int j = 0; j < 14; j++) z1 += W1[h, j] * f[j];
                        z2 += W2[h] * Math.Tanh(z1);
                    }
                    sc[n] = Sigmoid(z2);
                }
                modShares[1][t] = NormalizeShare(sc);
            }
        };

        int idx2026Start = -1;
        for (int i = 0; i < totalDraws; i++) if (years[i] == 2026) { idx2026Start = i; break; }
        runMlpWindow(60, idx2024Start - 1, idx2024Start, idx2025Start - 1);
        runMlpWindow(60, idx2025Start - 1, idx2025Start, idx2026Start - 1);
        runMlpWindow(60, idx2026Start - 1, idx2026Start, evalEnd);
        runMlpWindow(60, totalDraws - 1, totalDraws, totalDraws);

        // =====================================================================
        // MODEL 2: Gradient Boosted Decision Stumps (GBDT, 40 rounds)
        // Walk-Forward Annual Refit (strictly causal!)
        // =====================================================================
        Action<int, int, int, int> runGbdtWindow = (trStart, trEnd, predStart, predEnd) => {
            int nT = trEnd - trStart + 1;
            int totalRows = nT * 39;
            double[] F = new double[totalRows];
            double initF = Math.Log(5.0 / 34.0);
            for (int i = 0; i < totalRows; i++) F[i] = initF;

            int rounds = 35;
            int[] stumpFeat = new int[rounds];
            double[] stumpThr = new double[rounds];
            double[] stumpLeft = new double[rounds];
            double[] stumpRight = new double[rounds];
            double nu = 0.08;
            double reg = 25.0;
            double[] thrCand = new double[] { -1.2, -0.5, 0.0, 0.5, 1.2 };

            for (int rd = 0; rd < rounds; rd++) {
                double[] grad = new double[totalRows];
                double[] hess = new double[totalRows];
                int row = 0;
                for (int t = trStart; t <= trEnd; t++) {
                    for (int n = 1; n <= 39; n++) {
                        double p = Sigmoid(F[row]);
                        grad[row] = p - (pres[t, n] ? 1.0 : 0.0);
                        hess[row] = p * (1.0 - p);
                        row++;
                    }
                }
                double bestGain = -1e18;
                int bFeat = 0; double bThr = 0.0, bL = 0.0, bR = 0.0;
                for (int fj = 0; fj < 14; fj++) {
                    foreach (double thr in thrCand) {
                        double gL = 0, hL = 0, gR = 0, hR = 0;
                        int rIdx = 0;
                        for (int t = trStart; t <= trEnd; t++) {
                            for (int n = 1; n <= 39; n++) {
                                if (X[t][n][fj] <= thr) { gL += grad[rIdx]; hL += hess[rIdx]; }
                                else { gR += grad[rIdx]; hR += hess[rIdx]; }
                                rIdx++;
                            }
                        }
                        double gain = 0.5 * ((gL * gL) / (hL + reg) + (gR * gR) / (hR + reg));
                        if (gain > bestGain) {
                            bestGain = gain; bFeat = fj; bThr = thr;
                            bL = -gL / (hL + reg); bR = -gR / (hR + reg);
                        }
                    }
                }
                stumpFeat[rd] = bFeat; stumpThr[rd] = bThr; stumpLeft[rd] = bL; stumpRight[rd] = bR;
                int uIdx = 0;
                for (int t = trStart; t <= trEnd; t++) {
                    for (int n = 1; n <= 39; n++) {
                        F[uIdx] += nu * (X[t][n][bFeat] <= bThr ? bL : bR);
                        uIdx++;
                    }
                }
            }

            for (int t = predStart; t <= predEnd; t++) {
                double[] sc = new double[40];
                for (int n = 1; n <= 39; n++) {
                    double z = initF;
                    for (int rd = 0; rd < rounds; rd++) {
                        z += nu * (X[t][n][stumpFeat[rd]] <= stumpThr[rd] ? stumpLeft[rd] : stumpRight[rd]);
                    }
                    sc[n] = Sigmoid(z);
                }
                modShares[2][t] = NormalizeShare(sc);
            }
        };

        runGbdtWindow(60, idx2024Start - 1, idx2024Start, idx2025Start - 1);
        runGbdtWindow(60, idx2025Start - 1, idx2025Start, idx2026Start - 1);
        runGbdtWindow(60, idx2026Start - 1, idx2026Start, evalEnd);
        runGbdtWindow(60, totalDraws - 1, totalDraws, totalDraws);

        // =====================================================================
        // MODEL 7: Out-of-Fold Calibrated Stacking Meta-Ensemble (Softmax on 2024 OOF!)
        // =====================================================================
        double[] alpha = new double[7]; // softmax logits
        double[] metaW = new double[7];
        for (int m = 0; m < 7; m++) { alpha[m] = 0.0; metaW[m] = 1.0 / 7.0; }

        double oofBceInit = 0.0, oofBceFinal = 0.0;
        {
            // Compute initial equal-weight 2024 OOF BCE
            int c0 = 0;
            for (int t = idx2024Start; t < idx2025Start; t++) {
                double[] sh0 = new double[40];
                for (int n = 1; n <= 39; n++) for (int m = 0; m < 7; m++) sh0[n] += metaW[m] * modShares[m][t][n];
                double[] inc0 = ShareToCappedInclusion(sh0);
                for (int n = 1; n <= 39; n++) {
                    double p = Math.Max(1e-6, Math.Min(1.0 - 1e-6, inc0[n]));
                    double y = pres[t, n] ? 1.0 : 0.0;
                    oofBceInit -= (y * Math.Log(p) + (1.0 - y) * Math.Log(1.0 - p));
                    c0++;
                }
            }
            oofBceInit /= c0;
        }

        // Softmax-parameterized gradient descent on 2024 OOF BCE with proper step size & convergence
        for (int ep = 0; ep < 120; ep++) {
            double maxA = alpha[0];
            for (int m = 1; m < 7; m++) if (alpha[m] > maxA) maxA = alpha[m];
            double zA = 0.0;
            for (int m = 0; m < 7; m++) { metaW[m] = Math.Exp(alpha[m] - maxA); zA += metaW[m]; }
            for (int m = 0; m < 7; m++) metaW[m] /= zA;

            double[] gW = new double[7];
            int cnt24 = 0;
            for (int t = idx2024Start; t < idx2025Start; t++) {
                for (int n = 1; n <= 39; n++) {
                    double pMix = 0.0;
                    for (int m = 0; m < 7; m++) pMix += metaW[m] * Math.Min(0.999, 5.0 * modShares[m][t][n]);
                    pMix = Math.Max(1e-6, Math.Min(1.0 - 1e-6, pMix));
                    double y = pres[t, n] ? 1.0 : 0.0;
                    double dL = (pMix - y) / (pMix * (1.0 - pMix));
                    for (int m = 0; m < 7; m++) gW[m] += dL * Math.Min(0.999, 5.0 * modShares[m][t][n]);
                    cnt24++;
                }
            }
            // Softmax Jacobian: dL/d(alpha_k) = w_k * (gW_k - sum_j w_j * gW_j)
            double dotWG = 0.0;
            for (int m = 0; m < 7; m++) { gW[m] /= cnt24; dotWG += metaW[m] * gW[m]; }
            double lrMeta = 250.0 / (1.0 + 0.02 * ep);
            for (int m = 0; m < 7; m++) {
                double gAlpha = metaW[m] * (gW[m] - dotWG) + 1e-4 * alpha[m];
                alpha[m] -= lrMeta * gAlpha;
                if (alpha[m] > 4.0) alpha[m] = 4.0;
                if (alpha[m] < -4.0) alpha[m] = -4.0;
            }
        }
        {
            double maxA = alpha[0];
            for (int m = 1; m < 7; m++) if (alpha[m] > maxA) maxA = alpha[m];
            double zA = 0.0;
            for (int m = 0; m < 7; m++) { metaW[m] = Math.Exp(alpha[m] - maxA); zA += metaW[m]; }
            for (int m = 0; m < 7; m++) metaW[m] /= zA;

            int c1 = 0;
            for (int t = idx2024Start; t < idx2025Start; t++) {
                double[] sh1 = new double[40];
                for (int n = 1; n <= 39; n++) for (int m = 0; m < 7; m++) sh1[n] += metaW[m] * modShares[m][t][n];
                double[] inc1 = ShareToCappedInclusion(sh1);
                for (int n = 1; n <= 39; n++) {
                    double p = Math.Max(1e-6, Math.Min(1.0 - 1e-6, inc1[n]));
                    double y = pres[t, n] ? 1.0 : 0.0;
                    oofBceFinal -= (y * Math.Log(p) + (1.0 - y) * Math.Log(1.0 - p));
                    c1++;
                }
            }
            oofBceFinal /= c1;
        }

        // Evaluate ALL 8 Models on Strict 2-Year Out-of-Sample Blind Period (2025 + 2026 = 632 draws)
        string[] ids = new string[] { "ewma_bayes", "mlp_nn", "gbdt_stumps", "nb_logodds", "crf_ising", "order_stat", "kalman_hazard", "oof_stacking" };
        string[] names = new string[] {
            "多尺度 EWMA 貝氏平滑",
            "雙層神經網路 MLP (14→16→1)",
            "梯度提升決策樹樁 GBDT (35輪)",
            "樸素貝氏對數勝算融合",
            "二階 Ising/CRF 共現拖牌場",
            "精確超幾何次序統計量邊際",
            "動態存活風險率＋卡爾曼平滑",
            "OOF 校準堆疊集成 (Meta-Stacking)"
        };
        string[] fams = new string[] { "時序平滑", "深度學習 MLP", "樹模型 GBDT", "機率圖/貝氏", "能量場模型", "次序統計量", "存活分析", "二階段堆疊集成" };

        double theoMean = 25.0 / 39.0;
        double theoSd   = Math.Sqrt(5.0 * (5.0 / 39.0) * (34.0 / 39.0) * (34.0 / 38.0));
        double p0Unif   = 5.0 / 39.0;
        double theoBce  = -(p0Unif * Math.Log(p0Unif) + (1.0 - p0Unif) * Math.Log(1.0 - p0Unif));
        double theoBrier = p0Unif * (1.0 - p0Unif);

        List<ModelBenchmark> outModels = new List<ModelBenchmark>();

        for (int m = 0; m < 8; m++) {
            ModelBenchmark mb = new ModelBenchmark();
            mb.Id = ids[m]; mb.Name = names[m]; mb.Family = fams[m];
            mb.EvalDraws = evalN;
            mb.TotalCost = evalN * 50L;

            int totH = 0;
            double bceSum = 0.0, brierSum = 0.0;
            for (int t = evalStart; t <= evalEnd; t++) {
                double[] sh;
                if (m < 7) {
                    sh = modShares[m][t];
                } else {
                    sh = new double[40];
                    for (int n = 1; n <= 39; n++) for (int k = 0; k < 7; k++) sh[n] += metaW[k] * modShares[k][t][n];
                }
                double[] incl = ShareToCappedInclusion(sh);
                int[] top5 = Top5Ascending(sh);
                int h = 0;
                for (int n = 1; n <= 39; n++) {
                    double y = pres[t, n] ? 1.0 : 0.0;
                    double pClamped = Math.Max(1e-6, Math.Min(1.0 - 1e-6, incl[n]));
                    bceSum -= (y * Math.Log(pClamped) + (1.0 - y) * Math.Log(1.0 - pClamped));
                    brierSum += (incl[n] - y) * (incl[n] - y);
                }
                for (int j = 0; j < 5; j++) if (pres[t, top5[j]]) h++;
                totH += h;
                if (h == 2) mb.H2++; else if (h == 3) mb.H3++; else if (h == 4) mb.H4++; else if (h == 5) mb.H5++;
                mb.TotalPrize += Prize(h);
            }

            mb.AvgHits = totH / (double)evalN;
            mb.WinRate2Plus = 100.0 * (mb.H2 + mb.H3 + mb.H4 + mb.H5) / (double)evalN;
            mb.ZScore = (mb.AvgHits - theoMean) / (theoSd / Math.Sqrt(evalN));
            mb.PValue = NormalTwoSidedP(mb.ZScore);
            mb.BceLogLoss = bceSum / (evalN * 39.0);
            mb.BrierScore = brierSum / (evalN * 39.0);
            mb.RoiPct = 100.0 * (mb.TotalPrize - mb.TotalCost) / (double)mb.TotalCost;

            // Next draw forecast (t = totalDraws)
            double[] shNext;
            if (m < 7) shNext = modShares[m][totalDraws];
            else {
                shNext = new double[40];
                for (int n = 1; n <= 39; n++) for (int k = 0; k < 7; k++) shNext[n] += metaW[k] * modShares[k][totalDraws][n];
            }
            double[] inclNext = ShareToCappedInclusion(shNext);
            // Compute std dev (in percentage points) across all 39 balls to detect constant/uniform degeneracy
            double meanInclPct = 0.0;
            for (int n = 1; n <= 39; n++) meanInclPct += inclNext[n] * 100.0;
            meanInclPct /= 39.0;
            double varInclPct = 0.0;
            for (int n = 1; n <= 39; n++) {
                double d = inclNext[n] * 100.0 - meanInclPct;
                varInclPct += d * d;
            }
            double stdInclPct = Math.Sqrt(varInclPct / 39.0);
            mb.NextInclStdPct = Math.Round(stdInclPct, 4);
            mb.IsDegenerate = (stdInclPct < 0.05);

            int[] top5Next = Top5Ascending(shNext);
            mb.NextProbs39 = new double[39];
            for (int i = 0; i < 39; i++) mb.NextProbs39[i] = Math.Round(shNext[i + 1], 6);
            mb.NextTop5 = top5Next;
            mb.NextTop5InclPct = new double[5];
            for (int i = 0; i < 5; i++) mb.NextTop5InclPct[i] = Math.Round(inclNext[top5Next[i]] * 100.0, 2);
            mb.NextRationale = (m == 7)
                ? String.Format("依 2024 OOF 交叉熵採 Softmax 梯度收斂（OOF BCE {0:F5}→{1:F5}）校準權重 [{2:F3},{3:F3},{4:F3},{5:F3},{6:F3},{7:F3},{8:F3}]",
                    oofBceInit, oofBceFinal, metaW[0], metaW[1], metaW[2], metaW[3], metaW[4], metaW[5], metaW[6])
                : (mb.IsDegenerate
                    ? String.Format("退化／等同均勻（39 號入選率標準差僅 {0:F4} 個百分點 < 0.05，實質為常數輸出，排除候選組與 BCE 優於基準計數）", stdInclPct)
                    : String.Format("基於 2014–2027 全 {0} 期因果特徵預測下一期 39 號條件分佈（39 號入選率 SD = {1:F2} 個百分點）", totalDraws, stdInclPct));
            outModels.Add(mb);
        }

        // Benjamini-Hochberg FDR across all 8 models
        List<ModelBenchmark> byP = new List<ModelBenchmark>(outModels);
        byP.Sort((a, b) => a.PValue.CompareTo(b.PValue));
        double minQ = 1.0;
        for (int k = byP.Count - 1; k >= 0; k--) {
            double qv = byP[k].PValue * byP.Count / (k + 1.0);
            if (qv < minQ) minQ = qv;
            if (minQ > 1.0) minQ = 1.0;
            byP[k].QValue = minQ;
        }

        // 2,000-run Monte Carlo Random Pick Baseline on exact same 632 draws (2025 + 2026)
        Random mcRng = new Random(20270102);
        int[] pool = new int[39];
        for (int i = 0; i < 39; i++) pool[i] = i + 1;
        int mcRuns = 2000;
        double mcAh = 0.0, mcW2 = 0.0, mcRoi = 0.0;
        for (int r = 0; r < mcRuns; r++) {
            int th = 0, w2 = 0; long prz = 0;
            for (int t = evalStart; t <= evalEnd; t++) {
                int h = 0;
                for (int s = 0; s < 5; s++) {
                    int j = mcRng.Next(s, 39);
                    int tmp = pool[s]; pool[s] = pool[j]; pool[j] = tmp;
                    if (pres[t, pool[s]]) h++;
                }
                th += h;
                if (h >= 2) { w2++; prz += Prize(h); }
            }
            mcAh += th / (double)evalN;
            mcW2 += 100.0 * w2 / (double)evalN;
            mcRoi += 100.0 * (prz - evalN * 50L) / (double)(evalN * 50L);
        }

        AdvRunOutput res = new AdvRunOutput();
        res.TotalDraws = totalDraws;
        res.EvalDraws = evalN;
        res.McRandomAvgHits = mcAh / mcRuns;
        res.McRandomWin2Pct = mcW2 / mcRuns;
        res.McRandomRoiPct  = mcRoi / mcRuns;
        res.TheoBceLogLoss  = theoBce;
        res.TheoBrier       = theoBrier;
        res.Models          = outModels;
        return res;
    }
}
"@

if (-not ("Advanced539Engine" -as [type])) {
    Add-Type -TypeDefinition $csCode -Language CSharp
}

Write-Host "Running 8-Model Advanced ML/Statistical Walk-Forward Benchmark on $totalDraws draws ($($allDraws[0].date) .. $($latestDraw.date))..."
$out = [Advanced539Engine]::RunAll($totalDraws, $years, $months, $weeks, $dows, $flatNums, $flatApp, $nextWeekNum, $nextDowInt)

# Build structured JSON output (including 5 diverse candidate sets for next draw)
$modelsJson = @()
foreach ($mb in $out.Models) {
    $modelsJson += [pscustomobject]@{
        id           = $mb.Id
        name         = $mb.Name
        family       = $mb.Family
        evalDraws    = $mb.EvalDraws
        avgHits      = [Math]::Round($mb.AvgHits, 4)
        winRate2Plus = [Math]::Round($mb.WinRate2Plus, 2)
        zScore       = [Math]::Round($mb.ZScore, 2)
        pValue       = [Math]::Round($mb.PValue, 4)
        qValue       = [Math]::Round($mb.QValue, 4)
        bceLogLoss   = [Math]::Round($mb.BceLogLoss, 5)
        brierScore   = [Math]::Round($mb.BrierScore, 5)
        h2           = $mb.H2; h3 = $mb.H3; h4 = $mb.H4; h5 = $mb.H5
        totalPrize   = $mb.TotalPrize
        totalCost    = $mb.TotalCost
        roiPct       = [Math]::Round($mb.RoiPct, 2)
        nextTop5     = @($mb.NextTop5)
        nextTop5Incl = @($mb.NextTop5InclPct)
        inclStdPct   = $mb.NextInclStdPct
        isDegenerate = $mb.IsDegenerate
        rationale    = $mb.NextRationale
    }
}

$fdrSig = @($modelsJson | Where-Object { $_.qValue -lt 0.05 }).Count
$rawSig = @($modelsJson | Where-Object { $_.pValue -lt 0.05 }).Count
# Strictly exclude degenerate/constant models AND require strict improvement (> 1e-6 below TheoBceLogLoss)
$beatBce = @($modelsJson | Where-Object { (-not $_.isDegenerate) -and ($_.bceLogLoss -lt ($out.TheoBceLogLoss - 1e-6)) }).Count
$degenerateCount = @($modelsJson | Where-Object { $_.isDegenerate }).Count

# Build 5 distinct candidate sets for next draw ($nextDateStr) ONLY from NON-DEGENERATE diverse model families
$mById = @{}
foreach ($mj in $modelsJson) { $mById[$mj.id] = $mj }

$candPriority = @(
    @{ id = "oof_stacking";  title = "OOF Softmax 校準堆疊集成";          basis = $mById["oof_stacking"].rationale },
    @{ id = "nb_logodds";    title = "樸素貝氏對數勝算融合";              basis = "整合 W1–W4、星期、尾數、區間與 Lag-1/Lag-6 獨立對數勝算（39 號入選率 SD=$($mById['nb_logodds'].inclStdPct) 個百分點）" },
    @{ id = "order_stat";    title = "精確超幾何次序統計量邊際";          basis = "依第 1～5 球精確超幾何次序先驗乘上歷史 Dirichlet 倍率彙整（SD=$($mById['order_stat'].inclStdPct) 個百分點）" },
    @{ id = "crf_ising";     title = "二階 Ising/CRF 拖牌共現能量場";     basis = "以上期開獎（$($latestDraw.date)）與 6 期前號碼為種子計算 Lag-1/Lag-6 拖牌與同開共現對數能量（SD=$($mById['crf_ising'].inclStdPct) 個百分點）" },
    @{ id = "kalman_hazard"; title = "動態存活風險率＋卡爾曼 EWMA";       basis = "融合全 $totalDraws 期經驗遺漏風險率曲線 h(g) 與 30 期指數移動平均之平滑條件分佈（SD=$($mById['kalman_hazard'].inclStdPct) 個百分點）" },
    @{ id = "gbdt_stumps";   title = "梯度提升決策樹樁 GBDT (35輪)";      basis = "35 輪二階梯度提升樹樁模型非線性門檻切分（SD=$($mById['gbdt_stumps'].inclStdPct) 個百分點）" },
    @{ id = "mlp_nn";        title = "雙層神經網路 MLP (14特徵)";         basis = "14→16→1 雙層類神經網路（SD=$($mById['mlp_nn'].inclStdPct) 個百分點）" },
    @{ id = "ewma_bayes";    title = "多尺度 EWMA 貝氏平滑";              basis = "短中長多尺度指數移動平均貝氏平滑（SD=$($mById['ewma_bayes'].inclStdPct) 個百分點）" }
)

$candSets = @()
$setIdx = 1
foreach ($cp in $candPriority) {
    if ($candSets.Count -ge 5) { break }
    $mo = $mById[$cp.id]
    if ($mo.isDegenerate) { continue }
    $candSets += [pscustomobject]@{
        setNo   = $setIdx
        modelId = $cp.id
        title   = $cp.title
        nums    = $mo.nextTop5
        inclPct = $mo.nextTop5Incl
        basis   = $cp.basis
    }
    $setIdx++
}

# Exact No-Jackpot Theoretical ROI: (27.91976 - 8000000/575757) / 50 - 1 = -71.95%
$theoNoJackpotRoi = [Math]::Round(100.0 * (((27.91976476 - (8000000.0 / 575757.0)) / 50.0) - 1.0), 2)

$jsonOut = [pscustomobject]@{
    generatedAt     = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    totalDraws      = $out.TotalDraws
    dataRange       = "$($allDraws[0].date) ～ $($latestDraw.date)"
    evalPeriod      = "2025-01-01 ～ 2026-12-31（連續兩年共 $($out.EvalDraws) 期嚴格樣本外盲測）"
    evalDraws       = $out.EvalDraws
    nextDate        = $nextDateStr
    nextWeekday     = $nextWeekday
    nextWeekLabel   = "W$nextWeekNum"
    baselines       = [pscustomobject]@{
        theoAvgHits          = 0.6410
        theoWin2Pct          = 11.40
        theoRtpPct           = 55.84
        theoRoiPct           = -44.16
        theoNoJackpotRoiPct  = $theoNoJackpotRoi
        theoBceLogLoss       = [Math]::Round($out.TheoBceLogLoss, 5)
        theoBrierScore       = [Math]::Round($out.TheoBrier, 5)
        mcRandomAvgHits      = [Math]::Round($out.McRandomAvgHits, 4)
        mcRandomWin2Pct      = [Math]::Round($out.McRandomWin2Pct, 2)
        mcRandomRoiPct       = [Math]::Round($out.McRandomRoiPct, 2)
    }
    fdrSummary      = [pscustomobject]@{
        totalModels     = $modelsJson.Count
        rawSig          = $rawSig
        fdrSig          = $fdrSig
        beatTheoBce     = $beatBce
        degenerateCount = $degenerateCount
    }
    models          = $modelsJson
    candidateSets   = $candSets
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fullOutJson = if ([System.IO.Path]::IsPathRooted($OutJsonPath)) { $OutJsonPath } else { Join-Path (Get-Location) $OutJsonPath }
[System.IO.File]::WriteAllText($fullOutJson, ($jsonOut | ConvertTo-Json -Depth 10 -Compress), $utf8NoBom)

# Write Markdown Report
$bt = '`'
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("# 今彩539 13年全歷史（$totalDraws 期）8 大機器學習與統計模型雙年度盲測報告")
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **資料範圍**：$($allDraws[0].date) ～ $($latestDraw.date)（共 **$totalDraws 期**台灣彩券官方開獎）")
[void]$sb.AppendLine("- **盲測區間**：2025 + 2026 連續兩年共 **$($out.EvalDraws) 期**嚴格樣本外盲測（每期 1 注 NT`$50，總成本 NT`$$([string]::Format('{0:N0}', $out.EvalDraws * 50))）")
[void]$sb.AppendLine("- **理論均勻基準**：均中 **0.6410 球**、2 星+勝率 **11.40%**、BCE 交叉熵 **$([Math]::Round($out.TheoBceLogLoss,5))**、Brier **$([Math]::Round($out.TheoBrier,5))**、含頭獎理論 ROI **-44.16%**、**不含頭獎理論 ROI 基準 $theoNoJackpotRoi%**（632 期幾乎不可能開出頭獎，實際模型 ROI 應與 **$theoNoJackpotRoi%** 比較）")
[void]$sb.AppendLine("- **2,000 次蒙地卡羅隨機選號實測均值**：均中 **$([Math]::Round($out.McRandomAvgHits,4)) 球**、2 星+勝率 **$([Math]::Round($out.McRandomWin2Pct,2))%**、平均 ROI **$([Math]::Round($out.McRandomRoiPct,2))%**（與不含頭獎理論基準 $theoNoJackpotRoi% 一致）")
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 一、8 大模型連續兩年（632 期）嚴格樣本外盲測總表')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('| 模型名稱 | 演算法家族 | 均命中 | 2星+勝率 | z (原始 p) | BH-FDR q | BCE 損失 | 入選率 SD | 2/3/4/5星 | 總獎金 (NT$) | ROI | 狀態註記 |')
[void]$sb.AppendLine('| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |')
foreach ($mj in $modelsJson) {
    $note = if ($mj.isDegenerate) { "⚠️ 退化／等同均勻（排除）" } elseif ($mj.h4 -gt 0) { "含 $($mj.h4) 次 4 星（NT`$20,000），均中與隨機無異" } elseif ($mj.inclStdPct -lt 0.25) { "接近均勻常數" } else { "正常分佈" }
    [void]$sb.AppendLine("| **$($mj.name)** | $($mj.family) | $($mj.avgHits) | $($mj.winRate2Plus)% | $($mj.zScore) ($($mj.pValue)) | $($mj.qValue) | $($mj.bceLogLoss) | $($mj.inclStdPct)% | $($mj.h2)/$($mj.h3)/$($mj.h4)/$($mj.h5) | $([string]::Format('{0:N0}', $mj.totalPrize)) | $($mj.roiPct)% | $note |")
}
[void]$sb.AppendLine('')
[void]$sb.AppendLine("- **多重檢定與退化檢查（8 模型）**：未校正 p < 0.05：**$rawSig / 8**；BH-FDR（q < 0.05）：**$fdrSig / 8**；退化／等同均勻（39 號入選率標準差 < 0.05 個百分點）：**$degenerateCount / 8**；排除退化模型後 BCE 嚴格優於理論基準（< $([Math]::Round($out.TheoBceLogLoss - 1e-6, 6))）：**$beatBce / 8**。")
[void]$sb.AppendLine('')
[void]$sb.AppendLine("## 二、下一期（$nextDateStr $nextWeekday・W$nextWeekNum）5 組非退化模型家族候選號碼")
[void]$sb.AppendLine('')
foreach ($cs in $candSets) {
    $nStr = ($cs.nums | ForEach-Object { "${bt}$($_.ToString('00'))${bt}" }) -join "、"
    $iStr = ($cs.inclPct | ForEach-Object { "$($_)%" }) -join ", "
    [void]$sb.AppendLine("### 第 $($cs.setNo) 組｜$($cs.title)")
    [void]$sb.AppendLine("- **候選號碼**：$nStr（單球入選率：$iStr）")
    [void]$sb.AppendLine("- **選號依據**：$($cs.basis)")
    [void]$sb.AppendLine('')
}

$fullRep = if ([System.IO.Path]::IsPathRooted($ReportPath)) { $ReportPath } else { Join-Path (Get-Location) $ReportPath }
[System.IO.File]::WriteAllText($fullRep, $sb.ToString(), $utf8NoBom)

Write-Host "8-Model Benchmark Complete ($totalDraws draws, Eval=$($out.EvalDraws) draws)!"
Write-Host "MC Random (2000 runs): AvgHits=$([Math]::Round($out.McRandomAvgHits,4)) | Win2+=$([Math]::Round($out.McRandomWin2Pct,2))% | NoJackpotTheoROI=${theoNoJackpotRoi}% | TheoBCE=$([Math]::Round($out.TheoBceLogLoss,5))"
foreach ($mj in $modelsJson) {
    $degTag = if ($mj.isDegenerate) { "[DEGEN]" } else { "       " }
    Write-Host ("  {0,-20} {1} | Avg={2:F4} | Win2+={3:F2}% | p={4:F4} | q={5:F4} | BCE={6:F5} | SD={7:F4}% | ROI={8:F2}% | Next={9}" -f $mj.id, $degTag, $mj.avgHits, $mj.winRate2Plus, $mj.pValue, $mj.qValue, $mj.bceLogLoss, $mj.inclStdPct, $mj.roiPct, (($mj.nextTop5 | ForEach-Object { $_.ToString('00') }) -join ','))
}
Write-Host "FDR Check: rawSig=$rawSig/8 | fdrSig=$fdrSig/8 | degenerate=$degenerateCount/8 | beatTheoBCE=$beatBce/8"
