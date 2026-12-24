(() => {
  const S = {
    schema: null,
    catalog: null,
    state: null,
    draft: null,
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
    renderBackupsAndPresets();
    updateSaveBar();
  }

  function applyLoadedState(state) {
    S.state = state;
    S.draft = deepClone(state.config);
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
