---
name: lottery-539-verifier
description: >-
  Use this skill when the user asks to fetch official Taiwan Lottery Daily 539
  (今彩539) historical draw data, test 539 pattern hypotheses (such as 4-week
  monthly cycles, weekday effects, repeat/drag numbers, hot/cold rotation),
  or run walk-forward out-of-sample backtests and generate a statistical
  verification report.
---

# 今彩539 統計規律驗證技能（Lottery 539 Verifier）

本技能提供一套完整的自動化工作流，直接抓取台灣彩券官方「今彩539」歷史開獎資料，並執行嚴謹的統計顯著性檢定（含多重檢定校正）與樣本外滾動回測。

## 前置條件與資料位置

- 執行環境：Windows PowerShell 5.1（原生執行，無需外部套件）。
- 參考文件：[539-verification-plan.md](../../../docs/539-verification-plan.md)
- 資料輸出：`data/daily539.json` 與 `data/daily539.csv`
- 報告輸出：`reports/539-verification-report.md`

## 標準執行步驟

### Step 1：抓取官方歷史開獎資料

執行資料擷取腳本 [fetch_539.ps1](./scripts/fetch_539.ps1)，預設抓取指定起訖年月區間（例如 `2022-01` 至 `2025-12`）的台灣彩券官方 API 資料：

```powershell
powershell -ExecutionPolicy Bypass -File ".agents/skills/lottery-539-verifier/scripts/fetch_539.ps1" -StartMonth "2022-01" -EndMonth "2025-12"
```

**驗證檢查**：確認 `data/daily539.json` 與 `data/daily539.csv` 已建立，且期數無重複、每期皆含 5 個介於 1–39 的不重複號碼。

### Step 2：執行五大假設統計檢定與樣本外回測

執行驗證腳本 [verify_539.ps1](./scripts/verify_539.ps1)：

```powershell
powershell -ExecutionPolicy Bypass -File ".agents/skills/lottery-539-verifier/scripts/verify_539.ps1" -DataPath "data/daily539.json" -ReportPath "reports/539-verification-report.md"
```

腳本將自動執行並輸出以下檢驗項目：
1. **H1 全域均勻性檢定**：39 號出現頻率卡方檢定（$df=38$）。
2. **H2 每月 4 週分佈獨立性檢定**：
   - 將每月切分為 4 週（W1: 1–7日、W2: 8–14日、W3: 15–21日、W4: 22日–月底）。
   - 計算 $39 \times 4$ 列聯表卡方值（$df=114$）與 $p$-value。
   - 逐一檢驗 156 組（號碼 × 週次）z-score，並套用 **Bonferroni** 與 **Benjamini-Hochberg FDR** 校正，同時列出最極端的候選格子與校正後是否顯著。
3. **H3 單月內號碼覆蓋率與跨週聚集檢定**：比對真實每月開出之不重複號碼數與蒙地卡羅模擬隨機分佈。
4. **H4 星期效應與週期重複性（Lag-1 / Lag-6）**：
   - 星期一～六（$39 \times 6$）卡方檢定（$df=190$）。
   - 相鄰期（Lag-1）與隔週同期（Lag-6）平均重複球數 vs 理論值 $0.6410$。
5. **H5 樣本外滾動回測（Walk-Forward Backtest）**：
   - 以嚴格歷史滾動視窗測試 4 種策略：
     - `WeekHot5`：挑歷史「同月內週次」出現最熱的前 5 號
     - `WeekCold5`：挑歷史「同月內週次」出現最冷的前 5 號
     - `PrevWeekSameDay`：直接沿用 6 期前（上週同星期）開獎號碼
     - `FixedBaseline`：固定選號（作為基準對照）
   - 輸出各策略之總投注期數、平均命中球數、2/3/4/5 星次數、實際返還率（RTP）與 ROI。

**驗證檢查**：檢查 `reports/539-verification-report.md` 是否成功產生且包含所有表格與檢定數值。

### Step 3：客製化新假設驗證

若使用者針對「每月 4 週」提出更具體的自訂規則（例如：「W1 開過的尾數在 W3 不會開」、「每月前兩週和值偏低、後兩週偏高」、「特定號碼在月末週連莊率高」）：
1. 先將該假設精確寫成可程式化判斷的規則，並在執行前定義 $H_0$ 與 $H_1$。
2. 切分「訓練／探索期」與「樣本外驗證期」（至少留出最後 1 年資料做盲測）。
3. 跑完統計檢定與盲測後，更新或新增報告至 `reports/`，如實向使用者回報顯著性與 ROI。
