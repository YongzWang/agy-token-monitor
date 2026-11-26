/**
 * Antigravity Token Monitor MCP App UI.
 * Supports:
 *   1. Full / Compact / Auto-responsive layouts for the docked aux_pane & global view.
 *   2. Live countdowns and configurable polling interval.
 *   3. Unified settings drawer for panel mode, macOS Menu Bar, and Floating HUD overlay.
 */
import {
  App,
  applyDocumentTheme,
  applyHostStyleVariables,
} from '@modelcontextprotocol/ext-apps';
import {
  contextSeverity,
  escapeHtml,
  formatPercent,
  formatResetTime,
  formatTokens,
  quotaSeverity,
} from './format.mjs';

const $ = (selector) => document.querySelector(selector);
const app = new App({ name: 'Token Monitor', version: '2.0.0' }, {});

const DEFAULT_CONFIG = {
  refreshIntervalMs: 10_000,
  panel: { mode: 'auto', compactThresholdPx: 320 },
  menubar: { enabled: true, showContext: true, show5h: true, showWeekly: false },
  overlay: {
    enabled: false,
    showContext: true,
    show5h: true,
    showWeekly: true,
    opacity: 0.92,
    onlyWhenAntigravityActive: false,
    x: null,
    y: null,
  },
  thresholds: { contextWarn: 0.6, contextDanger: 0.85, quotaWarn: 0.5, quotaDanger: 0.2 },
};

const SEGMENT_COLORS = {
  TOKEN_TYPE_SYSTEM_PROMPT: '#8b5cf6',
  TOKEN_TYPE_TOOLS: '#3b82f6',
  TOKEN_TYPE_MCP_TOOLS: '#06b6d4',
  TOKEN_TYPE_SKILLS: '#f59e0b',
  TOKEN_TYPE_SUBAGENTS: '#ec4899',
  TOKEN_TYPE_PLUGINS: '#14b8a6',
  TOKEN_TYPE_RULES: '#84cc16',
  TOKEN_TYPE_CHAT_MESSAGES: '#10b981',
  DELTA: '#94a3b8',
};

const SEGMENT_LABELS = {
  TOKEN_TYPE_SYSTEM_PROMPT: '系统提示词',
  TOKEN_TYPE_TOOLS: '内置工具',
  TOKEN_TYPE_MCP_TOOLS: 'MCP 工具',
  TOKEN_TYPE_SKILLS: '技能',
  TOKEN_TYPE_SUBAGENTS: '子代理',
  TOKEN_TYPE_PLUGINS: '插件',
  TOKEN_TYPE_RULES: '规则',
  TOKEN_TYPE_CHAT_MESSAGES: '对话消息',
  DELTA: '本轮新增',
};

const state = {
  data: null,
  config: structuredClone(DEFAULT_CONFIG),
  hud: null,
  selectedConversationId: '',
  settingsOpen: false,
  savingConfig: false,
  busy: false,
  lastError: '',
  viewportWidth: window.innerWidth || 400,
  pollTimer: null,
};

function isCompactView() {
  const mode = state.config.panel?.mode || 'auto';
  if (mode === 'compact') return true;
  if (mode === 'full') return false;
  return state.viewportWidth < (state.config.panel?.compactThresholdPx || 320);
}

function renderGaugeRing(fraction, levelClass) {
  const radius = 52;
  const circumference = 2 * Math.PI * radius;
  const clamped = Math.min(1, Math.max(0, fraction));
  return `<svg viewBox="0 0 120 120" class="ring ${levelClass}">
    <circle cx="60" cy="60" r="${radius}" class="track"/>
    <circle cx="60" cy="60" r="${radius}" class="val" stroke-dasharray="${circumference * clamped} ${circumference}" transform="rotate(-90 60 60)"/>
  </svg>`;
}

function renderConversationPicker(conversations) {
  const options = ['<option value="">跟随最新活跃对话</option>']
    .concat(
      conversations.map(
        (conv) =>
          `<option value="${escapeHtml(conv.id)}" ${conv.id === state.selectedConversationId ? 'selected' : ''}>${conv.status === 'RUNNING' ? '● ' : ''}${escapeHtml(conv.title)}</option>`,
      ),
    )
    .join('');
  return `<select id="conv" aria-label="选择对话">${options}</select>`;
}

function renderCompactContext(ctx, conversations) {
  if (!ctx) return `<section class="card compact"><h2>上下文</h2><p class="muted">暂无对话</p></section>`;
  if (ctx.error) return `<section class="card compact"><h2>上下文</h2><p class="err">${escapeHtml(ctx.error)}</p></section>`;

  const frac = ctx.max ? ctx.used / ctx.max : 0;
  const lv = contextSeverity(frac, state.config.thresholds);
  return `<section class="card compact">
    <div class="crow">
      <span class="label">上下文</span>
      <strong class="${lv}">${formatPercent(frac)}</strong>
    </div>
    <div class="bar"><i class="${lv}" style="width:${Math.min(100, frac * 100)}%"></i></div>
    <div class="crow muted small">
      <span>${formatTokens(ctx.used)} / ${formatTokens(ctx.max)}</span>
      <span>${escapeHtml((ctx.model || '').replace(/\s*\(.*?\)/, ''))}</span>
    </div>
    ${renderConversationPicker(conversations)}
  </section>`;
}

function renderFullContext(ctx, conversations) {
  const picker = renderConversationPicker(conversations);
  if (!ctx) return `<section class="card"><h2>上下文</h2>${picker}<p class="muted">暂无对话</p></section>`;
  if (ctx.error) return `<section class="card"><h2>上下文</h2>${picker}<p class="err">${escapeHtml(ctx.error)}</p></section>`;

  const frac = ctx.max ? ctx.used / ctx.max : 0;
  const lv = contextSeverity(frac, state.config.thresholds);
  const segments = (ctx.breakdown || []).map((item) => ({
    key: item.type,
    name: SEGMENT_LABELS[item.type] || item.name,
    tokens: item.tokens,
  }));
  const knownTotal = segments.reduce((acc, item) => acc + item.tokens, 0);
  if (ctx.used > knownTotal) {
    segments.push({ key: 'DELTA', name: SEGMENT_LABELS.DELTA, tokens: ctx.used - knownTotal });
  }
  const denom = ctx.max || ctx.used || 1;
  const stackBar = segments
    .filter((s) => s.tokens > 0)
    .map(
      (s) =>
        `<i style="width:${(s.tokens / denom) * 100}%;background:${SEGMENT_COLORS[s.key] || '#64748b'}" title="${escapeHtml(s.name)} ${formatTokens(s.tokens)}"></i>`,
    )
    .join('');

  const legend = segments
    .filter((s) => s.tokens > 0)
    .sort((a, b) => b.tokens - a.tokens)
    .map(
      (s) =>
        `<li><b style="background:${SEGMENT_COLORS[s.key] || '#64748b'}"></b>${escapeHtml(s.name)}<span>${formatTokens(s.tokens)}</span></li>`,
    )
    .join('');

  const totals = ctx.totals || {};
  const last = ctx.last || {};
  const cacheRate =
    totals.input + totals.cacheRead > 0
      ? formatPercent(totals.cacheRead / (totals.input + totals.cacheRead))
      : '–';

  return `<section class="card">
    <h2>上下文窗口 <small>${escapeHtml(ctx.model || '')}</small></h2>
    ${picker}
    <div class="ctx">
      <div class="gauge">
        ${renderGaugeRing(frac, lv)}
        <div class="gtext"><strong>${formatPercent(frac)}</strong><span>已用</span></div>
      </div>
      <div class="ctxnums">
        <div><label>已用</label><strong>${formatTokens(ctx.used)}</strong></div>
        <div><label>上限</label><strong>${formatTokens(ctx.max)}</strong></div>
        <div><label>剩余</label><strong class="${lv}">${formatTokens(Math.max(0, ctx.max - ctx.used))}</strong></div>
      </div>
    </div>
    <div class="stack">${stackBar}</div>
    <ul class="legend">${legend}</ul>
    <div class="grid4">
      <div><label>最近输入</label><strong>${formatTokens(last.input)}</strong></div>
      <div><label>缓存命中</label><strong>${formatTokens(last.cacheRead)}</strong></div>
      <div><label>最近输出</label><strong>${formatTokens(last.output)}</strong></div>
      <div><label>模型调用</label><strong>${totals.calls ?? 0}</strong></div>
    </div>
    <div class="grid4">
      <div><label>累计输入</label><strong>${formatTokens(totals.input)}</strong></div>
      <div><label>累计缓存</label><strong>${formatTokens(totals.cacheRead)}</strong></div>
      <div><label>累计输出</label><strong>${formatTokens(totals.output)}</strong></div>
      <div><label>缓存命中率</label><strong>${cacheRate}</strong></div>
    </div>
  </section>`;
}

function renderQuota(quota, compact) {
  if (quota?.error) {
    return `<section class="card ${compact ? 'compact' : ''}"><h2>额度</h2><p class="err">${escapeHtml(quota.error)}</p></section>`;
  }
  const order = { '5h': 0, weekly: 1 };
  return (quota?.groups || [])
    .map((group) => {
      const buckets = [...(group.buckets || [])].sort(
        (a, b) => (order[a.window] ?? 9) - (order[b.window] ?? 9),
      );
      const rows = buckets
        .map((bucket) => {
          const lv = quotaSeverity(bucket.remaining, state.config.thresholds);
          const label = bucket.window === '5h' ? '5 小时' : bucket.window === 'weekly' ? '每周' : bucket.label;
          return `<div class="bucket">
            <div class="brow"><span>${label}${compact ? '' : '限制'}</span><strong class="${lv}">剩 ${formatPercent(bucket.remaining)}</strong></div>
            <div class="bar"><i class="${lv}" style="width:${bucket.remaining * 100}%"></i></div>
            <div class="brow muted"><span>${formatResetTime(bucket.resetTime)}</span></div>
          </div>`;
        })
        .join('');
      const shortName = compact ? group.name.replace(/\s*models?/i, '') : group.name;
      return `<section class="card ${compact ? 'compact' : ''}">
        <h2>${escapeHtml(shortName)}</h2>
        ${compact ? '' : `<p class="models">${escapeHtml(group.models)}</p>`}
        ${rows}
      </section>`;
    })
    .join('');
}

function renderSettingsPanel() {
  if (!state.settingsOpen) return '';
  const cfg = state.config;
  const hud = state.hud;
  const hudBadge = !hud?.supported
    ? '<span class="badge muted">仅支持 macOS / Windows</span>'
    : !hud?.available
      ? '<span class="badge warn">未编译原生 HUD</span>'
      : hud.running
        ? `<span class="badge ok">运行中 · PID ${hud.pid}</span>`
        : '<span class="badge muted">未启动</span>';

  return `<section class="card settings">
    <div class="crow">
      <h2>常驻与显示设置</h2>
      ${hudBadge}
    </div>

    <div class="sgroup">
      <label class="srow">
        <span>1. 侧边栏布局</span>
        <select id="cfg-panel-mode">
          <option value="auto" ${cfg.panel.mode === 'auto' ? 'selected' : ''}>自动（窄屏紧凑）</option>
          <option value="compact" ${cfg.panel.mode === 'compact' ? 'selected' : ''}>始终紧凑</option>
          <option value="full" ${cfg.panel.mode === 'full' ? 'selected' : ''}>始终完整</option>
        </select>
      </label>
      <label class="srow">
        <span>自动刷新频率</span>
        <select id="cfg-refresh">
          <option value="5000" ${cfg.refreshIntervalMs === 5000 ? 'selected' : ''}>5 秒</option>
          <option value="10000" ${cfg.refreshIntervalMs === 10000 ? 'selected' : ''}>10 秒</option>
          <option value="30000" ${cfg.refreshIntervalMs === 30000 ? 'selected' : ''}>30 秒</option>
          <option value="60000" ${cfg.refreshIntervalMs === 60000 ? 'selected' : ''}>60 秒</option>
        </select>
      </label>
    </div>

    <div class="sgroup">
      <label class="srow check">
        <span>2. 系统菜单栏 / 托盘常驻</span>
        <input type="checkbox" id="cfg-menubar" ${cfg.menubar.enabled ? 'checked' : ''}/>
      </label>
      <div class="subopts ${cfg.menubar.enabled ? '' : 'dim'}">
        <label><input type="checkbox" id="cfg-mb-ctx" ${cfg.menubar.showContext ? 'checked' : ''}/> 上下文 %</label>
        <label><input type="checkbox" id="cfg-mb-5h" ${cfg.menubar.show5h ? 'checked' : ''}/> 5h 额度</label>
        <label><input type="checkbox" id="cfg-mb-wk" ${cfg.menubar.showWeekly ? 'checked' : ''}/> 每周额度</label>
      </div>
    </div>

    <div class="sgroup">
      <label class="srow check">
        <span>3. 置顶迷你悬浮条</span>
        <input type="checkbox" id="cfg-overlay" ${cfg.overlay.enabled ? 'checked' : ''}/>
      </label>
      <div class="subopts col ${cfg.overlay.enabled ? '' : 'dim'}">
        <div class="subopts" style="border:0;padding:0">
          <label><input type="checkbox" id="cfg-ov-ctx" ${cfg.overlay.showContext !== false ? 'checked' : ''}/> 上下文 %</label>
          <label><input type="checkbox" id="cfg-ov-5h" ${cfg.overlay.show5h !== false ? 'checked' : ''}/> 5h 额度</label>
          <label><input type="checkbox" id="cfg-ov-wk" ${cfg.overlay.showWeekly !== false ? 'checked' : ''}/> 每周额度</label>
        </div>
        <label class="srow check">
          <span>仅在 Antigravity 前台显示</span>
          <input type="checkbox" id="cfg-ov-active" ${cfg.overlay.onlyWhenAntigravityActive ? 'checked' : ''}/>
        </label>
        <label class="srow">
          <span>透明度 (${Math.round(cfg.overlay.opacity * 100)}%)</span>
          <input type="range" id="cfg-ov-opacity" min="0.5" max="1" step="0.02" value="${cfg.overlay.opacity}"/>
        </label>
      </div>
    </div>

    <div class="sactions">
      <button id="cfg-save" class="primary" ${state.savingConfig ? 'disabled' : ''}>${state.savingConfig ? '应用中…' : '保存并生效'}</button>
      <button id="cfg-close" class="ghost">收起</button>
    </div>
  </section>`;
}

function bindEvents() {
  const refreshBtn = $('#refresh');
  if (refreshBtn) refreshBtn.onclick = () => refresh();

  const modeBtn = $('#mode-toggle');
  if (modeBtn) {
    modeBtn.onclick = () => {
      const next = isCompactView() ? 'full' : 'compact';
      saveConfigPatch({ panel: { mode: next } });
    };
  }

  const settingsBtn = $('#settings-toggle');
  if (settingsBtn) {
    settingsBtn.onclick = () => {
      state.settingsOpen = !state.settingsOpen;
      render();
    };
  }

  const convSelect = $('#conv');
  if (convSelect) {
    convSelect.onchange = (event) => {
      state.selectedConversationId = event.target.value;
      refresh();
    };
  }

  const saveBtn = $('#cfg-save');
  if (saveBtn) {
    saveBtn.onclick = () => {
      const patch = {
        refreshIntervalMs: Number($('#cfg-refresh').value),
        panel: { mode: $('#cfg-panel-mode').value },
        menubar: {
          enabled: $('#cfg-menubar').checked,
          showContext: $('#cfg-mb-ctx').checked,
          show5h: $('#cfg-mb-5h').checked,
          showWeekly: $('#cfg-mb-wk').checked,
        },
        overlay: {
          enabled: $('#cfg-overlay').checked,
          showContext: $('#cfg-ov-ctx').checked,
          show5h: $('#cfg-ov-5h').checked,
          showWeekly: $('#cfg-ov-wk').checked,
          onlyWhenAntigravityActive: $('#cfg-ov-active').checked,
          opacity: Number($('#cfg-ov-opacity').value),
        },
      };
      saveConfigPatch(patch);
    };
  }

  const closeBtn = $('#cfg-close');
  if (closeBtn) {
    closeBtn.onclick = () => {
      state.settingsOpen = false;
      render();
    };
  }
}

function render() {
  const root = $('#root');
  if (!state.data) {
    root.innerHTML = state.lastError
      ? `<p class="err">${escapeHtml(state.lastError)}</p>`
      : '<p class="muted">加载中…</p>';
    return;
  }

  const compact = isCompactView();
  root.className = compact ? 'is-compact' : 'is-full';
  const updatedTime = new Date(state.data.fetchedAt).toLocaleTimeString('zh-CN', { hour12: false });

  root.innerHTML = `
    <header>
      <h1>${compact ? 'Token' : 'Token 监视器'}</h1>
      <div class="hdr">
        ${compact ? '' : `<span class="muted">${state.busy ? '刷新中…' : updatedTime}</span>`}
        <button id="mode-toggle" class="icon-btn" title="${compact ? '切换到完整视图' : '切换到紧凑视图'}">${compact ? '⤢' : '⤡'}</button>
        <button id="settings-toggle" class="icon-btn ${state.settingsOpen ? 'active' : ''}" title="常驻与显示设置">⚙</button>
        <button id="refresh" class="icon-btn" title="立即刷新">↻</button>
      </div>
    </header>
    ${state.lastError ? `<p class="err">${escapeHtml(state.lastError)}</p>` : ''}
    ${renderSettingsPanel()}
    ${
      compact
        ? renderCompactContext(state.data.context, state.data.conversations || [])
        : renderFullContext(state.data.context, state.data.conversations || [])
    }
    ${renderQuota(state.data.quota, compact)}
  `;

  bindEvents();
}

function schedulePolling() {
  if (state.pollTimer) clearInterval(state.pollTimer);
  const ms = Math.max(3000, state.config.refreshIntervalMs || 10_000);
  state.pollTimer = setInterval(refresh, ms);
}

function applyPayload(payload) {
  if (!payload) return;
  if (payload.config) {
    const prevMs = state.config.refreshIntervalMs;
    state.config = payload.config;
    if (prevMs !== state.config.refreshIntervalMs) schedulePolling();
  }
  if (payload.hud) state.hud = payload.hud;
  if (payload.fetchedAt) state.data = payload;
}

async function refresh() {
  if (state.busy || !app.getHostCapabilities()?.serverTools) return;
  state.busy = true;
  try {
    const result = await app.callServerTool({
      name: 'token_monitor_refresh',
      arguments: state.selectedConversationId
        ? { conversation_id: state.selectedConversationId }
        : {},
    });
    if (result.isError) {
      state.lastError = result.content?.[0]?.text || '刷新失败';
    } else {
      applyPayload(result.structuredContent);
      state.lastError = '';
    }
  } catch (err) {
    state.lastError = `刷新失败: ${err.message || err}`;
  } finally {
    state.busy = false;
    if (!document.querySelector('select:focus, input:focus')) render();
  }
}

async function saveConfigPatch(patch) {
  if (state.savingConfig || !app.getHostCapabilities()?.serverTools) return;
  state.savingConfig = true;
  render();
  try {
    const result = await app.callServerTool({
      name: 'token_monitor_configure',
      arguments: { config: patch },
    });
    if (result.isError) {
      state.lastError = result.content?.[0]?.text || '保存配置失败';
    } else {
      applyPayload(result.structuredContent);
      state.lastError = '';
    }
  } catch (err) {
    state.lastError = `保存配置失败: ${err.message || err}`;
  } finally {
    state.savingConfig = false;
    render();
  }
}

function applyHostContext(ctx) {
  if (ctx?.theme) applyDocumentTheme(ctx.theme);
  if (ctx?.styles?.variables) applyHostStyleVariables(ctx.styles.variables);
}

app.ontoolinput = ({ arguments: args }) => {
  if (args?.conversation_id) state.selectedConversationId = args.conversation_id;
};

app.ontoolresult = (result) => {
  if (result.structuredContent) {
    applyPayload(result.structuredContent);
    state.lastError = '';
  } else if (result.isError) {
    state.lastError = result.content?.[0]?.text || '读取失败';
  }
  render();
};

app.onhostcontextchanged = applyHostContext;

new ResizeObserver((entries) => {
  const width = entries[0]?.contentRect?.width;
  if (!width) return;
  const wasCompact = isCompactView();
  state.viewportWidth = width;
  if (wasCompact !== isCompactView() && state.data) render();
}).observe(document.documentElement);

render();
await app.connect();
applyHostContext(app.getHostContext());
schedulePolling();
if (!state.data) refresh();
