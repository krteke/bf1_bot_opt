(() => {
  const S = {
    schema: null,
    catalog: null,
    state: null,
    draft: null,
    tuningDraft: null,
    tuningDirty: false,
    tuningCatalogOpen: true,
    tuningNameMap: new Map(),
    namesDraft: [],
    namesDirty: false,
    userPresets: [],
    banTab: "weapons",
    liveTimer: null,
    lastKnownMtime: 0,
  };

  const $ = (id) => document.getElementById(id);
  const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const deepClone = (o) => JSON.parse(JSON.stringify(o));

  let toastTimer = null;
  function toast(msg, isErr = false) {
    const el = $("toast");
    el.textContent = msg;
    el.className = "toast" + (isErr ? " err" : "");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.add("hidden"), 3400);
  }

  async function api(url, opts = {}) {
    const res = await fetch(url, {
      headers: { "Content-Type": "application/json" },
      ...opts,
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
    return data;
  }

  function syncTag(sync) {
    const map = { live: "热生效", respawn: "复活生效", restart: "需重启" };
    return `<span class="sync-tag ${sync}">${map[sync] || sync}</span>`;
  }

  function calcDiffs() {
    if (!S.state || !S.draft || !S.schema) return [];
    const oldCfg = S.state.config;
    const diffs = [];
    for (const f of S.schema.match_fields) {
      if (oldCfg.match[f.key] !== S.draft.match[f.key])
        diffs.push({ section: f.section, key: f.key, label: f.label, sync: f.sync, old: oldCfg.match[f.key], new: S.draft.match[f.key] });
    }
    for (const sw of S.schema.bot_switches) {
      if (oldCfg.switches[sw.key] !== S.draft.switches[sw.key])
        diffs.push({ section: "Bots", key: sw.key, label: sw.label, sync: "restart", old: oldCfg.switches[sw.key], new: S.draft.switches[sw.key] });
    }
    for (const f of S.schema.operations_fields) {
      if (oldCfg.operations[f.key] !== S.draft.operations[f.key])
        diffs.push({ section: "Operations", key: f.key, label: f.label, sync: f.sync, old: oldCfg.operations[f.key], new: S.draft.operations[f.key] });
    }
    for (const f of S.schema.offline_fields) {
      if (oldCfg.offline[f.key] !== S.draft.offline[f.key])
        diffs.push({ section: "OfflineAI", key: f.key, label: f.label, sync: f.sync, old: oldCfg.offline[f.key], new: S.draft.offline[f.key] });
    }
    return diffs;
  }

  function updateSaveBar() {
    const diffs = calcDiffs();
    const hasChanges = diffs.length > 0 || S.namesDirty;
    const bar = $("saveBar");
    bar.classList.toggle("has-changes", hasChanges);
    $("btnDiscard").disabled = !hasChanges;
    if (!hasChanges) {
      $("saveInfo").textContent = "当前配置已与磁盘同步（支持运行中 1 秒热生效）";
      return;
    }
    const cLive = diffs.filter((d) => d.sync === "live").length;
    const cRespawn = diffs.filter((d) => d.sync === "respawn").length;
    const cRestart = diffs.filter((d) => d.sync === "restart").length + (S.namesDirty ? 1 : 0);
    const parts = [];
    if (cLive) parts.push(`${cLive} 项即时热生效`);
    if (cRespawn) parts.push(`${cRespawn} 项下次复活生效`);
    if (cRestart) parts.push(`${cRestart} 项需重启生效`);
    $("saveInfo").textContent = `未保存更改 (${diffs.length + (S.namesDirty ? 1 : 0)}): ${parts.join(" · ")}`;
  }

  // ---- Generic Field Renderer ----
  function renderField(spec, bucket, keyOverride) {
    const k = keyOverride || spec.key;
    const val = S.draft[bucket][k];
    const oldVal = S.state.config[bucket][k];
    const dirty = val !== oldVal ? " dirty" : "";
    const tag = syncTag(spec.sync || "restart");
    const desc = spec.desc ? `<div class="field-desc">${esc(spec.desc)}</div>` : "";
    const searchAttr = `data-search="${esc((spec.label + " " + k + " " + (spec.desc || "")).toLowerCase())}"`;

    if (spec.type === "bool") {
      return `
        <div class="field${dirty}" ${searchAttr}>
          <label class="toggle-row">
            <span class="field-label">${esc(spec.label)}</span>
            <div class="row-gap">${tag}<input type="checkbox" data-bucket="${bucket}" data-key="${k}" ${val ? "checked" : ""}></div>
          </label>
          ${desc}
        </div>`;
    }
    if (spec.type === "enum") {
      const choiceLabels = {
        off: "关闭 (不限)", loose: "宽松 (优先本阵营)", strict: "严格 (仅本阵营/通用)",
        entente: "协约国 (英/法/美/意/俄)", central: "同盟国 (德/奥匈/奥斯曼)",
      };
      const modeMap = Object.fromEntries(S.schema.modes.map((m) => [m.id, `${m.label} (${m.id})`]));
      const opts = spec.choices.map((c) => `<option value="${esc(c)}" ${c === val ? "selected" : ""}>${esc(modeMap[c] || choiceLabels[c] || c)}</option>`).join("");
      return `
        <div class="field${dirty}" ${searchAttr}>
          <div class="field-head"><span class="field-label">${esc(spec.label)}</span>${tag}</div>
          <select data-bucket="${bucket}" data-key="${k}">${opts}</select>
          ${desc}
        </div>`;
    }
    // int
    const min = spec.stock !== undefined ? spec.stock : spec.min;
    return `
      <div class="field${dirty}" ${searchAttr}>
        <div class="field-head"><span class="field-label">${esc(spec.label)}</span>${tag}</div>
        <input type="number" data-bucket="${bucket}" data-key="${k}" value="${val}" min="${min}" max="${spec.max}" step="${spec.step || 1}">
        ${desc}
      </div>`;
  }

  function bindFieldEvents(root) {
    root.querySelectorAll("[data-bucket][data-key]").forEach((el) => {
      const handler = () => {
        const bucket = el.dataset.bucket;
        const key = el.dataset.key;
        if (el.type === "checkbox") S.draft[bucket][key] = el.checked;
        else if (el.type === "number") S.draft[bucket][key] = Number(el.value);
        else S.draft[bucket][key] = el.value;
        el.closest(".field")?.classList.toggle("dirty", S.draft[bucket][key] !== S.state.config[bucket][key]);
        updateDerivedUI();
      };
      el.addEventListener("change", handler);
      if (el.type === "number") el.addEventListener("input", handler);
    });
  }

  function updateDerivedUI() {
    updateSaveBar();
    renderWeightBar();
    renderDamagePreview();
    refreshLaunchCommands();
  }

  // ---- Health & Match Tab ----
  function renderHealth() {
    const h = S.state.health || {};
    const badge = $("healthBadge");
    if (!h.exists) {
      badge.className = "pill warn";
      badge.textContent = "未选择目录";
      $("healthGrid").innerHTML = "";
      $("healthIssues").innerHTML = (h.issues || []).map((i) => `<li>${esc(i)}</li>`).join("");
      return;
    }
    badge.className = h.ready ? "pill ok" : "pill warn";
    badge.textContent = h.ready ? "就绪 (Linux 合并补丁)" : `需检查 (${h.issues.length})`;
    const items = [
      ["dinput8.dll", h.dinput8?.linux_compat ? "Linux 合并版 ✓" : (h.dinput8?.kind || "缺失")],
      ["原版 MSK DLL", h.msk_dll?.name ? `${h.msk_dll.name} (${h.msk_dll.version})` : "缺失"],
      ["宿主程序", h.host?.exists ? h.host.version : "缺失 bf1_no_drm.exe"],
      ["cabinet.dll", h.cabinet_dll ? "存在 ✓" : "缺失 (需 Win64 原版)"],
      ["2042LSX / 导航包", `${h.lsx_dll ? "LSX ✓" : "缺 LSX"} · ${h.nav_pack ? "Nav ✓" : "缺 Nav"}`],
      ["独立服端口", String(h.server_port || 25200)],
    ];
    $("healthGrid").innerHTML = items.map(([k, v]) => `<div class="kv-item"><div class="kv-k">${esc(k)}</div><div class="kv-v">${esc(v)}</div></div>`).join("");
    $("healthIssues").innerHTML = (h.issues || []).map((i) => `<li>${esc(i)}</li>`).join("");
  }

  function renderMatchTab() {
    renderHealth();
    const grid = $("matchFieldsGrid");
    grid.innerHTML = S.schema.match_fields.map((f) => renderField(f, "match")).join("");
    bindFieldEvents(grid);

    $("builtinPresets").innerHTML = S.schema.presets.map((p) => `
      <div class="preset-card">
        <div>
          <div class="preset-title">${esc(p.name)}</div>
          <div class="preset-desc">${esc(p.description)}</div>
        </div>
        <button class="btn sm" data-apply-builtin="${esc(p.id)}">应用到草稿</button>
      </div>
    `).join("");
    $("builtinPresets").querySelectorAll("[data-apply-builtin]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const p = S.schema.presets.find((x) => x.id === btn.dataset.applyBuiltin);
        if (!p) return;
        for (const [b, kv] of Object.entries(p.patch)) {
          Object.assign(S.draft[b], kv);
        }
        renderAllEditors();
        toast(`已应用预设「${p.name}」，请点击保存生效`);
      });
    });

    const ips = S.state.local_ips || [];
    const port = S.state.health?.server_port || 25200;
    $("localIps").textContent = ips.length ? `本机局域网地址：${ips.map((ip) => `${ip}:${port}`).join(" / ")}` : "";
    refreshLaunchCommands();
  }

  async function refreshLaunchCommands() {
    if (!S.state?.game_dir) {
      $("launchCmds").innerHTML = `<div class="muted-note">选择游戏目录后自动生成 Proton 启动命令</div>`;
      return;
    }
    const extra = [];
    if (S.draft.offline.RespawnEnabled) {
      const sec = S.draft.offline.RespawnSeconds || 15;
      const scale = Number((sec / 15).toFixed(4));
      const mandown = Number(Math.min(1, sec / 29).toFixed(4));
      extra.push(`-Server.SoldierRespawnTimeScale ${scale} -SyncedGame.ManDownTimeModifier ${mandown}`);
    }
    const p = Number(S.draft.offline.EngineProcessors || 0);
    if ([4, 8, 12, 16, 20, 24].includes(p)) {
      extra.push(`-Thread.ProcessorCount ${p} -Thread.MaxProcessorCount ${p} -Thread.MinFreeProcessorCount 0`);
    }
    const dp = $("launchDataPath").value.trim().replace(/^"|"$/g, "");
    if (dp) extra.push(`-dataPath "${dp}"`);
    const extraStr = extra.length ? " " + extra.join(" ") : "";
    const detectedProton = S.state?.launch?.proton_detected || "";
    const protonInput = $("launchProtonPath");
    protonInput.placeholder = detectedProton
      ? `留空自动使用已检测到: ${detectedProton}`
      : "留空交给 umu-run 默认 Proton（或填 Proton 目录）";
    const proton = protonInput.value.trim() || detectedProton;
    const protonPrefix = proton ? `PROTONPATH="${proton}" ` : "";
    const ov = 'WINEDLLOVERRIDES="dinput8=n,b;cabinet=n,b"';
    const exe = `${S.state.game_dir}/bf1_no_drm.exe`;
    const joinIp = $("launchServerIp").value.trim() || `127.0.0.1:${S.state.health?.server_port || 25200}`;

    const rows = [
      ["Steam 启动项", `${ov} %command%${extraStr}`],
      ["umu 单人", `${protonPrefix}${ov} umu-run "${exe}"${extraStr}`],
      ["umu 独立服", `${protonPrefix}${ov} umu-run "${exe}" -server${extraStr}`],
      ["umu 加入服", `${protonPrefix}${ov} umu-run "${exe}" -Client.ServerIp ${joinIp}${extraStr}`],
    ];
    $("launchCmds").innerHTML = rows.map(([label, cmd], i) => `
      <div class="cmd-row">
        <span class="cmd-tag">${esc(label)}</span>
        <code id="cmdCode${i}">${esc(cmd)}</code>
        <button class="btn sm ghost" data-copy-idx="${i}">复制</button>
      </div>
    `).join("");
    $("launchCmds").querySelectorAll("[data-copy-idx]").forEach((btn) => {
      btn.addEventListener("click", () => {
        navigator.clipboard?.writeText(rows[Number(btn.dataset.copyIdx)][1]).then(() => toast("已复制到剪贴板"));
      });
    });
  }

  // ---- Combat & Loadout Tab ----
  function renderCombatTab() {
    const byGroup = (g) => S.schema.offline_fields.filter((f) => f.group === g);

    const eliteGrid = $("eliteFieldsGrid");
    eliteGrid.innerHTML = byGroup("elite").filter((f) => f.key !== "EliteMask").map((f) => renderField(f, "offline")).join("");
    bindFieldEvents(eliteGrid);

    const mask = Number(S.draft.offline.EliteMask || 0);
    $("eliteMaskGrid").innerHTML = S.schema.elite_classes.map((ec) => `
      <label class="check-card">
        <input type="checkbox" data-elite-bit="${ec.bit}" ${(mask & ec.bit) ? "checked" : ""}>
        <span>${esc(ec.label)}</span>
      </label>
    `).join("");
    $("eliteMaskGrid").querySelectorAll("[data-elite-bit]").forEach((cb) => {
      cb.addEventListener("change", () => {
        let m = 0;
        $("eliteMaskGrid").querySelectorAll("[data-elite-bit]").forEach((x) => {
          if (x.checked) m |= Number(x.dataset.eliteBit);
        });
        S.draft.offline.EliteMask = m;
        updateSaveBar();
      });
    });

    const combatGrid = $("combatFieldsGrid");
    combatGrid.innerHTML = byGroup("combat").map((f) => renderField(f, "offline")).join("");
    bindFieldEvents(combatGrid);

    const cavGrid = $("cavalryFieldsGrid");
    cavGrid.innerHTML = byGroup("cavalry").map((f) => renderField(f, "offline")).join("");
    bindFieldEvents(cavGrid);

    const infGrid = $("infantryFieldsGrid");
    infGrid.innerHTML = byGroup("infantry").map((f) => renderField(f, "offline")).join("");
    bindFieldEvents(infGrid);
    renderWeightBar();

    // Bot names
    const namesWrap = $("namesToggleWrap");
    const nameField = S.schema.offline_fields.find((f) => f.key === "RandomBotNames");
    namesWrap.innerHTML = renderField(nameField, "offline");
    bindFieldEvents(namesWrap);
    $("botNamesArea").value = S.namesDraft.join("\n");
    updateNamesStats();

    // Native 20 bot switches grouped
    const groups = [
      ["combat", "战斗与支援"],
      ["vehicle", "载具与驾驶"],
      ["nav", "导航与移动"],
    ];
    $("botSwitchesGrid").innerHTML = groups.map(([gid, title]) => {
      const items = S.schema.bot_switches.filter((s) => s.group === gid);
      return `<div class="switch-col"><h3>${title}</h3>${items.map((sw) => `
        <label class="toggle-row" data-search="${esc((sw.label + " " + sw.key).toLowerCase())}" style="padding:4px 0;">
          <span>${esc(sw.label)} <span class="cat-sub">${esc(sw.key)}</span></span>
          <input type="checkbox" data-bucket="switches" data-key="${sw.key}" ${S.draft.switches[sw.key] ? "checked" : ""}>
        </label>
      `).join("")}</div>`;
    }).join("");
    bindFieldEvents($("botSwitchesGrid"));

    renderBanCatalog();
  }

  function renderWeightBar() {
    const o = S.draft?.offline;
    if (!o) return;
    const vals = [o.class_weight_assault, o.class_weight_medic, o.class_weight_support, o.class_weight_scout];
    const total = vals.reduce((a, b) => a + b, 0) || 1;
    const cls = ["w-assault", "w-medic", "w-support", "w-scout"];
    const names = ["突击", "医疗", "支援", "侦察"];
    $("weightBar").innerHTML = vals.map((v, i) => {
      const pct = ((v / total) * 100).toFixed(1);
      return `<div class="${cls[i]}" style="width:${pct}%" title="${names[i]} ${pct}%"></div>`;
    }).join("");
  }

  function getBanList(tab = S.banTab) {
    const key = tab === "weapons" ? "banned_weapons" : "banned_gadgets";
    return (S.draft.offline[key] || "").split(",").map((s) => s.trim()).filter(Boolean);
  }

  function setBanList(list, tab = S.banTab) {
    const key = tab === "weapons" ? "banned_weapons" : "banned_gadgets";
    const seen = new Set();
    const out = [];
    for (const x of list) {
      const low = x.toLowerCase();
      if (!seen.has(low)) { seen.add(low); out.push(x); }
    }
    S.draft.offline[key] = out.join(",");
    renderBanCatalog();
    updateSaveBar();
  }

  function renderBanCatalog() {
    const wList = getBanList("weapons");
    const gList = getBanList("gadgets");
    $("banWeaponCount").textContent = String(wList.length);
    $("banGadgetCount").textContent = String(gList.length);
    $("banTabWeapons").className = "btn sm " + (S.banTab === "weapons" ? "active-toggle" : "ghost");
    $("banTabGadgets").className = "btn sm " + (S.banTab === "gadgets" ? "active-toggle" : "ghost");

    const active = S.banTab === "weapons" ? wList : gList;
    const activeLow = new Set(active.map((x) => x.toLowerCase()));
    $("rawBanInput").value = active.join(",");

    $("activeBanChips").innerHTML = active.length
      ? active.map((id) => `<span class="chip" data-unban="${esc(id)}">${esc(id)} ×</span>`).join("")
      : `<span class="muted-note">当前未禁用任何${S.banTab === "weapons" ? "武器" : "装备"}</span>`;
    $("activeBanChips").querySelectorAll("[data-unban]").forEach((el) => {
      el.addEventListener("click", () => {
        const target = el.dataset.unban.toLowerCase();
        setBanList(active.filter((x) => x.toLowerCase() !== target));
      });
    });

    const q = ($("catalogSearch").value || "").trim().toLowerCase();
    const mode = $("catalogMode").value;
    let html = "";

    if (mode === "family") {
      const groups = S.banTab === "weapons" ? S.catalog.weapon_families : S.catalog.gadget_folders;
      for (const g of groups) {
        const items = g.items.filter((it) => !q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q));
        if (!items.length) continue;
        html += `<div class="cat-group-title">${esc(g.group)}</div>`;
        for (const it of items) {
          const isBan = activeLow.has(it.id.toLowerCase());
          html += `<div class="cat-item${isBan ? " banned" : ""}" data-toggle-ban="${esc(it.id)}">
            <div><div>${esc(it.name)}</div><div class="cat-sub">${esc(it.id)}</div></div>
            <span>${isBan ? "已禁" : "+"}</span>
          </div>`;
        }
      }
    } else {
      const items = (S.banTab === "weapons" ? S.catalog.weapons : S.catalog.gadgets).filter(
        (it) => !q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || it.group.toLowerCase().includes(q)
      );
      let lastG = "";
      for (const it of items) {
        if (it.group !== lastG) {
          lastG = it.group;
          html += `<div class="cat-group-title">${esc(lastG)}</div>`;
        }
        const isBan = activeLow.has(it.id.toLowerCase());
        const fac = it.faction === "entente" ? "协约" : it.faction === "central" ? "同盟" : "";
        html += `<div class="cat-item${isBan ? " banned" : ""}" data-toggle-ban="${esc(it.id)}">
          <div><div>${esc(it.name)} ${fac ? `<span class="cat-sub">[${fac}]</span>` : ""}</div><div class="cat-sub">${esc(it.id)}</div></div>
          <span>${isBan ? "已禁" : "+"}</span>
        </div>`;
      }
    }

    $("catalogGrid").innerHTML = html || `<div class="muted-note">没有匹配项</div>`;
    $("catalogGrid").querySelectorAll("[data-toggle-ban]").forEach((el) => {
      el.addEventListener("click", () => {
        const id = el.dataset.toggleBan;
        if (activeLow.has(id.toLowerCase())) {
          setBanList(active.filter((x) => x.toLowerCase() !== id.toLowerCase()));
        } else {
          setBanList([...active, id]);
        }
      });
    });
  }

  function updateNamesStats() {
    const lines = $("botNamesArea").value.split("\n").map((s) => s.trim()).filter(Boolean);
    const enc = new TextEncoder();
    const tooLong = lines.filter((s) => enc.encode(s).length > 23);
    $("namesStats").textContent = `共 ${lines.length} 个代号（上限 255）` + (tooLong.length ? ` · 有 ${tooLong.length} 个超长 (>23 UTF-8 字节): ${tooLong[0]}` : "");
  }

  // ---- Rules & Vehicles Tab ----
  function renderRulesTab() {
    const byGroup = (g) => S.schema.offline_fields.filter((f) => f.group === g);

    const dmgGrid = $("damageFieldsGrid");
    dmgGrid.innerHTML = byGroup("damage").map((f) => renderField(f, "offline")).join("");
    bindFieldEvents(dmgGrid);
    renderDamagePreview();

    const opsGrid = $("opsFieldsGrid");
    opsGrid.innerHTML = S.schema.operations_fields.map((f) => renderField({ ...f, type: "int", step: 1 }, "operations")).join("");
    bindFieldEvents(opsGrid);

    const vehGrid = $("vehicleRulesGrid");
    vehGrid.innerHTML = byGroup("vehicle").map((f) => renderField(f, "offline")).join("");
    bindFieldEvents(vehGrid);

    const rpGrid = $("respawnPerfGrid");
    rpGrid.innerHTML = [...byGroup("respawn"), ...byGroup("perf"), ...byGroup("telemetry")].map((f) => renderField(f, "offline")).join("");
    bindFieldEvents(rpGrid);

    renderVehicleClaims();
  }

  function renderDamagePreview() {
    const o = S.draft?.offline;
    if (!o) return;
    const g = o.soldier_damage_percent / 100;
    const dealt = Math.round(g * o.player_damage_dealt_percent);
    const taken = Math.round(g * o.player_damage_taken_percent);
    const bots = Math.round(g * o.ai_damage_percent);
    $("damagePreview").innerHTML = `
      <span>实际生效倍率：</span>
      <strong>玩家输出 ${dealt}%</strong>
      <strong>玩家承伤 ${taken}%</strong>
      <strong>人机互伤 ${bots}%</strong>
    `;
  }

  function renderVehicleClaims() {
    const wrap = $("vehicleClaimsWrap");
    wrap.innerHTML = S.schema.vehicle_claim_groups.map((grp) => `
      <div class="claim-group">
        <div class="claim-group-head">
          <strong>${esc(grp.label)}</strong>
          <div class="row-gap">
            <button class="btn sm ghost" data-claim-grp="${grp.id}" data-claim-val="100">全部 100%</button>
            <button class="btn sm ghost" data-claim-grp="${grp.id}" data-claim-val="50">全部 50%</button>
            <button class="btn sm danger" data-claim-grp="${grp.id}" data-claim-val="0">全部禁开 (0%)</button>
          </div>
        </div>
        <div class="claim-grid">
          ${grp.items.map(([k, label]) => {
            const v = S.draft.offline[k];
            return `
              <div class="claim-row" data-search="${esc((label + " " + k).toLowerCase())}">
                <div class="claim-row-top">
                  <span>${esc(label)}</span>
                  <strong id="claimVal_${k}">${v}%</strong>
                </div>
                <input type="range" min="0" max="100" step="5" value="${v}" data-claim-key="${k}">
              </div>`;
          }).join("")}
        </div>
      </div>
    `).join("");

    wrap.querySelectorAll("[data-claim-key]").forEach((inp) => {
      inp.addEventListener("input", () => {
        const k = inp.dataset.claimKey;
        S.draft.offline[k] = Number(inp.value);
        $(`claimVal_${k}`).textContent = `${inp.value}%`;
        updateSaveBar();
      });
    });
    wrap.querySelectorAll("[data-claim-grp]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const grp = S.schema.vehicle_claim_groups.find((g) => g.id === btn.dataset.claimGrp);
        const val = Number(btn.dataset.claimVal);
        for (const [k] of grp.items) S.draft.offline[k] = val;
        renderVehicleClaims();
        updateSaveBar();
      });
    });
  }

  // ---- Live Sync (Processes + SHM Panel + Telemetry) ----
  async function pollLive() {
    if (document.hidden || !S.state) return;
    try {
      const data = await api("/api/live");
      renderLiveProcesses(data.processes || []);
      renderShmPanel(data.panel || {});
      renderTelemetry(data.telemetry || {});
      renderTuningLiveStatus(data.panel || {}, data.telemetry || {});

      if (data.config_mtime && S.lastKnownMtime && Math.abs(data.config_mtime - S.lastKnownMtime) > 0.01) {
        $("externalEditBanner").classList.remove("hidden");
      }
    } catch (_) {
      // silent during transient poll
    }
  }

  function renderLiveProcesses(procs) {
    const badge = $("liveBadge");
    if (!procs.length) {
      badge.className = "status-pill muted";
      badge.textContent = "游戏未运行";
      return;
    }
    const labels = procs.map((p) => ({ server: "独立服", solo: "单人局", client: "客户端", bootstrap: "引导中" }[p.role] || p.role) + ` #${p.pid}`);
    badge.className = "status-pill ok";
    badge.textContent = `运行中: ${labels.join(" + ")}`;
  }

  function renderShmPanel(panel) {
    const badge = $("shmBadge");
    if (!panel.online) {
      badge.className = "pill muted";
      badge.textContent = "离线";
      $("shmSummary").textContent = "启动独立服 (-server) 后，面板自动通过 bf1bot_panel.shm 实时同步在线玩家并提供换边、换座、巨兽控制。";
      $("shmPlayers").innerHTML = "";
      return;
    }
    badge.className = "pill ok";
    badge.textContent = `在线 · PID ${panel.server_pid}`;
    $("shmSummary").textContent = `在线玩家 ${panel.players.length} 人 · 玩家精英兵: ${panel.player_elites ? "已开启" : "未开启"} · 心跳延迟 ${panel.age_ms}ms`;

    if (!panel.players.length) {
      $("shmPlayers").innerHTML = `<div class="muted-note">当前无人类玩家连接（可点击右上角打开 MSK 原生面板 :10721）</div>`;
      return;
    }
    const fl = panel.flags || {};
    $("shmPlayers").innerHTML = panel.players.map((pl) => {
      const status = [
        `队伍 ${pl.team}`,
        pl.deployed ? "已部署" : "部署界面",
        pl.mounted ? (pl.behemoth ? "巨兽中" : "载具中") : "步兵",
        pl.controls ? "已绑定本机快捷键" : "",
      ].filter(Boolean).join(" · ");
      const seatBtns = fl.seats && pl.mounted
        ? [1, 2, 3, 4, 5, 6, 7, 8].map((n) => `<button class="btn sm ghost" data-act="${n + 2}" data-slot="${pl.slot}" data-ticket="${pl.ticket}">座${n}</button>`).join("")
        : "";
      return `
        <div class="player-card">
          <div class="player-head">
            <strong>槽位 #${pl.slot}</strong>
            <span class="muted-note">${esc(status)}</span>
          </div>
          <div class="player-actions">
            ${fl.teams ? `<button class="btn sm" data-act="1" data-slot="${pl.slot}" data-ticket="${pl.ticket}">换边 (F10)</button>` : ""}
            ${fl.fixed_yield && pl.deployed && !pl.mounted ? `<button class="btn sm" data-act="2" data-slot="${pl.slot}" data-ticket="${pl.ticket}">固定武器让位</button>` : ""}
            ${fl.behemoth && pl.deployed && !pl.mounted ? `<button class="btn sm" data-act="11" data-slot="${pl.slot}" data-ticket="${pl.ticket}">登乘巨兽</button>` : ""}
            ${fl.behemoth && pl.behemoth ? `<button class="btn sm danger" data-act="12" data-slot="${pl.slot}" data-ticket="${pl.ticket}">离开巨兽</button>` : ""}
            ${!pl.controls ? `<button class="btn sm ghost" data-act="13" data-slot="${pl.slot}" data-ticket="${pl.ticket}">绑定快捷键</button>` : ""}
            ${seatBtns}
          </div>
        </div>`;
    }).join("");

    $("shmPlayers").querySelectorAll("[data-act]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        try {
          await api("/api/live/action", {
            method: "POST",
            body: JSON.stringify({
              slot: Number(btn.dataset.slot),
              ticket: Number(btn.dataset.ticket),
              action: Number(btn.dataset.act),
            }),
          });
          toast("实时指令已发送");
          setTimeout(pollLive, 350);
        } catch (err) {
          toast(err.message, true);
        }
      });
    });
  }

  function renderTelemetry(t) {
    const lx = t.linux_compat || {};
    $("lxLogBadge").className = "pill " + (lx.has_log ? "ok" : "muted");
    $("lxLogBadge").textContent = lx.has_log ? "已记录" : "无日志";
    $("lxCompatGrid").innerHTML = [
      ["XCA 解压调用", String(lx.xca_calls || 0)],
      ["CpuSet EAT 补丁", (lx.cpuset_eat || []).join(", ") || "未触发/无需"],
      ["签名重定向 (WVT)", String(lx.wvt_redirects || 0)],
      ["-dataPath 透传", String(lx.datapath_injects || 0)],
    ].map(([k, v]) => `<div class="kv-item"><div class="kv-k">${k}</div><div class="kv-v">${esc(v)}</div></div>`).join("");

    $("t5LogBadge").className = "pill " + (t.has_log ? "ok" : "muted");
    $("t5LogBadge").textContent = t.has_log ? (t.version || "已记录") : "无日志";
    const hooks = t.hooks || {};
    $("hooksBadges").innerHTML = Object.keys(hooks).length
      ? Object.entries(hooks).map(([k, v]) => `<span class="pill ${v !== "0" ? "ok" : "muted"}">${esc(k)}=${esc(v)}</span>`).join("")
      : `<span class="muted-note">启动单人或独立服后显示 Hook 加载详情</span>`;

    const c = t.combat || {};
    $("combatStatsGrid").innerHTML = Object.keys(c).length
      ? [["玩家输出改写次数", c.outgoing], ["玩家承伤改写次数", c.incoming], ["人机互伤改写次数", c.bots], ["最近伤害缩放", c.last], ["最近血量变化", c.hp], ["瞄准调整次数", c.adjusted]]
          .map(([k, v]) => `<div class="kv-item"><div class="kv-k">${k}</div><div class="kv-v">${esc(v || "-")}</div></div>`).join("")
      : `<div class="muted-note">暂无伤害改写统计（100% 原版倍率下不计改写，如需统计原始命中请开启 observe_combat）</div>`;

    const si = t.sight || {};
    const cav = t.cavalry || {};
    $("sightCavalryGrid").innerHTML = (Object.keys(si).length || Object.keys(cav).length)
      ? [["烟雾云生成", si.clouds], ["烟雾阻断停火", si.smoke], ["霰弹延迟拦截", si.shotgun], ["骑兵集火峰值", cav.peak], ["骑兵集火拦截", cav.blocked], ["马身偏移/滞后", `${cav.lowered || 0} / ${cav.delayed || 0}`]]
          .map(([k, v]) => `<div class="kv-item"><div class="kv-k">${k}</div><div class="kv-v">${esc(v || "-")}</div></div>`).join("")
      : `<div class="muted-note">暂无视线/骑兵统计</div>`;

    const el = t.elites || {};
    const lines = [];
    if (el.player_ready) lines.push(`玩家精英兵部署掩码: ${el.player_ready}`);
    if (el.active || el.total) lines.push(`人机精英兵 活跃=${el.active || "-"} 累计=${el.total || "-"}`);
    if (el.recent?.length) lines.push(...el.recent);
    if (t.team_switches?.length) lines.push("--- 换边记录 ---", ...t.team_switches);
    $("eliteTeamLog").textContent = lines.length ? lines.join("\n") : "暂无精英兵或换边记录";
  }

  // ---- Runtime Numerical Tuning Tab (Phase 1) ----
  const TUNING_COMBAT_PAIRS = [
    ["伤害倍率", "damage_human", "damage_bot", 0.05, 50, 0.1],
    ["爆炸半径", "blast_radius_human", "blast_radius_bot", 0.1, 20, 0.1],
    ["爆炸伤害", "blast_damage_human", "blast_damage_bot", 0.05, 50, 0.1],
    ["爆炸冲量", "blast_impulse_human", "blast_impulse_bot", 0, 50, 0.1],
  ];
  const TUNING_EBX_SPECS = [
    ["rof_mult", "射速倍率", ">1 更快", 0.1, 20, 0.1],
    ["mag_mult", "弹匣容量倍率", ">1 更多", 0.1, 50, 0.1],
    ["reload_mult", "换弹时间倍率", "<1 更快", 0.1, 10, 0.1],
    ["overheat_mult", "过热热量倍率", "<1 更难过热", 0, 10, 0.1],
    ["recoil_mult", "后坐力倍率", "<1 更稳", 0, 10, 0.1],
    ["spread_mult", "散布倍率", "<1 更准", 0, 10, 0.1],
    ["speed_mult", "弹丸初速倍率", ">1 更快", 0.1, 10, 0.1],
    ["gravity_mult", "弹丸重力倍率", "0 无下坠", 0, 10, 0.1],
    ["drag_mult", "空气阻力倍率", "0 无减速", 0, 10, 0.1],
  ];
  const TUNING_ROOT_OBJS = [
    "WeaponFiringData",
    "FiringFunctionData",
    "GunSwayData",
    "BulletEntityData",
    "ExplosionEntityData",
    "SoldierWeaponData",
  ];
  const isNearOne = (v) => Math.abs(Number(v ?? 1) - 1) < 1e-4;

  function buildTuningCatalogIndex() {
    S.tuningNameMap = new Map();
    if (!S.catalog) return;
    const dl = $("tuningTargetDatalist");
    const opts = [`<option value="*">全部武器 (*)</option>`];
    const seen = new Set(["*"]);
    const addOpt = (id, label) => {
      if (!id) return;
      const low = id.toLowerCase();
      if (!S.tuningNameMap.has(low)) S.tuningNameMap.set(low, label);
      if (!seen.has(low)) {
        seen.add(low);
        opts.push(`<option value="${esc(id)}">${esc(label)}</option>`);
      }
    };
    for (const g of S.catalog.weapon_families || []) {
      for (const it of g.items || []) addOpt(it.id, `[家族] ${it.name}`);
    }
    for (const it of S.catalog.weapons || []) {
      addOpt(it.id, `${it.name} (${it.group})`);
    }
    for (const g of S.catalog.gadget_folders || []) {
      for (const it of g.items || []) addOpt(it.id, `[装备组] ${it.name}`);
    }
    for (const it of S.catalog.gadgets || []) {
      addOpt(it.id, `${it.name} (${it.group})`);
    }
    if (dl) dl.innerHTML = opts.join("");
  }

  function lookupTuningTargetLabel(target) {
    if (!target) return "";
    if (target === "*") return "全部武器";
    return S.tuningNameMap.get(target.toLowerCase()) || "";
  }

  function updateTuningSaveBtn() {
    const btn = $("btnTuningSave");
    if (!btn) return;
    btn.classList.toggle("tuning-dirty", S.tuningDirty);
    btn.textContent = S.tuningDirty ? "应用并热同步 *" : "应用并热同步";
  }

  function ensureTuningAutoEnabled() {
    if (S.tuningDraft && !S.tuningDraft.enabled) {
      S.tuningDraft.enabled = true;
      const cb = $("tuningEnabled");
      if (cb) cb.checked = true;
    }
  }

  function addOrFocusWeaponRule(target) {
    const clean = (target || "").trim();
    if (!clean) { toast("请先搜索选择或输入武器 ID", true); return; }
    const existingIdx = (S.tuningDraft.weapons || []).findIndex((w) => w.target.toLowerCase() === clean.toLowerCase());
    if (existingIdx >= 0) {
      const card = $("tuningWeaponsList").querySelector(`[data-tw-card="${existingIdx}"]`);
      if (card) {
        card.scrollIntoView({ behavior: "smooth", block: "center" });
        card.classList.add("flash");
        setTimeout(() => card.classList.remove("flash"), 1200);
      }
      toast(`已在列表中定位到 ${lookupTuningTargetLabel(clean) || clean}`);
      return;
    }
    ensureTuningAutoEnabled();
    S.tuningDraft.weapons.push({
      target: clean, apply_to: "both",
      dmg_h: 1, dmg_b: 1, br_h: 1, br_b: 1, bd_h: 1, bd_b: 1, bi_h: 1, bi_b: 1,
      rof: 1, mag: 1, reload: 1, overheat: 1, recoil: 1, spread: 1, speed: 1, grav: 1, drag: 1,
    });
    S.tuningDirty = true;
    renderTuningTab();
    const newIdx = S.tuningDraft.weapons.length - 1;
    const card = $("tuningWeaponsList").querySelector(`[data-tw-card="${newIdx}"]`);
    if (card) {
      card.scrollIntoView({ behavior: "smooth", block: "nearest" });
      card.classList.add("flash");
      setTimeout(() => card.classList.remove("flash"), 1200);
    }
    toast(`已添加「${lookupTuningTargetLabel(clean) || clean}」，修改倍率后点击「应用并热同步」生效`);
  }

  function renderTuningWeaponCatalog() {
    const grid = $("tuningWeaponGrid");
    const wrap = $("tuningWeaponCatalogWrap");
    const toggleBtn = $("btnToggleWeaponCatalog");
    if (!grid || !S.catalog) return;
    if (wrap) wrap.classList.toggle("hidden", !S.tuningCatalogOpen);
    if (toggleBtn) toggleBtn.textContent = S.tuningCatalogOpen ? "收起武器目录" : "展开武器目录";
    if (!S.tuningCatalogOpen) return;

    const q = ($("tuningWeaponSearch")?.value || "").trim().toLowerCase();
    const mode = $("tuningWeaponMode")?.value || "exact";
    const addedSet = new Set((S.tuningDraft?.weapons || []).map((w) => w.target.toLowerCase()));
    let html = "";

    if (mode === "family") {
      for (const g of S.catalog.weapon_families || []) {
        const items = (g.items || []).filter((it) => !q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || g.group.toLowerCase().includes(q));
        if (!items.length) continue;
        html += `<div class="cat-group-title">${esc(g.group)}（按整个枪系）</div>`;
        for (const it of items) {
          const isAdded = addedSet.has(it.id.toLowerCase());
          html += `<div class="cat-item${isAdded ? " added" : ""}" data-tune-pick="${esc(it.id)}">
            <div><div>${esc(it.name)}</div><div class="cat-sub">${esc(it.id)}</div></div>
            <span>${isAdded ? "已添加" : "+ 添加"}</span>
          </div>`;
        }
      }
    } else if (mode === "gadget") {
      for (const g of S.catalog.gadget_folders || []) {
        const items = (g.items || []).filter((it) => !q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || g.group.toLowerCase().includes(q));
        if (!items.length) continue;
        html += `<div class="cat-group-title">${esc(g.group)}（整类装备）</div>`;
        for (const it of items) {
          const isAdded = addedSet.has(it.id.toLowerCase());
          html += `<div class="cat-item${isAdded ? " added" : ""}" data-tune-pick="${esc(it.id)}">
            <div><div>${esc(it.name)}</div><div class="cat-sub">${esc(it.id)}</div></div>
            <span>${isAdded ? "已添加" : "+ 添加"}</span>
          </div>`;
        }
      }
      const gItems = (S.catalog.gadgets || []).filter(
        (it) => !q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || it.group.toLowerCase().includes(q) || (it.short || "").toLowerCase().includes(q)
      );
      let lastG = "";
      for (const it of gItems) {
        if (it.group !== lastG) {
          lastG = it.group;
          html += `<div class="cat-group-title">${esc(lastG)}（精确装备）</div>`;
        }
        const isAdded = addedSet.has(it.id.toLowerCase());
        html += `<div class="cat-item${isAdded ? " added" : ""}" data-tune-pick="${esc(it.id)}">
          <div><div>${esc(it.name)}</div><div class="cat-sub">${esc(it.id)}</div></div>
          <span>${isAdded ? "已添加" : "+ 添加"}</span>
        </div>`;
      }
    } else {
      const items = (S.catalog.weapons || []).filter(
        (it) => !q || it.name.toLowerCase().includes(q) || it.id.toLowerCase().includes(q) || it.group.toLowerCase().includes(q) || (it.short || "").toLowerCase().includes(q)
      );
      let lastG = "";
      for (const it of items) {
        if (it.group !== lastG) {
          lastG = it.group;
          html += `<div class="cat-group-title">${esc(lastG)}</div>`;
        }
        const isAdded = addedSet.has(it.id.toLowerCase());
        const fac = it.faction === "entente" ? "协约" : it.faction === "central" ? "同盟" : "";
        html += `<div class="cat-item${isAdded ? " added" : ""}" data-tune-pick="${esc(it.id)}">
          <div><div>${esc(it.name)} ${fac ? `<span class="cat-sub">[${fac}]</span>` : ""}</div><div class="cat-sub">${esc(it.id)}</div></div>
          <span>${isAdded ? "已添加" : "+ 添加"}</span>
        </div>`;
      }
    }

    grid.innerHTML = html || `<div class="muted-note">没有匹配的武器，可切换上方模式（精确变体 / 武器家族 / 装备手雷）或在右侧手填自定义 ID。</div>`;
    grid.querySelectorAll("[data-tune-pick]").forEach((el) => {
      el.addEventListener("click", () => addOrFocusWeaponRule(el.dataset.tunePick));
    });
  }

  function renderTuningLiveStatus(panel, telemetry) {
    const badge = $("tuningLiveBadge");
    const grid = $("tuningTelemetryGrid");
    if (!badge || !grid) return;
    const shmT = panel && panel.online && panel.tuning ? panel.tuning : null;
    const logT = telemetry && telemetry.tuning && Object.keys(telemetry.tuning).length ? telemetry.tuning : null;
    if (shmT) {
      badge.className = "pill " + (shmT.enabled ? "ok" : "muted");
      badge.textContent = shmT.enabled ? `独立服热改运行中 v${shmT.version}` : `独立服原版模式 v${shmT.version}`;
      grid.innerHTML = [
        ["同步通道", "bf1bot_panel.shm (双端)"],
        ["规则版本", `v${shmT.version}`],
        ["已发现武器数", String(shmT.weapons)],
        ["生效 EBX 字段", String(shmT.applied)],
        ["已备份原值槽位", String(shmT.snapshots)],
      ].map(([k, v]) => `<div class="kv-item"><div class="kv-k">${k}</div><div class="kv-v">${esc(v)}</div></div>`).join("");
    } else if (logT) {
      const en = logT.enabled === "1";
      badge.className = "pill " + (en ? "ok" : "muted");
      badge.textContent = en ? `已热生效 (${logT.side || "solo"} v${logT.ver || 0})` : `原版数值 (${logT.side || "solo"})`;
      grid.innerHTML = [
        ["运行侧", logT.side || "solo"],
        ["规则版本", `v${logT.ver || 0}`],
        ["已发现武器数", logT.weapons || "0"],
        ["生效 EBX 字段", logT.applied || "0"],
        ["已备份原值槽位", logT.snapshots || "0"],
        ["最近恢复原值数", logT.restored || "0"],
      ].map(([k, v]) => `<div class="kv-item"><div class="kv-k">${k}</div><div class="kv-v">${esc(v)}</div></div>`).join("");
    } else {
      badge.className = "pill muted";
      badge.textContent = "等待游戏启动";
      grid.innerHTML = `<div class="muted-note">启动单机 Solo 或独立服双开后，这里会实时显示已发现武器数、生效字段数以及自动备份的原值快照数。</div>`;
    }
  }

  function renderWeaponCombatFields(w, idx) {
    const mode = w.apply_to || "both";
    const mk = (k, lbl, min, max, step) => {
      const val = w[k] ?? 1;
      const mod = !isNearOne(val) ? " is-modified" : "";
      return `<label class="tuning-mini-field"><span>${lbl}</span><input class="${mod}" type="number" data-tw-idx="${idx}" data-tw-key="${k}" value="${val}" min="${min}" max="${max}" step="${step}"></label>`;
    };
    if (mode === "both") {
      return [
        mk("dmg_h", "伤害 (真人+人机)", 0.05, 50, 0.1),
        mk("br_h", "爆炸半径 (同步)", 0.1, 20, 0.1),
        mk("bd_h", "爆炸伤害 (同步)", 0.05, 50, 0.1),
        mk("bi_h", "爆炸冲量 (同步)", 0, 50, 0.1),
      ].join("");
    }
    if (mode === "human_only") {
      return [
        mk("dmg_h", "仅真人伤害", 0.05, 50, 0.1),
        mk("br_h", "仅真人爆炸半径", 0.1, 20, 0.1),
        mk("bd_h", "仅真人爆炸伤害", 0.05, 50, 0.1),
        mk("bi_h", "仅真人爆炸冲量", 0, 50, 0.1),
      ].join("");
    }
    if (mode === "bot_only") {
      return [
        mk("dmg_b", "仅人机伤害", 0.05, 50, 0.1),
        mk("br_b", "仅人机爆炸半径", 0.1, 20, 0.1),
        mk("bd_b", "仅人机爆炸伤害", 0.05, 50, 0.1),
        mk("bi_b", "仅人机爆炸冲量", 0, 50, 0.1),
      ].join("");
    }
    return [
      mk("dmg_h", "真人伤害", 0.05, 50, 0.1),
      mk("dmg_b", "人机伤害", 0.05, 50, 0.1),
      mk("br_h", "真人爆径", 0.1, 20, 0.1),
      mk("br_b", "人机爆径", 0.1, 20, 0.1),
      mk("bd_h", "真人爆伤", 0.05, 50, 0.1),
      mk("bd_b", "人机爆伤", 0.05, 50, 0.1),
      mk("bi_h", "真人冲量", 0, 50, 0.1),
      mk("bi_b", "人机冲量", 0, 50, 0.1),
    ].join("");
  }

  function renderTuningTab() {
    if (!S.tuningDraft) return;
    if (!S.tuningNameMap.size && S.catalog) buildTuningCatalogIndex();
    $("tuningEnabled").checked = !!S.tuningDraft.enabled;
    updateTuningSaveBtn();

    $("tuningGlobalCombatGrid").innerHTML = `
      <div class="tuning-combat-header"><span>项目</span><span>真人倍率</span><span>人机倍率</span></div>
      ${TUNING_COMBAT_PAIRS.map(([label, hk, bk, min, max, step]) => {
        const hv = S.tuningDraft.global[hk] ?? 1;
        const bv = S.tuningDraft.global[bk] ?? 1;
        return `
          <div class="tuning-combat-row" data-search="${esc((label + " " + hk + " " + bk).toLowerCase())}">
            <span>${esc(label)}</span>
            <input class="${!isNearOne(hv) ? "is-modified" : ""}" type="number" data-tuning-global="${hk}" value="${hv}" min="${min}" max="${max}" step="${step}">
            <input class="${!isNearOne(bv) ? "is-modified" : ""}" type="number" data-tuning-global="${bk}" value="${bv}" min="${min}" max="${max}" step="${step}">
          </div>`;
      }).join("")}`;

    $("tuningGlobalEbxGrid").innerHTML = TUNING_EBX_SPECS.map(([k, label, hint, min, max, step]) => {
      const v = S.tuningDraft.global[k] ?? 1;
      return `
        <div class="field" data-search="${esc((label + " " + k).toLowerCase())}">
          <div class="field-head"><span class="field-label">${esc(label)}</span><span class="cat-sub">${esc(hint)}</span></div>
          <input class="${!isNearOne(v) ? "is-modified" : ""}" type="number" data-tuning-global="${k}" value="${v}" min="${min}" max="${max}" step="${step}">
        </div>`;
    }).join("");

    document.querySelectorAll("[data-tuning-global]").forEach((el) => {
      el.addEventListener("input", () => {
        const val = Number(el.value);
        S.tuningDraft.global[el.dataset.tuningGlobal] = val;
        el.classList.toggle("is-modified", !isNearOne(val));
        if (!isNearOne(val)) ensureTuningAutoEnabled();
        S.tuningDirty = true;
        updateTuningSaveBtn();
      });
    });

    renderTuningWeaponCatalog();

    const wList = S.tuningDraft.weapons || [];
    const cntBadge = $("tuningWeaponRuleCount");
    if (cntBadge) {
      cntBadge.textContent = `已添加 ${wList.length} 条`;
      cntBadge.className = "pill " + (wList.length ? "info" : "muted");
    }

    $("tuningWeaponsList").innerHTML = wList.length
      ? wList.map((w, idx) => {
          const niceName = lookupTuningTargetLabel(w.target);
          return `
          <div class="tuning-item" data-tw-card="${idx}">
            <div class="tuning-item-head">
              <div class="tuning-item-title">
                <strong>${esc(niceName || w.target)}</strong>
                ${niceName ? `<code>${esc(w.target)}</code>` : ""}
                <select data-tw-idx="${idx}" data-tw-key="apply_to" class="compact-select">
                  <option value="both" ${w.apply_to === "both" ? "selected" : ""}>真人与人机同步</option>
                  <option value="human_only" ${w.apply_to === "human_only" ? "selected" : ""}>仅真人 (伤害/爆炸)</option>
                  <option value="bot_only" ${w.apply_to === "bot_only" ? "selected" : ""}>仅人机 (伤害/爆炸)</option>
                  <option value="split" ${w.apply_to === "split" ? "selected" : ""}>真人/人机分别设置</option>
                </select>
              </div>
              <div class="row-gap">
                <button class="btn sm ghost" data-tw-addfield="${idx}" title="为这把武器添加一条高级 TypeInfo 字段规则">＋自定义字段</button>
                <button class="btn sm ghost" data-tw-zero="${idx}" title="把这把武器的所有倍率重置为 1">归 1</button>
                <button class="btn sm danger" data-tw-del="${idx}">删除并还原</button>
              </div>
            </div>
            <div>
              <div class="tuning-sub-label">伤害与爆炸倍率（实时隔离）</div>
              <div class="tuning-mini-grid">${renderWeaponCombatFields(w, idx)}</div>
            </div>
            <div>
              <div class="tuning-sub-label">武器性能 EBX 倍率（自动备份原值）</div>
              <div class="tuning-mini-grid">
                ${[
                  ["rof", "射速 (>1快)", 0.1, 20, 0.1],
                  ["mag", "弹匣 (>1多)", 0.1, 50, 0.1],
                  ["reload", "换弹 (<1快)", 0.1, 10, 0.1],
                  ["overheat", "过热 (<1慢)", 0, 10, 0.1],
                  ["recoil", "后坐 (<1稳)", 0, 10, 0.1],
                  ["spread", "散布 (<1准)", 0, 10, 0.1],
                  ["speed", "初速 (>1快)", 0.1, 10, 0.1],
                  ["grav", "重力 (0无坠)", 0, 10, 0.1],
                  ["drag", "阻力 (0无减)", 0, 10, 0.1],
                ].map(([k, lbl, min, max, step]) => {
                  const val = w[k] ?? 1;
                  return `
                  <label class="tuning-mini-field">
                    <span>${lbl}</span>
                    <input class="${!isNearOne(val) ? "is-modified" : ""}" type="number" data-tw-idx="${idx}" data-tw-key="${k}" value="${val}" min="${min}" max="${max}" step="${step}">
                  </label>`;
                }).join("")}
              </div>
            </div>
          </div>`;
        }).join("")
      : `<div class="muted-note">尚未添加单武器规则。直接在上方搜索并点击任意武器即可添加，修改完数值后点右上角「应用并热同步」。</div>`;

    $("tuningWeaponsList").querySelectorAll("[data-tw-idx]").forEach((el) => {
      const handler = () => {
        const i = Number(el.dataset.twIdx);
        const k = el.dataset.twKey;
        const row = S.tuningDraft.weapons[i];
        if (!row) return;
        if (k === "apply_to") {
          row.apply_to = el.value;
          if (row.apply_to === "human_only") { row.dmg_b = 1; row.br_b = 1; row.bd_b = 1; row.bi_b = 1; }
          else if (row.apply_to === "bot_only") { row.dmg_h = 1; row.br_h = 1; row.bd_h = 1; row.bi_h = 1; }
          else if (row.apply_to === "both") { row.dmg_b = row.dmg_h; row.br_b = row.br_h; row.bd_b = row.bd_h; row.bi_b = row.bi_h; }
          S.tuningDirty = true;
          renderTuningTab();
          return;
        }
        const val = Number(el.value);
        row[k] = val;
        el.classList.toggle("is-modified", !isNearOne(val));
        if (row.apply_to === "both") {
          const pair = { dmg_h: "dmg_b", br_h: "br_b", bd_h: "bd_b", bi_h: "bi_b" }[k];
          if (pair) row[pair] = val;
        }
        if (!isNearOne(val)) ensureTuningAutoEnabled();
        S.tuningDirty = true;
        updateTuningSaveBtn();
      };
      el.addEventListener("change", handler);
      if (el.type === "number") el.addEventListener("input", handler);
    });
    $("tuningWeaponsList").querySelectorAll("[data-tw-zero]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const row = S.tuningDraft.weapons[Number(btn.dataset.twZero)];
        if (!row) return;
        for (const k of ["dmg_h", "dmg_b", "br_h", "br_b", "bd_h", "bd_b", "bi_h", "bi_b", "rof", "mag", "reload", "overheat", "recoil", "spread", "speed", "grav", "drag"]) row[k] = 1;
        S.tuningDirty = true;
        renderTuningTab();
      });
    });
    $("tuningWeaponsList").querySelectorAll("[data-tw-addfield]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const row = S.tuningDraft.weapons[Number(btn.dataset.twAddfield)];
        if (!row) return;
        ensureTuningAutoEnabled();
        S.tuningDraft.fields.push({ target: row.target, root_obj: "FiringFunctionData", path: "FireLogic.RateOfFire", op: "mul", value: 1.5 });
        S.tuningDirty = true;
        renderTuningTab();
        $("tuningFieldsList").scrollIntoView({ behavior: "smooth", block: "nearest" });
      });
    });
    $("tuningWeaponsList").querySelectorAll("[data-tw-del]").forEach((btn) => {
      btn.addEventListener("click", () => {
        S.tuningDraft.weapons.splice(Number(btn.dataset.twDel), 1);
        S.tuningDirty = true;
        renderTuningTab();
      });
    });

    const fList = S.tuningDraft.fields || [];
    $("tuningFieldsList").innerHTML = fList.length
      ? `<div class="tuning-field-header"><span>目标武器 (* 或 ID)</span><span>根对象</span><span>字段路径 (点号分隔)</span><span>运算</span><span>数值</span><span>操作</span></div>` +
        fList.map((f, idx) => `
          <div class="tuning-field-row">
            <input type="text" list="tuningTargetDatalist" data-tf-idx="${idx}" data-tf-key="target" value="${esc(f.target)}" placeholder="* 或 U_MP18_Factory">
            <select data-tf-idx="${idx}" data-tf-key="root_obj">
              ${TUNING_ROOT_OBJS.map((o) => `<option value="${o}" ${f.root_obj === o ? "selected" : ""}>${o}</option>`).join("")}
            </select>
            <input type="text" data-tf-idx="${idx}" data-tf-key="path" value="${esc(f.path)}" placeholder="如 FireLogic.RateOfFire">
            <select data-tf-idx="${idx}" data-tf-key="op">
              <option value="mul" ${f.op === "mul" ? "selected" : ""}>乘 (mul)</option>
              <option value="set" ${f.op === "set" ? "selected" : ""}>设 (set)</option>
            </select>
            <input type="number" step="any" data-tf-idx="${idx}" data-tf-key="value" value="${f.value}">
            <button class="btn sm danger" data-tf-del="${idx}">删</button>
          </div>`).join("")
      : `<div class="muted-note">暂无自定义 TypeInfo 字段规则。可点击上方快捷示例或「添加字段规则」。</div>`;

    $("tuningFieldsList").querySelectorAll("[data-tf-idx]").forEach((el) => {
      const handler = () => {
        const i = Number(el.dataset.tfIdx);
        const k = el.dataset.tfKey;
        if (!S.tuningDraft.fields[i]) return;
        S.tuningDraft.fields[i][k] = k === "value" ? Number(el.value) : el.value.trim();
        S.tuningDirty = true;
        updateTuningSaveBtn();
      };
      el.addEventListener("change", handler);
      if (el.tagName === "INPUT") el.addEventListener("input", handler);
    });
    $("tuningFieldsList").querySelectorAll("[data-tf-del]").forEach((btn) => {
      btn.addEventListener("click", () => {
        S.tuningDraft.fields.splice(Number(btn.dataset.tfDel), 1);
        S.tuningDirty = true;
        renderTuningTab();
      });
    });
  }

  async function refreshRawLogs() {
    try {
      const data = await api("/api/logs");
      const name = $("logFileSelect").value;
      $("rawLogPre").textContent = data.logs?.[name] || `(${name} 不存在或为空)`;
    } catch (err) {
      toast(err.message, true);
    }
  }

  // ---- Backups & Presets Tab ----
  function renderBackupsAndPresets() {
    const up = S.userPresets || [];
    $("userPresetsList").innerHTML = up.length
      ? up.map((p) => `
          <div class="preset-card">
            <div>
              <div class="preset-title">${esc(p.name)}</div>
              <div class="preset-desc">${esc(p.description || "个人预设")}</div>
            </div>
            <div class="row-gap">
              <button class="btn sm" data-load-user-preset="${esc(p.id)}">应用</button>
              <button class="btn sm danger" data-del-user-preset="${esc(p.id)}">删除</button>
            </div>
          </div>`).join("")
      : `<div class="muted-note">暂无自定义预设</div>`;

    $("userPresetsList").querySelectorAll("[data-load-user-preset]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const p = S.userPresets.find((x) => x.id === btn.dataset.loadUserPreset);
        if (!p) return;
        S.draft = deepClone(p.config);
        renderAllEditors();
        toast(`已加载个人预设「${p.name}」`);
      });
    });
    $("userPresetsList").querySelectorAll("[data-del-user-preset]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        try {
          const res = await api(`/api/presets/${encodeURIComponent(btn.dataset.delUserPreset)}`, { method: "DELETE" });
          S.userPresets = res.custom || [];
          renderBackupsAndPresets();
          toast("预设已删除");
        } catch (err) {
          toast(err.message, true);
        }
      });
    });

    const backups = S.state?.backups || [];
    $("backupsList").innerHTML = backups.length
      ? backups.map((b) => `
          <div class="backup-row">
            <div><strong>${esc(b.id)}</strong> <span class="muted-note">(${b.files.join(", ")})</span></div>
            <button class="btn sm" data-rollback="${esc(b.id)}">回滚此备份</button>
          </div>`).join("")
      : `<div class="muted-note">保存配置时会自动在此生成备份</div>`;

    $("backupsList").querySelectorAll("[data-rollback]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        try {
          const res = await api("/api/rollback", { method: "POST", body: JSON.stringify({ backup_id: btn.dataset.rollback }) });
          applyLoadedState(res.state);
          toast(`已回滚: ${res.restored.join(", ")}`);
        } catch (err) {
          toast(err.message, true);
        }
      });
    });
  }

  async function loadPreview() {
    try {
      const res = await api("/api/preview", {
        method: "POST",
        body: JSON.stringify({
          config: S.draft,
          proton_path: $("launchProtonPath").value,
          data_path: $("launchDataPath").value,
          server_ip: $("launchServerIp").value,
        }),
      });
      if (!res.diffs.length) {
        $("diffTableWrap").innerHTML = `<div class="muted-note">与磁盘上的 config.txt 无差异</div>`;
      } else {
        $("diffTableWrap").innerHTML = `
          <table class="diff-table">
            <thead><tr><th>配置项</th><th>节 / 键</th><th>原值</th><th>新值</th><th>生效方式</th></tr></thead>
            <tbody>${res.diffs.map((d) => `
              <tr>
                <td>${esc(d.label)}</td>
                <td><code>[${esc(d.section)}] ${esc(d.key)}</code></td>
                <td>${esc(d.old)}</td>
                <td><strong>${esc(d.new)}</strong></td>
                <td>${syncTag(d.sync)}</td>
              </tr>`).join("")}</tbody>
          </table>`;
      }
      $("configPreviewPre").textContent = res.config_txt || "";
    } catch (err) {
      toast(err.message, true);
    }
  }

  // ---- Orchestration ----
  function renderAllEditors() {
    renderMatchTab();
    renderCombatTab();
    renderRulesTab();
    renderTuningTab();
    renderBackupsAndPresets();
    updateSaveBar();
  }

  function applyLoadedState(state) {
    S.state = state;
    S.draft = deepClone(state.config);
    S.tuningDraft = deepClone(state.tuning || { enabled: false, global: {}, weapons: [], fields: [] });
    S.tuningDirty = false;
    S.namesDraft = [...(state.bot_names || [])];
    S.namesDirty = false;
    S.lastKnownMtime = state.config_mtime || 0;
    $("gameDirInput").value = state.game_dir || "";
    $("externalEditBanner").classList.add("hidden");
    renderAllEditors();
  }

  function switchTab(tabId) {
    document.querySelectorAll(".tab").forEach((t) => t.classList.toggle("active", t.dataset.tab === tabId));
    document.querySelectorAll(".tab-panel").forEach((p) => p.classList.toggle("active", p.dataset.panel === tabId));
    if (tabId === "telemetry") {
      pollLive();
      refreshRawLogs();
    } else if (tabId === "backups") {
      loadPreview();
    }
  }

  function bindGlobalEvents() {
    $("mainTabs").querySelectorAll(".tab").forEach((btn) => {
      btn.addEventListener("click", () => switchTab(btn.dataset.tab));
    });

    $("detectedDirs").addEventListener("change", (e) => {
      if (e.target.value) {
        $("gameDirInput").value = e.target.value;
        $("btnApplyDir").click();
      }
    });

    $("btnApplyDir").addEventListener("click", async () => {
      try {
        const st = await api("/api/game-dir", { method: "POST", body: JSON.stringify({ path: $("gameDirInput").value.trim() }) });
        applyLoadedState(st);
        pollLive();
        toast("已切换游戏目录");
      } catch (err) {
        toast(err.message, true);
      }
    });

    $("btnRefreshAll").addEventListener("click", async () => {
      try {
        const st = await api("/api/state");
        applyLoadedState(st);
        pollLive();
        toast("已重新读取磁盘配置");
      } catch (err) {
        toast(err.message, true);
      }
    });

    $("btnReloadExternal").addEventListener("click", () => $("btnRefreshAll").click());

    // Quick bot counts & rules
    document.querySelectorAll("[data-botcount]").forEach((btn) => {
      btn.addEventListener("click", () => {
        S.draft.match.Count = Number(btn.dataset.botcount);
        renderMatchTab();
        updateSaveBar();
      });
    });
    document.querySelectorAll("[data-quickrule]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const r = btn.dataset.quickrule;
        if (r === "no_aa") S.draft.offline.stationary_aa = 0;
        else if (r === "no_tripwire") setBanList([...getBanList("gadgets"), "TripWire"], "gadgets");
        else if (r === "no_mortar") {
          S.draft.switches.Mortars = false;
          setBanList([...getBanList("gadgets"), "Mortar"], "gadgets");
        } else if (r === "no_air") {
          S.draft.switches.Aircraft = false;
          S.draft.switches.AircraftCombat = false;
        } else if (r === "infantry") {
          for (const k of ["Vehicles", "VehicleDeploy", "VehicleDrive", "Aircraft", "AircraftCombat", "Cavalry", "Behemoths", "WaterTransport", "Mortars"])
            S.draft.switches[k] = false;
        }
        renderAllEditors();
        toast("已应用快捷规则，请保存生效");
      });
    });

    // Aim presets
    document.querySelectorAll("[data-aim]").forEach((btn) => {
      btn.addEventListener("click", () => {
        S.draft.match.AimErrorPercent = Number(btn.dataset.aim);
        S.draft.offline.AimErrorBoost = S.draft.match.AimErrorPercent > 100;
        renderAllEditors();
        toast(`瞄准误差已设为 ${btn.dataset.aim}%`);
      });
    });

    // Ban catalog events
    $("banTabWeapons").addEventListener("click", () => { S.banTab = "weapons"; renderBanCatalog(); });
    $("banTabGadgets").addEventListener("click", () => { S.banTab = "gadgets"; renderBanCatalog(); });
    $("catalogSearch").addEventListener("input", renderBanCatalog);
    $("catalogMode").addEventListener("change", renderBanCatalog);
    $("btnClearBans").addEventListener("click", () => setBanList([]));
    $("rawBanInput").addEventListener("change", (e) => {
      setBanList(e.target.value.replace(/，/g, ",").split(",").map((x) => x.trim()).filter(Boolean));
    });

    // Bot names
    $("botNamesArea").addEventListener("input", () => {
      S.namesDraft = $("botNamesArea").value.split("\n").map((s) => s.trim()).filter(Boolean);
      S.namesDirty = true;
      updateNamesStats();
      updateSaveBar();
    });
    $("btnLoadDefaultNames").addEventListener("click", async () => {
      const res = await api("/api/names/default");
      S.namesDraft = res.names || [];
      S.namesDirty = true;
      $("botNamesArea").value = S.namesDraft.join("\n");
      updateNamesStats();
      updateSaveBar();
      toast("已载入内置 64 个代号");
    });

    // Reset Ops & Perf presets
    $("btnResetOps").addEventListener("click", () => {
      for (const f of S.schema.operations_fields) S.draft.operations[f.key] = -1;
      renderRulesTab();
      updateSaveBar();
    });
    $("btnPerf64").addEventListener("click", () => {
      S.draft.offline.EngineProcessors = 0;
      renderRulesTab();
      updateSaveBar();
      toast("已设为 64 人推荐（引擎线程自动）");
    });
    $("btnPerf128").addEventListener("click", () => {
      S.draft.offline.EngineProcessors = 16;
      renderRulesTab();
      updateSaveBar();
      toast("已设为 128 人优化（引擎 16 线程，注意复制新版启动参数）");
    });

    // Launch input updates
    for (const id of ["launchProtonPath", "launchDataPath", "launchServerIp"]) {
      $(id).addEventListener("input", refreshLaunchCommands);
    }

    // Runtime Numerical Tuning controls
    $("tuningEnabled").addEventListener("change", (e) => {
      if (!S.tuningDraft) return;
      S.tuningDraft.enabled = e.target.checked;
      S.tuningDirty = true;
      updateTuningSaveBtn();
    });
    $("btnResetGlobalCombat").addEventListener("click", () => {
      if (!S.tuningDraft) return;
      for (const [, hk, bk] of TUNING_COMBAT_PAIRS) {
        S.tuningDraft.global[hk] = 1;
        S.tuningDraft.global[bk] = 1;
      }
      S.tuningDirty = true;
      renderTuningTab();
    });
    $("btnResetGlobalEbx").addEventListener("click", () => {
      if (!S.tuningDraft) return;
      for (const [k] of TUNING_EBX_SPECS) S.tuningDraft.global[k] = 1;
      S.tuningDirty = true;
      renderTuningTab();
    });
    $("btnToggleWeaponCatalog").addEventListener("click", () => {
      S.tuningCatalogOpen = !S.tuningCatalogOpen;
      renderTuningWeaponCatalog();
    });
    $("tuningWeaponSearch").addEventListener("input", () => {
      if (!S.tuningCatalogOpen) S.tuningCatalogOpen = true;
      renderTuningWeaponCatalog();
    });
    $("tuningWeaponMode").addEventListener("change", () => {
      if (!S.tuningCatalogOpen) S.tuningCatalogOpen = true;
      renderTuningWeaponCatalog();
    });
    $("btnAddWeaponRule").addEventListener("click", () => {
      const target = $("tuningWeaponCustom").value.trim();
      if (!target) { toast("请在左侧搜索点击武器，或在此输入武器 ID", true); return; }
      $("tuningWeaponCustom").value = "";
      addOrFocusWeaponRule(target);
    });
    $("tuningWeaponCustom").addEventListener("keydown", (e) => {
      if (e.key === "Enter") { e.preventDefault(); $("btnAddWeaponRule").click(); }
    });
    $("btnAddFieldRule").addEventListener("click", () => {
      ensureTuningAutoEnabled();
      S.tuningDraft.fields.push({ target: "*", root_obj: "FiringFunctionData", path: "FireLogic.RateOfFire", op: "mul", value: 1.5 });
      S.tuningDirty = true;
      renderTuningTab();
    });
    document.querySelectorAll("[data-field-sample]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const [target, root_obj, path, op, value] = btn.dataset.fieldSample.split(",");
        ensureTuningAutoEnabled();
        S.tuningDraft.fields.push({ target, root_obj, path, op, value: Number(value) });
        S.tuningDirty = true;
        renderTuningTab();
        toast("已添加示例规则，点击「应用并热同步」生效");
      });
    });
    $("btnTuningSave").addEventListener("click", async () => {
      try {
        const res = await api("/api/tuning/save", { method: "POST", body: JSON.stringify({ tuning: S.tuningDraft }) });
        S.state = res.state;
        S.tuningDraft = deepClone(res.tuning);
        S.tuningDirty = false;
        renderTuningTab();
        renderBackupsAndPresets();
        toast(res.tuning.enabled
          ? "数值热改已写入 bf1bot_tuning.cfg（双端 1 秒内热同步，删规则自动还原原值）"
          : "已保存（当前未勾选「启用数值热改」，游戏保持原版数值）");
      } catch (err) {
        toast(err.message, true);
      }
    });
    $("btnTuningReset").addEventListener("click", async () => {
      try {
        const res = await api("/api/tuning/reset", { method: "POST", body: "{}" });
        S.state = res.state;
        S.tuningDraft = deepClone(res.tuning);
        S.tuningDirty = false;
        renderTuningTab();
        renderBackupsAndPresets();
        toast("已清空规则并触发双端瞬间无损还原原版数值");
      } catch (err) {
        toast(err.message, true);
      }
    });

    // Logs & Preview & Presets
    $("logFileSelect").addEventListener("change", refreshRawLogs);
    $("btnRefreshLogs").addEventListener("click", refreshRawLogs);
    $("btnLoadPreview").addEventListener("click", loadPreview);
    $("btnSavePreset").addEventListener("click", async () => {
      try {
        const res = await api("/api/presets", {
          method: "POST",
          body: JSON.stringify({
            name: $("presetNameInput").value,
            description: $("presetDescInput").value,
            config: S.draft,
          }),
        });
        S.userPresets = res.custom || [];
        $("presetNameInput").value = "";
        $("presetDescInput").value = "";
        renderBackupsAndPresets();
        toast("自定义预设已保存");
      } catch (err) {
        toast(err.message, true);
      }
    });

    // Save bar
    $("btnDiscard").addEventListener("click", () => {
      applyLoadedState(S.state);
      toast("已放弃未保存更改");
    });
    $("btnPreviewQuick").addEventListener("click", () => switchTab("backups"));
    $("btnSave").addEventListener("click", async () => {
      try {
        const payload = {
          config: S.draft,
          sync_map_list: $("syncMapList").checked,
        };
        if (S.namesDirty) payload.bot_names = S.namesDraft;
        const res = await api("/api/save", { method: "POST", body: JSON.stringify(payload) });
        applyLoadedState(res.state);
        const s = res.summary || {};
        const notes = [];
        if (s.live) notes.push(`${s.live} 项已写入（游戏运行时将自动热加载）`);
        if (s.respawn) notes.push(`${s.respawn} 项将在下次复活/配装生效`);
        if (s.restart) notes.push(`${s.restart} 项需重启对局生效`);
        toast(`保存成功 (${res.written_files.join(", ")})` + (notes.length ? ` · ${notes.join("，")}` : ""));
      } catch (err) {
        toast(err.message, true);
      }
    });

    // Global Search across all tabs
    $("globalSearch").addEventListener("input", (e) => {
      const q = e.target.value.trim().toLowerCase();
      document.querySelectorAll("[data-search]").forEach((el) => {
        el.classList.remove("search-hit");
        if (!q) return;
        if (el.dataset.search.includes(q)) el.classList.add("search-hit");
      });
      if (q) {
        const first = document.querySelector(".search-hit");
        if (first) {
          const panel = first.closest(".tab-panel");
          if (panel && !panel.classList.contains("active")) switchTab(panel.dataset.panel);
          first.scrollIntoView({ behavior: "smooth", block: "center" });
        }
      }
    });
  }

  async function init() {
    bindGlobalEvents();
    try {
      const boot = await api("/api/bootstrap");
      S.schema = boot.schema;
      S.catalog = boot.catalog;
      S.userPresets = boot.user_presets || [];

      const sel = $("detectedDirs");
      for (const dir of boot.detected_dirs || []) {
        const opt = document.createElement("option");
        opt.value = dir;
        opt.textContent = dir;
        sel.appendChild(opt);
      }
      applyLoadedState(boot.state);
      pollLive();
      S.liveTimer = setInterval(pollLive, 2000);
    } catch (err) {
      toast("初始化失败: " + err.message, true);
    }
  }

  init();
})();
