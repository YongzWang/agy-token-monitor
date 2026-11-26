/**
 * Read-only client for the local Antigravity Language Server.
 * Retrieves quota buckets, conversation list, and per-conversation context token usage.
 */
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { formatPercent, formatTokens } from './format.mjs';

const APP_DIR =
  process.env.ANTIGRAVITY_APP_DATA_DIR || path.join(os.homedir(), '.gemini', 'antigravity');
const RPC_TIMEOUT_MS = 15_000;

/**
 * Resolve Language Server host:port and CSRF token.
 * Prefers environment variables; falls back to the newest daemon/hub_*.json.
 * @returns {{ address: string, csrf: string }}
 */
function resolveLanguageServer() {
  if (process.env.ANTIGRAVITY_LS_ADDRESS && process.env.ANTIGRAVITY_CSRF_TOKEN) {
    return {
      address: process.env.ANTIGRAVITY_LS_ADDRESS,
      csrf: process.env.ANTIGRAVITY_CSRF_TOKEN,
    };
  }

  const daemonDir = path.join(APP_DIR, 'daemon');
  if (!fs.existsSync(daemonDir)) {
    throw new Error('找不到 Antigravity language server（daemon 目录不存在）');
  }

  const candidates = fs
    .readdirSync(daemonDir)
    .filter((name) => /^hub_\d+\.json$/.test(name))
    .map((name) => {
      const fullPath = path.join(daemonDir, name);
      return { fullPath, mtimeMs: fs.statSync(fullPath).mtimeMs };
    })
    .sort((a, b) => b.mtimeMs - a.mtimeMs);

  for (const { fullPath } of candidates) {
    try {
      const meta = JSON.parse(fs.readFileSync(fullPath, 'utf8'));
      if (meta.httpPort && meta.csrfToken) {
        return { address: `localhost:${meta.httpPort}`, csrf: meta.csrfToken };
      }
    } catch {
      // Ignore unreadable or partially written daemon files and try the next candidate.
    }
  }

  throw new Error('找不到可用的 Antigravity language server（daemon/hub_*.json 无有效配置）');
}

/**
 * Invoke a JSON-over-HTTP RPC method on the local LanguageServerService.
 * @param {string} method
 * @param {Record<string, unknown>} [body]
 * @returns {Promise<any>}
 */
function callRpc(method, body = {}) {
  const { address, csrf } = resolveLanguageServer();
  const [host, portStr] = address.split(':');
  const payload = JSON.stringify(body);

  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        host,
        port: Number(portStr),
        method: 'POST',
        path: `/exa.language_server_pb.LanguageServerService/${method}`,
        headers: {
          'Content-Type': 'application/json',
          'Content-Length': Buffer.byteLength(payload),
          'x-codeium-csrf-token': csrf,
        },
        timeout: RPC_TIMEOUT_MS,
      },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          if (res.statusCode !== 200) {
            reject(new Error(`${method}: HTTP ${res.statusCode} ${text.slice(0, 200)}`));
            return;
          }
          try {
            resolve(JSON.parse(text));
          } catch (err) {
            reject(err);
          }
        });
      },
    );
    req.on('timeout', () => req.destroy(new Error(`${method}: 请求超时`)));
    req.on('error', reject);
    req.end(payload);
  });
}

const toNumber = (value) => (value == null ? 0 : Number(value) || 0);

/**
 * Parse raw RetrieveUserQuotaSummary response into normalized quota groups.
 * @param {any} raw
 */
export function parseQuotaResponse(raw) {
  const groups = (raw?.response?.groups || []).map((group) => ({
    name: group.displayName || 'Unknown Group',
    models: (group.description || '').replace(/^Models within this group:\s*/, ''),
    buckets: (group.buckets || []).map((bucket) => ({
      id: bucket.bucketId,
      window: bucket.window,
      label: bucket.displayName,
      remaining: bucket.remainingFraction ?? 1,
      resetTime: bucket.resetTime || null,
      description: bucket.description || '',
    })),
  }));
  return { groups };
}

/**
 * Parse raw GetCascadeTrajectoryGeneratorMetadata response into context usage metrics.
 * @param {string} cascadeId
 * @param {any} raw
 */
export function parseContextMetadata(cascadeId, raw) {
  const generators = raw?.generatorMetadata || [];
  let latestWindow = null;
  let model = null;
  const totals = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, calls: 0 };
  let last = null;

  for (const gen of generators) {
    const cm = gen?.chatModel;
    if (!cm) continue;

    const cw = cm.chatStartMetadata?.contextWindowMetadata;
    if (cw) latestWindow = cw;
    if (cm.modelDisplayName) model = cm.modelDisplayName;

    const usage = cm.usage;
    if (usage) {
      const input = toNumber(usage.inputTokens);
      const output = toNumber(usage.outputTokens);
      const cacheRead = toNumber(usage.cacheReadTokens);
      const cacheWrite = toNumber(usage.cacheWriteTokens ?? usage.cacheCreationTokens);
      totals.input += input;
      totals.output += output;
      totals.cacheRead += cacheRead;
      totals.cacheWrite += cacheWrite;
      totals.calls += 1;
      last = { input, output, cacheRead, cacheWrite };
    }
  }

  const max = toNumber(latestWindow?.maxContextTokens);
  const estimated = toNumber(latestWindow?.estimatedTokensUsed);
  const lastPrompt = last ? last.input + last.cacheRead + last.cacheWrite : 0;
  const used = Math.max(estimated, last ? lastPrompt + last.output : 0);

  const breakdown = (latestWindow?.tokenBreakdown?.groups || []).map((group) => ({
    name: group.name,
    tokens: toNumber(group.numTokens),
    type: group.type,
  }));

  return { cascadeId, model, max, used, estimated, lastPrompt, last, totals, breakdown };
}

async function fetchQuota() {
  return parseQuotaResponse(await callRpc('RetrieveUserQuotaSummary', {}));
}

async function fetchConversations(limit = 20) {
  const raw = await callRpc('GetAllCascadeTrajectories', {});
  return Object.entries(raw?.trajectorySummaries || {})
    .map(([id, summary]) => ({
      id,
      title: summary.annotations?.title || summary.summary || id.slice(0, 8),
      status: (summary.status || '').replace('CASCADE_RUN_STATUS_', ''),
      steps: summary.stepCount || 0,
      lastModified: summary.lastModifiedTime || '',
      type: summary.trajectoryType,
    }))
    .filter((item) => !item.type || item.type === 'CORTEX_TRAJECTORY_TYPE_CASCADE')
    .sort((a, b) => String(b.lastModified).localeCompare(String(a.lastModified)))
    .slice(0, limit);
}

async function fetchContext(cascadeId) {
  const raw = await callRpc('GetCascadeTrajectoryGeneratorMetadata', { cascadeId });
  return parseContextMetadata(cascadeId, raw);
}

/**
 * Fetch a full monitoring snapshot for the selected (or most recently active) conversation.
 * @param {string} [conversationId]
 */
export async function snapshot(conversationId) {
  const [quota, conversations] = await Promise.all([
    fetchQuota().catch((err) => ({ error: String(err.message || err), groups: [] })),
    fetchConversations().catch(() => []),
  ]);

  const targetId =
    conversationId ||
    conversations.find((c) => c.status === 'RUNNING')?.id ||
    conversations[0]?.id;

  let context = null;
  if (targetId) {
    context = await fetchContext(targetId).catch((err) => ({
      cascadeId: targetId,
      error: String(err.message || err),
    }));
    const conv = conversations.find((c) => c.id === targetId);
    if (conv) context.title = conv.title;
  }

  return {
    fetchedAt: new Date().toISOString(),
    quota,
    conversations,
    context,
  };
}

/**
 * Build a concise Chinese plain-text summary suitable for model tool output.
 * @param {Awaited<ReturnType<typeof snapshot>>} data
 * @returns {string}
 */
export function summarize(data) {
  const lines = [];
  const ctx = data.context;
  if (ctx && !ctx.error) {
    const ratio = ctx.max ? formatPercent(ctx.used / ctx.max) : '?';
    lines.push(
      `对话「${ctx.title || ctx.cascadeId}」上下文: ${formatTokens(ctx.used)} / ${formatTokens(ctx.max)} tokens (${ratio})，模型 ${ctx.model || '未知'}，累计 ${ctx.totals.calls} 次调用 · 输入 ${formatTokens(ctx.totals.input)} · 缓存读 ${formatTokens(ctx.totals.cacheRead)} · 输出 ${formatTokens(ctx.totals.output)}`,
    );
  } else if (ctx?.error) {
    lines.push(`上下文读取失败: ${ctx.error}`);
  }

  for (const group of data.quota?.groups || []) {
    const parts = group.buckets.map((bucket) => {
      const label = bucket.window === '5h' ? '5 小时' : bucket.window === 'weekly' ? '每周' : bucket.window;
      const resetNote = bucket.resetTime
        ? `（${new Date(bucket.resetTime).toLocaleString('zh-CN', { hour12: false })} 重置）`
        : '';
      return `${label} 剩余 ${formatPercent(bucket.remaining)}${resetNote}`;
    });
    lines.push(`${group.name}: ${parts.join('，')}`);
  }

  if (data.quota?.error) {
    lines.push(`额度读取失败: ${data.quota.error}`);
  }

  return lines.join('\n');
}
