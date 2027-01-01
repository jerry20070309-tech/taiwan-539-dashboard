(() => {
  const state = {
    data: null,
    arch: "ModelA",
    factor: "Composite",
    selectedDayIdx: 0,
    heatmapMode: "total",
    selectedHeatNum: null,
    poolMode: "linear",
    agentWeights: [20, 20, 20, 20, 20],
    activePreset: "equal",
    simPicks: [],
    evDraws: 6,
    evBets: 1,
    prevSuiteView: "ranking",
    prevSuiteGroup: "ALL"
  };

  // Exact iterative cap projection: shares (sum=1) -> inclusion probs p_i in [0,1] with exact sum = 5.0
  function sharesToCappedInclusion(shares) {
    const n = shares.length;
    let sSum = 0;
    for (let i = 0; i < n; i++) sSum += Math.max(0, shares[i]);
    const p = new Array(n);
    const capped = new Array(n).fill(false);
    for (let i = 0; i < n; i++) {
      p[i] = sSum > 0 ? (5.0 * Math.max(0, shares[i])) / sSum : 5.0 / n;
    }
    for (let iter = 0; iter < 40; iter++) {
      let excess = 0;
      let freeSum = 0;
      for (let i = 0; i < n; i++) {
        if (p[i] > 1.0) {
          excess += p[i] - 1.0;
          p[i] = 1.0;
          capped[i] = true;
        } else if (!capped[i]) {
          freeSum += p[i];
        }
      }
      if (excess <= 1e-12 || freeSum <= 1e-12) break;
      for (let i = 0; i < n; i++) {
        if (!capped[i]) p[i] += excess * (p[i] / freeSum);
      }
    }
    return p;
  }

  function computeCustomEnsemble(dayObj) {
    const picks = dayObj.agentPicks;
    const m = picks.length;
    let wSum = 0;
    for (let a = 0; a < m; a++) wSum += Math.max(0, state.agentWeights[a] ?? 0);
    const normW = [];
    for (let a = 0; a < m; a++) {
      normW.push(wSum > 0 ? Math.max(0, state.agentWeights[a] ?? 0) / wSum : 1.0 / m);
    }

    const votes = new Array(39).fill(0);
    for (let a = 0; a < m; a++) {
      if (normW[a] > 0) {
        picks[a].top5.forEach((num) => {
          if (num >= 1 && num <= 39) votes[num - 1]++;
        });
      }
    }

    const rawShares = new Array(39).fill(0);
    if (state.poolMode === "geometric") {
      const logAcc = new Array(39).fill(0);
      let maxLog = -1e18;
      for (let j = 0; j < 39; j++) {
        let acc = 0;
        for (let a = 0; a < m; a++) {
          if (normW[a] <= 0) continue;
          const pv = Math.max(1e-12, picks[a].probs39 ? picks[a].probs39[j] : 1 / 39);
          acc += normW[a] * Math.log(pv);
        }
        logAcc[j] = acc;
        if (acc > maxLog) maxLog = acc;
      }
      let sumExp = 0;
      for (let j = 0; j < 39; j++) {
        rawShares[j] = Math.exp(logAcc[j] - maxLog);
        sumExp += rawShares[j];
      }
      for (let j = 0; j < 39; j++) rawShares[j] /= sumExp;
    } else {
      let sumLin = 0;
      for (let j = 0; j < 39; j++) {
        let acc = 0;
        for (let a = 0; a < m; a++) {
          if (normW[a] <= 0) continue;
          const pv = picks[a].probs39 ? picks[a].probs39[j] : 1 / 39;
          acc += normW[a] * pv;
        }
        rawShares[j] = acc;
        sumLin += acc;
      }
      for (let j = 0; j < 39; j++) rawShares[j] /= sumLin;
    }

    const inclProbs = sharesToCappedInclusion(rawShares);
    const activeAgents = normW.filter((w) => w > 0).length;

    // Sort strictly by UNROUNDED rawShares
    const ranked = [];
    for (let j = 0; j < 39; j++) {
      ranked.push({
        num: j + 1,
        rawProb: rawShares[j],
        probPct: rawShares[j] * 100.0,
        inclPct: inclProbs[j] * 100.0,
        votes: votes[j]
      });
    }
    ranked.sort((a, b) => (b.rawProb - a.rawProb) || (b.votes - a.votes) || (a.num - b.num));

    const top10 = ranked.slice(0, 10);
    const top5Objs = top10.slice(0, 5).sort((a, b) => a.num - b.num);

    return {
      rawShares,
      inclProbs,
      activeAgents,
      top5: top5Objs.map((x) => x.num),
      top5Probs: top5Objs.map((x) => x.probPct),
      top5InclProbs: top5Objs.map((x) => x.inclPct),
      top5Votes: top5Objs.map((x) => x.votes),
      top10
    };
  }

  const pad2 = (n) => String(n).padStart(2, "0");

  function showToast(msg) {
    const el = document.getElementById("toast");
    el.textContent = msg;
    el.classList.add("show");
    setTimeout(() => el.classList.remove("show"), 3200);
  }

  async function loadDashboardData() {
    // Prefer live HTTP JSON when served via HTTP/HTTPS (relative path works on both localhost and GitHub Pages)
    if (window.location.protocol.startsWith("http")) {
      try {
        const res = await fetch("./data/dashboard.json?ts=" + Date.now(), { cache: "no-store" });
        if (res.ok) {
          state.data = await res.json();
          renderAll();
          return;
        }
      } catch (e) {
        console.warn("HTTP JSON fetch failed, falling back to window.LOTTERY_539_DATA", e);
      }
    }
    if (window.LOTTERY_539_DATA) {
      state.data = window.LOTTERY_539_DATA;
      renderAll();
    } else {
      showToast("無法載入開獎資料，請先執行 scripts/update_site.ps1");
    }
  }

  async function triggerLiveSync() {
    const btn = document.getElementById("btnSyncNow");
    const icon = document.getElementById("syncIcon");
    const txt = document.getElementById("syncBtnText");

    if (!window.location.protocol.startsWith("http")) {
      showToast("請透過公開網址或 http://localhost:5390 開啟網站即可同步最新資料！");
      return;
    }

    const isLocalhost = window.location.hostname === "localhost" || window.location.hostname === "127.0.0.1";
    btn.disabled = true;
    icon.classList.add("spinning");
    txt.textContent = isLocalhost ? "同步台彩資料中..." : "檢查雲端最新資料...";

    try {
      const res = isLocalhost
        ? await fetch("./api/update", { method: "POST" })
        : await fetch("./data/dashboard.json?ts=" + Date.now(), { cache: "no-store" });
      if (!res.ok) throw new Error("HTTP " + res.status);
      const fresh = await res.json();
      if (fresh && fresh.forecasts) {
        state.data = fresh;
        renderAll();
        showToast(
          isLocalhost
            ? `✅ 已同步台灣彩券最新開獎（最新期別 ${fresh.latestDraw.period} / ${fresh.latestDraw.date}）`
            : `✅ 已重新載入最新雲端資料（最新期別 ${fresh.latestDraw.period} / ${fresh.latestDraw.date}；每日 21:10 雲端自動更新）`
        );
      } else {
        throw new Error("回傳資料格式異常");
      }
    } catch (err) {
      showToast("❌ 同步更新失敗：" + err.message);
    } finally {
      btn.disabled = false;
      icon.classList.remove("spinning");
      txt.textContent = "立即同步更新";
    }
  }

  function renderHeader() {
    const d = state.data;
    document.getElementById("syncTimeLabel").textContent = `最後更新：${d.generatedAt}`;
    document.getElementById("latestDrawSummary").textContent =
      `最新官方開獎：${d.latestDraw.period}（${d.latestDraw.date} ${d.latestDraw.weekday}）→ ${d.latestDraw.nums.map(pad2).join(" ")}`;
    document.getElementById("nextWeekRangeLabel").textContent =
      `推估區間：${d.nextWeekRange}（點擊任一天展開該期 5 球「1 個 1 個」對應機率）`;
    document.getElementById("trainWindowBadge").textContent =
      `訓練視窗：近 ${d.trainWindow} 期（${d.trainRange}）`;
  }

  function renderControls() {
    // Arch switch
    document.querySelectorAll("#archSwitch .seg-btn").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.arch === state.arch);
    });

    // Factor pills
    const container = document.getElementById("factorPills");
    container.innerHTML = "";
    state.data.features.forEach((f) => {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "pill" + (f.id === state.factor ? " active" : "");
      b.textContent = f.label;
      b.onclick = () => {
        state.factor = f.id;
        renderControls();
        renderNextWeekCards();
        renderBreakdown();
      };
      container.appendChild(b);
    });

    const curFeat = state.data.features.find((f) => f.id === state.factor);
    const archFormula =
      state.arch === "ModelA"
        ? "P(X_k = n | X_{k-1}=x, 條件) ∝ π_k(n|x) × Lift_k(n|條件)，以超幾何次序統計量精確條件先驗乘上 Dirichlet 平滑倍率，逐格選出第 1 球 → 第 5 球。"
        : "P(B_k = n | B_1..B_{k-1}, 條件) ∝ P_0(n) × (∏ L(n|B_r))^{1/(k-1)}，採 Beta-Binomial 無偏共現提升率（隨機中心值 = 1.0）逐球接龍。";
    document.getElementById("formulaDesc").textContent =
      `${archFormula} 當前因子「${curFeat.label}」：${curFeat.desc}。`;
  }

  function renderNextWeekCards() {
    const days = state.data.forecasts[state.arch][state.factor];
    const grid = document.getElementById("weekGrid");
    grid.innerHTML = "";

    days.forEach((day, idx) => {
      const card = document.createElement("div");
      card.className = "day-card" + (idx === state.selectedDayIdx ? " active" : "");
      card.onclick = () => {
        state.selectedDayIdx = idx;
        renderMultiAgent();
        renderNextWeekCards();
        renderBreakdown();
      };

      const ballsHtml = day.picked
        .map((n) => `<span class="ball">${pad2(n)}</span>`)
        .join("");

      card.innerHTML = `
        <div class="day-head">
          <div class="day-date">${day.date}（${day.weekday}）</div>
          <div class="day-tags">
            <span class="tag week-tag">${day.weekLabel}</span>
            <span class="tag">第 ${day.dayIndex} 天</span>
          </div>
        </div>
        <div class="balls-row">${ballsHtml}</div>
        <div class="day-foot">
          <span>Lag-1：${day.lag1Source}</span>
          <span>點看逐球機率 →</span>
        </div>
      `;
      grid.appendChild(card);
    });
  }

  function renderBreakdown() {
    const days = state.data.forecasts[state.arch][state.factor];
    const day = days[state.selectedDayIdx];
    const curFeat = state.data.features.find((f) => f.id === state.factor);
    const archName = state.arch === "ModelA" ? "算式 A（大小排序 5 格）" : "算式 B（條件共現接龍）";

    document.getElementById("breakdownTitle").textContent =
      `${day.date}（${day.weekday}・${day.weekLabel}）5 球逐顆條件機率拆解`;
    document.getElementById("breakdownMeta").textContent =
      `架構：${archName} ｜ 因子：${curFeat.label} ｜ ${day.lag6Source}`;

    document.getElementById("selectedSummaryBalls").innerHTML = day.picked
      .map((n) => `<span class="ball sm emerald">${pad2(n)}</span>`)
      .join("");

    const grid = document.getElementById("stepsGrid");
    grid.innerHTML = "";

    day.steps.forEach((st) => {
      const maxProb = st.top5.length > 0 ? Math.max(...st.top5.map((c) => c.prob), 1) : 100;
      const candHtml = st.top5
        .map((c) => {
          const widthPct = Math.min(100, Math.round((c.prob / maxProb) * 100));
          return `
            <div class="cand-item">
              <div class="cand-row">
                <span class="cand-num">號碼 ${pad2(c.num)}</span>
                <span class="cand-pct">${c.prob.toFixed(2)}%</span>
              </div>
              <div class="bar-track">
                <div class="bar-fill" style="width:${widthPct}%"></div>
              </div>
            </div>
          `;
        })
        .join("");

      const card = document.createElement("div");
      card.className = "step-card";
      card.innerHTML = `
        <div class="step-top">
          <span class="step-title">第 ${st.step} 球</span>
          <span class="step-cond">${st.condition}</span>
        </div>
        <div class="step-hero">
          <span class="ball emerald">${pad2(st.chosen)}</span>
          <div>
            <div class="step-prob">${st.chosenProb.toFixed(2)}%</div>
            <div class="step-prob-label">該步驟最高條件機率</div>
          </div>
        </div>
        <div class="cand-list">${candHtml}</div>
      `;
      grid.appendChild(card);
    });
  }

  function renderHeatmap() {
    const mode = state.heatmapMode;
    const list = state.data.heatmap;
    const vals = list.map((x) => x[mode]);
    const minV = Math.min(...vals);
    const maxV = Math.max(...vals);
    const span = Math.max(1, maxV - minV);

    const grid = document.getElementById("heatmapGrid");
    grid.innerHTML = "";

    list.forEach((item) => {
      const v = item[mode];
      const norm = (v - minV) / span; // 0..1
      const bg =
        mode === "gap"
          ? `rgba(245, 158, 11, ${(0.08 + norm * 0.45).toFixed(2)})`
          : `rgba(99, 102, 241, ${(0.08 + norm * 0.48).toFixed(2)})`;
      const borderCol =
        norm > 0.78
          ? mode === "gap"
            ? "rgba(245, 158, 11, 0.75)"
            : "rgba(34, 211, 238, 0.75)"
          : "rgba(148, 163, 184, 0.16)";

      const unit = mode === "gap" ? "期未開" : "次";
      const cell = document.createElement("div");
      cell.className = "heat-cell" + (state.selectedHeatNum === item.num ? " selected" : "");
      cell.style.background = bg;
      cell.style.borderColor = borderCol;
      cell.title = `點擊查看號碼 ${pad2(item.num)} 詳細統計`;
      cell.onclick = () => {
        state.selectedHeatNum = item.num;
        renderHeatmap();
      };
      cell.innerHTML = `
        <div class="heat-num">${pad2(item.num)}</div>
        <div class="heat-val">${v}${unit}</div>
      `;
      grid.appendChild(cell);
    });

    const detailEl = document.getElementById("heatDetail");
    if (detailEl) {
      if (state.selectedHeatNum) {
        const it = list.find((x) => x.num === state.selectedHeatNum);
        let maPart = "";
        const ma = state.data.multiAgent;
        if (ma && ma.nextWeek && ma.nextWeek[state.selectedDayIdx]) {
          const curDay = ma.nextWeek[state.selectedDayIdx];
          const pShare = curDay.probs39[it.num - 1] * 100;
          maPart = `<span><strong>${curDay.date} 5 代理集成：</strong>入選 ${(pShare * 5).toFixed(2)}%（份額 ${pShare.toFixed(2)}%）</span>`;
        }
        detailEl.innerHTML = `
          <span class="ball sm emerald">${pad2(it.num)}</span>
          <span><strong>近一年總開出：</strong>${it.total} 次</span>
          <span><strong>每月 4 週：</strong>W1 ${it.w1}次 ・ W2 ${it.w2}次 ・ W3 ${it.w3}次 ・ W4 ${it.w4}次</span>
          <span><strong>目前遺漏：</strong>${it.gap} 期</span>
          <span><strong>近 20 期出現：</strong>${it.freq20} 次</span>
          ${maPart}
        `;
      } else {
        detailEl.textContent = "點擊上方任一號碼格（01～39）查看該號在 W1–W4 各週次數、遺漏期數與 5 代理集成機率。";
      }
    }
  }

  function renderRecentDraws() {
    const tbody = document.getElementById("recentDrawsBody");
    tbody.innerHTML = state.data.recentDraws
      .map((r) => {
        const balls = r.nums
          .map((n) => `<span class="ball sm">${pad2(n)}</span>`)
          .join("");
        return `
          <tr>
            <td>
              <div class="period-main">${r.period}</div>
              <div class="period-sub">${r.date}（${r.weekday}）</div>
            </td>
            <td><span class="tag week-tag">${r.weekLabel}</span></td>
            <td><div class="balls-row">${balls}</div></td>
            <td>${r.sum}</td>
            <td>${r.oddEven}</td>
          </tr>
        `;
      })
      .join("");
  }

  function renderScorecard() {
    const sc = state.data.scorecard;
    const srcStamp = sc.verifiedAt ? ` ｜ 動態驗證時間：${sc.verifiedAt}` : "";
    document.getElementById("scorecardRange").textContent =
      `實證區間：${sc.dateRange}（共 ${sc.totalVerifiedDraws} 期官方開獎${srcStamp}）`;

    const items = [
      { title: "H1 全域 39 號均勻性", val: `p = ${sc.h1UniformP}`, sub: "無法拒絕完全隨機" },
      { title: "H2 每月 4 週 × 39 號", val: `p = ${sc.h2FourWeekP}`, sub: `通過 FDR 校正：${sc.h2FdrSig} / 156 組` },
      { title: "H4 星期效應 & 連莊", val: `均重複 ${sc.lag1Repeat}`, sub: `理論值 ${sc.theoRepeat}（p = ${sc.h4DowP}）` },
      { title: "單注理論返還率 (NT$50)", val: `${sc.theoRtpPct}%`, sub: `均勻隨機 NLL 基準：${sc.theoUniformNll}` }
    ];

    document.getElementById("scorecardGrid").innerHTML = items
      .map(
        (k) => `
        <div class="kpi-box">
          <div class="kpi-title">${k.title}</div>
          <div class="kpi-val">${k.val}</div>
          <div class="kpi-sub">${k.sub}</div>
        </div>
      `
      )
      .join("");

    document.getElementById("verdictBox").textContent = "📌 2026 樣本外盲測結論：" + sc.blind2026Summary;
  }

  function renderAdvancedModels() {
    const adv = state.data.advancedModels;
    const sec = document.getElementById("advMlSection");
    if (!sec) return;
    if (!adv || !adv.models || adv.models.length === 0) {
      sec.style.display = "none";
      return;
    }
    sec.style.display = "block";

    document.getElementById("advMlTitle").textContent =
      `🧠 ${adv.totalDraws.toLocaleString()} 期（${adv.dataRange}）8 大 ML／統計模型雙年度盲測 ＋ ${adv.nextDate}（${adv.nextWeekday}・${adv.nextWeekLabel}）5 組候選號碼`;
    const noJpRoi = adv.baselines.theoNoJackpotRoiPct ?? -71.95;
    document.getElementById("advMlSub").textContent =
      `${adv.evalPeriod} ｜ 隨機 2,000 次均中 ${adv.baselines.mcRandomAvgHits} 球、2 星+ ${adv.baselines.mcRandomWin2Pct}%、不含頭獎理論 ROI ${noJpRoi}%（實測模型 ROI 應與此基準比較）`;
    document.getElementById("advMlFdrBadge").textContent =
      `BH-FDR：${adv.fdrSummary.fdrSig}/${adv.fdrSummary.totalModels} 顯著 ｜ 優於 BCE：${adv.fdrSummary.beatTheoBce}/${adv.fdrSummary.totalModels}` +
      (adv.fdrSummary.degenerateCount ? ` ｜ 退化排除：${adv.fdrSummary.degenerateCount}` : "");

    const candGrid = document.getElementById("advCandGrid");
    candGrid.innerHTML = "";
    (adv.candidateSets || []).forEach((cs) => {
      const box = document.createElement("div");
      box.className = "adv-cand-box";
      const ballsHtml = cs.nums
        .map((n, idx) => `
          <div class="ma-ball-wrap">
            <span class="ball emerald sm">${pad2(n)}</span>
            <span class="ma-ball-meta">${(cs.inclPct?.[idx] ?? 12.82).toFixed(1)}%</span>
          </div>
        `)
        .join("");
      box.innerHTML = `
        <div class="adv-cand-head">
          <span class="tag week-tag">第 ${cs.setNo} 組</span>
          <button type="button" class="pill adv-load-btn">帶入模擬器體檢</button>
        </div>
        <div class="adv-cand-title">${cs.title}</div>
        <div class="balls-row">${ballsHtml}</div>
        <div class="adv-cand-basis">${cs.basis}</div>
      `;
      box.querySelector(".adv-load-btn").onclick = () => {
        state.simPicks = [...cs.nums].sort((a, b) => a - b);
        renderSimulatorGrid();
        renderSimulatorResults();
        document.getElementById("simulatorSection")?.scrollIntoView({ behavior: "smooth", block: "start" });
        showToast(`✅ 已帶入第 ${cs.setNo} 組（${cs.title}）：${cs.nums.map(pad2).join(" ")}`);
      };
      candGrid.appendChild(box);
    });

    const tbody = document.getElementById("advModelTableBody");
    const theoRow = `
      <tr class="adv-baseline-row">
        <td><strong>📏 隨機選號基準（2,000 次蒙地卡羅 / 超幾何理論）</strong></td>
        <td><strong>${adv.baselines.mcRandomAvgHits}</strong> / ${adv.baselines.theoAvgHits}</td>
        <td><strong>${adv.baselines.mcRandomWin2Pct}%</strong> / ${adv.baselines.theoWin2Pct}%</td>
        <td>0.00 (1.0000)</td>
        <td>—</td>
        <td>${adv.baselines.theoBceLogLoss}</td>
        <td>基準對照</td>
        <td>${adv.baselines.mcRandomRoiPct}%（不含頭獎 ${noJpRoi}%）</td>
        <td>均勻隨機抽樣</td>
      </tr>
    `;
    const modelRows = adv.models
      .map((m) => {
        const balls = m.nextTop5.map((n) => `<span class="ball sm">${pad2(n)}</span>`).join("");
        const roiCls = m.roiPct >= noJpRoi ? "pos" : "neg";
        const degBadge = m.isDegenerate ? ` <span class="tag warn-tag">退化／等同均勻</span>` : (m.h4 > 0 ? ` <span class="tag">含${m.h4}次4星</span>` : "");
        return `
          <tr>
            <td>
              <div class="period-main">${m.name}${degBadge}</div>
              <div class="period-sub">${m.family}${m.inclStdPct !== undefined ? ` ・ 入選率SD ${m.inclStdPct}%` : ""}</div>
            </td>
            <td><strong>${m.avgHits}</strong></td>
            <td>${m.winRate2Plus}%</td>
            <td>${m.zScore} (${m.pValue})</td>
            <td>${m.qValue}</td>
            <td>${m.bceLogLoss}</td>
            <td>${m.h2}/${m.h3}/${m.h4}/${m.h5}</td>
            <td class="${roiCls}">${m.roiPct}%</td>
            <td><div class="balls-row">${balls}</div></td>
          </tr>
        `;
      })
      .join("");
    tbody.innerHTML = theoRow + modelRows;
  }

  function renderPrevDrawSuite() {
    const ps = state.data.prevDrawSuite;
    const sec = document.getElementById("prevSuiteSection");
    if (!sec) return;
    if (!ps || !ps.strategies || ps.strategies.length === 0) {
      sec.style.display = "none";
      return;
    }
    sec.style.display = "block";

    document.getElementById("prevSuiteTitle").textContent =
      `📜 前期開獎號碼 ${ps.strategyCount} 大規則 ${ps.evalDraws.toLocaleString()} 期（${ps.evalStartDate} ～ ${ps.evalEndDate}）全景回測 ＋ 最近 20 期逐期對獎`;
    document.getElementById("prevSuiteSub").textContent =
      `1,000 次隨機基準：均中 ${ps.mcAvgHits} 球、2 星+ ${ps.mcWin2Pct}%、不含頭獎理論 ROI ${ps.theoRoiNoJp}%（隨機實測 ${ps.mcRoiNoJp}%）｜12 個完整年度最高勝出 ${ps.maxBeatYearsOf12}/12 年`;
    document.getElementById("prevSuiteFdrBadge").textContent =
      `42 規則 BH-FDR：${ps.fdrSig}/${ps.strategyCount} 顯著 ｜ Bonferroni：${ps.bonfSig}/${ps.strategyCount}`;

    // View toggle
    document.querySelectorAll("#prevSuiteViewSwitch .seg-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.view === state.prevSuiteView);
    });
    const rankWrap = document.getElementById("prevSuiteRankingWrap");
    const ledgWrap = document.getElementById("prevSuiteLedgerWrap");
    const grpBox = document.getElementById("prevSuiteGroupPills");
    rankWrap.style.display = state.prevSuiteView === "ranking" ? "block" : "none";
    ledgWrap.style.display = state.prevSuiteView === "ledger" ? "block" : "none";
    grpBox.style.display = state.prevSuiteView === "ranking" ? "flex" : "none";

    // Group filter pills
    const groups = ["ALL", ...Array.from(new Set(ps.strategies.map((s) => s.group)))];
    grpBox.innerHTML = "";
    groups.forEach((g) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "pill" + (state.prevSuiteGroup === g ? " active" : "");
      btn.textContent = g === "ALL" ? "全部 42 規則" : g;
      btn.onclick = () => {
        state.prevSuiteGroup = g;
        renderPrevDrawSuite();
      };
      grpBox.appendChild(btn);
    });

    // Ranking table
    const filtered = ps.strategies
      .filter((s) => state.prevSuiteGroup === "ALL" || s.group === state.prevSuiteGroup)
      .slice()
      .sort((a, b) => (b.avgHits - a.avgHits) || (a.pValue - b.pValue));

    const rBody = document.getElementById("prevSuiteRankingBody");
    rBody.innerHTML = "";
    const baseTr = document.createElement("tr");
    baseTr.className = "adv-baseline-row";
    baseTr.innerHTML = `
      <td>—</td>
      <td>基準</td>
      <td><strong>📏 理論超幾何 / 1,000 次蒙地卡羅隨機</strong></td>
      <td><strong>${ps.theoAvgHits}</strong> / ${ps.mcAvgHits}</td>
      <td>${ps.theoWin2Pct}% / ${ps.mcWin2Pct}%</td>
      <td>0.00 (1.0000)</td>
      <td>—</td>
      <td>理論 6/12</td>
      <td>對照基準</td>
      <td>不含頭獎 ${ps.theoRoiNoJp}%</td>
      <td>均勻隨機抽樣</td>
    `;
    rBody.appendChild(baseTr);

    filtered.forEach((st, idx) => {
      const tr = document.createElement("tr");
      const roiCls = st.roiPct >= ps.theoRoiNoJp ? "pos" : "neg";
      const pickTxt = st.nextPick.map(pad2).join(" ");
      tr.innerHTML = `
        <td>${idx + 1}</td>
        <td><span class="tag">${st.group}</span></td>
        <td><strong>${st.name}</strong></td>
        <td><strong>${st.avgHits}</strong></td>
        <td>${st.win2Pct}%</td>
        <td>${st.zScore} (${st.pValue})</td>
        <td>${st.qValue}</td>
        <td>${st.beatYearsOf12}/12</td>
        <td>${st.h2}/${st.h3}/${st.h4}/${st.h5}</td>
        <td class="${roiCls}">${st.roiPct}%</td>
        <td><button type="button" class="pill adv-load-btn">${pickTxt}</button></td>
      `;
      tr.querySelector("button").onclick = () => {
        state.simPicks = [...st.nextPick].sort((a, b) => a - b);
        renderSimulatorGrid();
        renderSimulatorResults();
        document.getElementById("simulatorSection")?.scrollIntoView({ behavior: "smooth", block: "start" });
        showToast(`✅ 已帶入「${st.name}」下期推演：${pickTxt}`);
      };
      rBody.appendChild(tr);
    });

    // Recent 20-draw ledger (newest first)
    const lBody = document.getElementById("prevSuiteLedgerBody");
    const rows = (ps.recent20Ledger || []).slice().reverse();
    const fmtPickHit = (nums, h) => {
      const cls = h >= 2 ? "pos" : "";
      return `<code>${nums.map(pad2).join(" ")}</code> <strong class="${cls}">(中${h})</strong>`;
    };
    lBody.innerHTML = rows
      .map((r) => `
        <tr>
          <td><div class="period-main">${r.period}</div><div class="period-sub">${r.date}</div></td>
          <td><div class="balls-row">${r.actual.map((n) => `<span class="ball sm">${pad2(n)}</span>`).join("")}</div></td>
          <td>${fmtPickHit(r.pairDragPick, r.pairDragHits)}</td>
          <td>${fmtPickHit(r.lag6DragPick, r.lag6DragHits)}</td>
          <td>${fmtPickHit(r.hot10Pick, r.hot10Hits)}</td>
          <td>${fmtPickHit(r.coldGapPick, r.coldGapHits)}</td>
          <td>${fmtPickHit(r.hedgePick, r.hedgeHits)}</td>
        </tr>
      `)
      .join("");
  }

  function renderMultiAgent() {
    const ma = state.data.multiAgent;
    const sec = document.getElementById("multiAgentSection");
    if (!ma || !ma.nextWeek || ma.nextWeek.length === 0) {
      sec.style.display = "none";
      return;
    }
    sec.style.display = "block";

    const fdr = ma.fdrSummary;
    document.getElementById("maFdrBadge").textContent =
      `5 代理 2026 盲測 BH-FDR 校正：${fdr.fdrSigCount}/${ma.agentCount} 顯著`;

    // Sync day index safely
    const dayIdx = Math.min(state.selectedDayIdx, ma.nextWeek.length - 1);
    const tabs = document.getElementById("maDayTabs");
    tabs.innerHTML = "";
    ma.nextWeek.forEach((d, idx) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "pill" + (idx === dayIdx ? " active" : "");
      btn.textContent = `${d.date}（${d.weekday}）`;
      btn.onclick = () => {
        state.selectedDayIdx = idx;
        renderMultiAgent();
        renderNextWeekCards();
        renderBreakdown();
        renderHeatmap();
        renderSimulatorResults();
      };
      tabs.appendChild(btn);
    });

    // Pool mode toggle & Preset buttons & Sliders
    document.querySelectorAll("#poolModeSwitch .seg-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.pool === state.poolMode);
    });

    const presets = ma.presets || [
      { id: "equal", label: "5 代理等權平均", pool: "linear", weights: [20, 20, 20, 20, 20] },
      { id: "focus", label: "落球+尾數+圖論主力 (30/35/35)", pool: "linear", weights: [30, 0, 35, 0, 35] },
      { id: "geo", label: "5 代理對數幾何共識", pool: "geometric", weights: [20, 20, 20, 20, 20] },
      { id: "cycle", label: "4 週週期+遺漏對照 (50/50)", pool: "linear", weights: [0, 50, 0, 50, 0] }
    ];
    const presetBox = document.getElementById("maPresetButtons");
    presetBox.innerHTML = "";
    presets.forEach((p) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "pill" + (state.activePreset === p.id ? " active" : "");
      btn.textContent = p.label;
      btn.onclick = () => {
        state.activePreset = p.id;
        state.poolMode = p.pool;
        state.agentWeights = [...p.weights];
        renderMultiAgent();
        renderSimulatorResults();
      };
      presetBox.appendChild(btn);
    });

    const wSum = state.agentWeights.reduce((a, b) => a + b, 0);
    const slidersBox = document.getElementById("maSlidersGrid");
    slidersBox.innerHTML = "";
    ma.agents.forEach((ag, idx) => {
      const rawW = state.agentWeights[idx] ?? 20;
      const pct = wSum > 0 ? Math.round((rawW / wSum) * 100) : Math.round(100 / ma.agents.length);
      const item = document.createElement("div");
      item.className = "slider-item";
      item.innerHTML = `
        <div class="slider-head">
          <span class="slider-name" title="${ag.agentName}">${ag.agentName.replace(/專家$/, "")}</span>
          <span class="slider-pct">${pct}%</span>
        </div>
        <input type="range" min="0" max="100" step="5" value="${rawW}" data-aidx="${idx}" />
      `;
      item.querySelector("input").addEventListener("input", (ev) => {
        state.agentWeights[idx] = Number(ev.target.value);
        state.activePreset = "custom";
        renderMultiAgent();
        renderSimulatorResults();
      });
      slidersBox.appendChild(item);
    });

    const curDay = ma.nextWeek[dayIdx];
    const ens = curDay.agentPicks[0]?.probs39 ? computeCustomEnsemble(curDay) : {
      activeAgents: ma.agentCount,
      top5: curDay.top5,
      top5Probs: curDay.top5Probs,
      top5InclProbs: curDay.top5InclProbs || curDay.top5Probs.map((p) => p * 5),
      top5Votes: curDay.top5Votes,
      top10: curDay.top10.map((x) => ({ ...x, inclPct: x.inclPct ?? x.probPct * 5 }))
    };

    const modeTag = state.poolMode === "geometric" ? "對數幾何共識" : "線性加權";
    const heroBalls = ens.top5
      .map((num, idx) => `
        <div class="ma-ball-wrap">
          <span class="ball amber">${pad2(num)}</span>
          <span class="ma-ball-meta">入選 ${ens.top5InclProbs[idx].toFixed(2)}%（份額 ${ens.top5Probs[idx].toFixed(2)}%）</span>
          <span class="tag">${ens.top5Votes[idx]}/${ens.activeAgents} 票</span>
        </div>
      `)
      .join("");

    const maxP = Math.max(...ens.top10.map((x) => x.probPct), 1);
    const top10Html = ens.top10
      .map((x) => {
        const w = Math.min(100, Math.round((x.probPct / maxP) * 100));
        return `
          <div class="cand-item">
            <div class="cand-row">
              <span class="cand-num">號 ${pad2(x.num)} <small style="color:#67e8f9">(${x.votes}/${ens.activeAgents} 代理)</small></span>
              <span class="cand-pct">入選 ${x.inclPct.toFixed(2)}%（份額 ${x.probPct.toFixed(2)}%）</span>
            </div>
            <div class="bar-track"><div class="bar-fill" style="width:${w}%"></div></div>
          </div>
        `;
      })
      .join("");

    document.getElementById("maHero").innerHTML = `
      <div class="ma-hero-left">
        <div class="ma-hero-label">🏆 ${curDay.date}（${curDay.weekday}・${curDay.weekLabel}）多代理集成排序前 5 號（${modeTag}）</div>
        <div class="ma-hero-balls">${heroBalls}</div>
        <div class="section-sub">依未四捨五入原始機率排序；「份額」加總=100%（均勻 2.56%），「入選」採迭代縮放上限維持 39 號總和=500%（均勻 12.82%）。</div>
      </div>
      <div class="ma-top10">${top10Html}</div>
    `;

    const metaById = {};
    ma.agents.forEach((a) => { metaById[a.agentId] = a; });

    document.getElementById("maAgentsGrid").innerHTML = curDay.agentPicks
      .map((ap) => {
        const meta = metaById[ap.agentId];
        const b = meta ? meta.blind2026 : null;
        const balls = ap.top5.map((n) => `<span class="ball sm">${pad2(n)}</span>`).join("");
        const statLine = b
          ? `<span>2026均中 <strong>${b.avgHits}</strong></span><span>p=${b.pValue}</span><span>q=${b.qValue}</span><span>ROI ${b.roiPct}%</span>`
          : "";
        return `
          <div class="ma-agent-box">
            <div class="ma-agent-name">${ap.agentName}</div>
            <div class="balls-row">${balls}</div>
            <div class="ma-agent-stats">${statLine}</div>
            <div class="ma-agent-rationale">${ap.rationale || ""}</div>
          </div>
        `;
      })
      .join("");
  }

  // --- Custom 5-Ball Simulator + 5-Year In-Sample Lookback + Exact EV Calculator ---
  function computeAC(sorted5) {
    const diffs = new Set();
    for (let i = 0; i < 5; i++) {
      for (let j = i + 1; j < 5; j++) diffs.add(sorted5[j] - sorted5[i]);
    }
    return diffs.size - 4;
  }

  function renderSimulatorGrid() {
    const grid = document.getElementById("simPickerGrid");
    if (!grid) return;
    grid.innerHTML = "";
    for (let n = 1; n <= 39; n++) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "pick-btn" + (state.simPicks.includes(n) ? " picked" : "");
      btn.textContent = pad2(n);
      btn.onclick = () => {
        const idx = state.simPicks.indexOf(n);
        if (idx >= 0) {
          state.simPicks.splice(idx, 1);
        } else {
          if (state.simPicks.length >= 5) {
            showToast("單注最多選 5 顆號碼，請先取消一顆再選！");
            return;
          }
          state.simPicks.push(n);
          state.simPicks.sort((a, b) => a - b);
        }
        renderSimulatorGrid();
        renderSimulatorResults();
      };
      grid.appendChild(btn);
    }
  }

  function renderSimulatorResults() {
    const selBox = document.getElementById("simSelectedBalls");
    const structBox = document.getElementById("simStructTags");
    const lookBody = document.getElementById("simLookbackBody");
    const evBody = document.getElementById("simEvBody");
    const gateNote = document.getElementById("simGateNote");
    if (!selBox) return;

    if (state.simPicks.length === 0) {
      selBox.innerHTML = `<span class="section-sub">尚未選號，請點上方 01～39 球盤或使用右側快捷帶入</span>`;
    } else {
      selBox.innerHTML = state.simPicks.map((n) => `<span class="ball sm emerald">${pad2(n)}</span>`).join("");
    }

    // Show Pre-Test Gate summary
    const cg = state.data?.comboGate;
    if (cg && gateNote) {
      gateNote.innerHTML = `<strong>🔬 575,757 精確組合結構前置檢定（${cg.trainPeriod || "全訓練期"} 共 ${cg.trainDraws} 期）：</strong>${cg.summary}`;
    }

    // Render EV Calculator regardless of whether 5 balls are picked (pure hypergeometric theory)
    const K = Math.max(1, Math.min(2000, Number(state.evDraws) || 6));
    const B = Math.max(1, Math.min(50, Number(state.evBets) || 1));
    const totalBets = K * B;
    const totalCost = totalBets * 50;
    const p5 = 1 / 575757;
    const p4 = 170 / 575757;
    const p3 = 5610 / 575757;
    const p2 = 59840 / 575757;
    const pAny = (1 + 170 + 5610 + 59840) / 575757;
    const atLeast = (p) => (1 - Math.pow(1 - p, totalBets)) * 100;
    const expReturn = totalCost * 0.5583952952;
    const expNet = expReturn - totalCost;

    evBody.innerHTML = `
      <div class="sim-kv-grid">
        <div class="sim-kv">
          <div class="sim-kv-label">總投入成本 (${totalBets} 注)</div>
          <div class="sim-kv-val">NT$${totalCost.toLocaleString()}</div>
        </div>
        <div class="sim-kv">
          <div class="sim-kv-label">理論期望損益 (ROI -44.16%)</div>
          <div class="sim-kv-val neg">-NT$${Math.round(Math.abs(expNet)).toLocaleString()}</div>
        </div>
        <div class="sim-kv">
          <div class="sim-kv-label">至少中 1 次肆獎(2星)以上</div>
          <div class="sim-kv-val">${atLeast(pAny).toFixed(2)}%</div>
        </div>
        <div class="sim-kv">
          <div class="sim-kv-label">至少中 1 次參獎(3星) / 貳獎(4星)</div>
          <div class="sim-kv-val">${atLeast(p3).toFixed(2)}% / ${atLeast(p4).toFixed(2)}%</div>
        </div>
      </div>
      <div class="section-sub">理論期望回收 NT$${Math.round(expReturn).toLocaleString()}（RTP 55.84%）；頭獎(5星)至少中 1 次機率 ${atLeast(p5).toFixed(4)}%。長期連買期望損益必為負值。</div>
    `;

    if (state.simPicks.length < 5) {
      structBox.innerHTML = `<span class="tag">還差 ${5 - state.simPicks.length} 顆即可進行結構體檢與全歷史對獎</span>`;
      lookBody.innerHTML = `<div class="section-sub">請選滿 5 顆號碼，系統將立即比對全歷史共 ${state.data.totalDraws.toLocaleString()} 期真實官方開獎。</div>`;
      return;
    }

    // 1) Structure Health Check
    const picks = [...state.simPicks].sort((a, b) => a - b);
    const sum = picks.reduce((a, b) => a + b, 0);
    const odd = picks.filter((x) => x % 2 === 1).length;
    const low = picks.filter((x) => x <= 19).length;
    const span = picks[4] - picks[0];
    let consec = 0;
    for (let i = 0; i < 4; i++) if (picks[i + 1] - picks[i] === 1) consec++;
    const ac = computeAC(picks);
    const acTheo = cg?.ac?.bins?.[ac]?.theoPct;
    const coTheo = cg?.consec?.bins?.[consec]?.theoPct;

    structBox.innerHTML = `
      <span class="tag">和值 ${sum} (理論均100)</span>
      <span class="tag">${odd}奇${5 - odd}偶</span>
      <span class="tag">小${low}:大${5 - low}</span>
      <span class="tag">跨度 ${span}</span>
      <span class="tag">連號 ${consec}組${coTheo !== undefined ? ` (${coTheo}%)` : ""}</span>
      <span class="tag week-tag">AC=${ac}${acTheo !== undefined ? ` (理論佔 ${acTheo}%)` : ""}</span>
    `;

    // 2) Instant Full-History In-Sample Lookback
    const hist = state.data.historyCompact || [];
    const pickSet = new Set(picks);
    const hitCnt = [0, 0, 0, 0, 0, 0];
    let totalPrize = 0;
    let bestHit = 0;
    let bestDate = "無";
    const prizeMap = [0, 0, 50, 300, 20000, 8000000];

    for (let i = 0; i < hist.length; i++) {
      const nums = hist[i][2];
      let h = 0;
      for (let k = 0; k < 5; k++) if (pickSet.has(nums[k])) h++;
      hitCnt[h]++;
      totalPrize += prizeMap[h];
      if (h >= 3 && (h > bestHit || (h === bestHit && hist[i][1] > bestDate))) {
        bestHit = h;
        bestDate = `${hist[i][1]}（第 ${hist[i][0]} 期）`;
      }
    }

    const histCost = hist.length * 50;
    const histRoi = histCost > 0 ? ((totalPrize - histCost) / histCost) * 100 : 0;

    // Also compute current custom-ensemble inclusion probs for these 5 balls
    let ensLine = "";
    const ma = state.data.multiAgent;
    if (ma && ma.nextWeek && ma.nextWeek[state.selectedDayIdx]) {
      const curDay = ma.nextWeek[state.selectedDayIdx];
      const ens = curDay.agentPicks[0]?.probs39 ? computeCustomEnsemble(curDay) : null;
      if (ens) {
        const items = picks.map((n) => `${pad2(n)}:${(ens.inclProbs[n - 1] * 100).toFixed(1)}%`).join("、");
        ensLine = `<div class="section-sub"><strong>${curDay.date} 當前集成單球入選率：</strong>${items}</div>`;
      }
    }

    lookBody.innerHTML = `
      <div class="sim-kv-grid">
        <div class="sim-kv">
          <div class="sim-kv-label">2 / 3 / 4 / 5 星次數（共 ${hist.length} 期）</div>
          <div class="sim-kv-val">${hitCnt[2]} / ${hitCnt[3]} / ${hitCnt[4]} / ${hitCnt[5]}</div>
        </div>
        <div class="sim-kv">
          <div class="sim-kv-label">事後獎金 / 成本 NT$${histCost.toLocaleString()}</div>
          <div class="sim-kv-val ${histRoi >= 0 ? "pos" : "neg"}">NT$${totalPrize.toLocaleString()} (${histRoi >= 0 ? "+" : ""}${histRoi.toFixed(1)}%)</div>
        </div>
      </div>
      <div class="section-sub">歷史最高星等（3星以上）：${bestHit >= 3 ? `${bestHit} 星 @ ${bestDate}` : "全歷史期間尚未中過 3 星以上"}</div>
      ${ensLine}
    `;
  }

  function renderAll() {
    renderHeader();
    renderAdvancedModels();
    renderPrevDrawSuite();
    renderMultiAgent();
    renderControls();
    renderNextWeekCards();
    renderBreakdown();
    renderHeatmap();
    renderRecentDraws();
    renderScorecard();
    if (state.simPicks.length === 0 && state.data.multiAgent?.nextWeek?.[0]?.top5) {
      state.simPicks = [...state.data.multiAgent.nextWeek[0].top5];
    }
    renderSimulatorGrid();
    renderSimulatorResults();
  }

  // Event bindings
  document.querySelectorAll("#archSwitch .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.arch = btn.dataset.arch;
      renderControls();
      renderNextWeekCards();
      renderBreakdown();
    });
  });

  document.querySelectorAll("#heatmapTabs .pill").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.heatmapMode = btn.dataset.mode;
      document.querySelectorAll("#heatmapTabs .pill").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      renderHeatmap();
    });
  });

  document.getElementById("btnSyncNow").addEventListener("click", triggerLiveSync);

  // Prev-draw suite view toggle
  document.querySelectorAll("#prevSuiteViewSwitch .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.prevSuiteView = btn.dataset.view;
      renderPrevDrawSuite();
    });
  });

  // Pool mode switch
  document.querySelectorAll("#poolModeSwitch .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.poolMode = btn.dataset.pool;
      state.activePreset = "custom";
      renderMultiAgent();
      renderSimulatorResults();
    });
  });

  // Simulator quick buttons & EV controls
  document.getElementById("btnSimLoadEnsemble")?.addEventListener("click", () => {
    const ma = state.data?.multiAgent;
    if (!ma) return;
    const curDay = ma.nextWeek[Math.min(state.selectedDayIdx, ma.nextWeek.length - 1)];
    const ens = curDay.agentPicks[0]?.probs39 ? computeCustomEnsemble(curDay) : curDay;
    state.simPicks = [...ens.top5].sort((a, b) => a - b);
    renderSimulatorGrid();
    renderSimulatorResults();
  });

  document.getElementById("btnSimLoadA")?.addEventListener("click", () => {
    const day = state.data?.forecasts?.ModelA?.[state.factor]?.[state.selectedDayIdx];
    if (!day) return;
    state.simPicks = [...day.picked].sort((a, b) => a - b);
    renderSimulatorGrid();
    renderSimulatorResults();
  });

  document.getElementById("btnSimLoadB")?.addEventListener("click", () => {
    const day = state.data?.forecasts?.ModelB?.[state.factor]?.[state.selectedDayIdx];
    if (!day) return;
    state.simPicks = [...day.picked].sort((a, b) => a - b);
    renderSimulatorGrid();
    renderSimulatorResults();
  });

  document.getElementById("btnSimRandom")?.addEventListener("click", () => {
    const pool = Array.from({ length: 39 }, (_, i) => i + 1);
    for (let i = pool.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      [pool[i], pool[j]] = [pool[j], pool[i]];
    }
    state.simPicks = pool.slice(0, 5).sort((a, b) => a - b);
    renderSimulatorGrid();
    renderSimulatorResults();
  });

  document.getElementById("btnSimClear")?.addEventListener("click", () => {
    state.simPicks = [];
    renderSimulatorGrid();
    renderSimulatorResults();
  });

  document.getElementById("evDrawsInput")?.addEventListener("input", (e) => {
    state.evDraws = Number(e.target.value) || 1;
    renderSimulatorResults();
  });

  document.getElementById("evBetsInput")?.addEventListener("input", (e) => {
    state.evBets = Number(e.target.value) || 1;
    renderSimulatorResults();
  });

  document.querySelectorAll(".ev-preset").forEach((btn) => {
    btn.addEventListener("click", () => {
      const k = Number(btn.dataset.k);
      state.evDraws = k;
      const inp = document.getElementById("evDrawsInput");
      if (inp) inp.value = k;
      renderSimulatorResults();
    });
  });

  loadDashboardData();
})();
