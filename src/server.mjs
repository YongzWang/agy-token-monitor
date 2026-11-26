/**
 * Antigravity Token Monitor MCP Server.
 * Provides live context window & quota snapshots, persistent configuration,
 * and lifecycle control for the native macOS Menu Bar + Floating HUD companion.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import {
  registerAppTool,
  registerAppResource,
  RESOURCE_MIME_TYPE,
} from '@modelcontextprotocol/ext-apps/server';
import { z } from 'zod';
import {
  loadConfig,
  mergeConfig,
  PartialConfigSchema,
  resolveDataDir,
  saveConfig,
} from './config.mjs';
import { getHudStatus, syncHudProcess } from './companion.mjs';
import { snapshot, summarize } from './lsdata.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PLUGIN_ROOT = path.resolve(HERE, '..');
const APP_URI = 'ui://token-monitor/app.html';

/**
 * Parse `--data-dir=...` CLI argument if provided by mcp_config.json.
 * @returns {string}
 */
function parseDataDirArg() {
  const prefix = '--data-dir=';
  for (let i = 2; i < process.argv.length; i += 1) {
    const arg = process.argv[i];
    if (arg.startsWith(prefix)) return arg.slice(prefix.length);
    if (arg === '--data-dir' && process.argv[i + 1]) return process.argv[i + 1];
  }
  return resolveDataDir();
}

const DATA_DIR = parseDataDirArg();
const appHtmlPath = () => process.env.TOKEN_MONITOR_APP_HTML || path.join(HERE, 'app.html');

const server = new McpServer({ name: 'token-monitor', version: '2.0.0' });

const monitorInputSchema = {
  conversation_id: z
    .string()
    .optional()
    .describe('要查看的对话 ID；留空则自动选择正在运行 / 最近活跃的对话'),
};

const configureInputSchema = {
  config: PartialConfigSchema.describe('要更新的配置项（支持部分字段更新）'),
};

async function buildPayload(conversationId) {
  const config = loadConfig(DATA_DIR);
  const data = await snapshot(conversationId);
  const hud = getHudStatus(PLUGIN_ROOT, DATA_DIR);
  return { ...data, config, hud };
}

async function handleSnapshot({ conversation_id } = {}) {
  try {
    const payload = await buildPayload(conversation_id);
    return {
      content: [{ type: 'text', text: summarize(payload) }],
      structuredContent: payload,
    };
  } catch (err) {
    return {
      isError: true,
      content: [{ type: 'text', text: `Token 监视器读取失败: ${err.message || err}` }],
    };
  }
}

async function handleConfigure({ config: patch } = {}) {
  try {
    const current = loadConfig(DATA_DIR);
    const updated = saveConfig(mergeConfig(current, patch), DATA_DIR);
    const hud = syncHudProcess(updated, PLUGIN_ROOT, DATA_DIR);
    const summary = [
      `配置已更新：面板模式=${updated.panel.mode}`,
      `刷新=${Math.round(updated.refreshIntervalMs / 1000)}s`,
      `菜单栏=${updated.menubar.enabled ? '开' : '关'}`,
      `置顶悬浮条=${updated.overlay.enabled ? '开' : '关'}`,
      hud.supported ? `HUD进程=${hud.running ? `运行中(PID ${hud.pid})` : '未运行'}` : '',
    ]
      .filter(Boolean)
      .join('，');
    return {
      content: [{ type: 'text', text: summary }],
      structuredContent: { config: updated, hud },
    };
  } catch (err) {
    return {
      isError: true,
      content: [{ type: 'text', text: `保存配置失败: ${err.message || err}` }],
    };
  }
}

registerAppTool(
  server,
  'token_monitor',
  {
    title: 'Token 监视器',
    description:
      '显示 Antigravity 当前对话的上下文 token 占用（已用 / 上限、构成明细、累计调用量）以及各模型组的 5 小时与每周额度剩余和重置时间。支持紧凑模式、macOS 菜单栏常驻与置顶悬浮条配置。',
    inputSchema: monitorInputSchema,
    _meta: {
      ui: { resourceUri: APP_URI },
      'com.google.antigravity/ui': {
        entrypoints: [
          { type: 'aux_pane', title: 'Token 监视器' },
          { type: 'global', title: 'Token 监视器' },
        ],
      },
    },
  },
  handleSnapshot,
);

registerAppTool(
  server,
  'token_monitor_refresh',
  {
    title: 'Token 监视器刷新',
    description: '供监视器界面定时刷新数据（仅界面可调用）。',
    inputSchema: monitorInputSchema,
    _meta: { ui: { resourceUri: APP_URI, visibility: ['app'] } },
  },
  handleSnapshot,
);

registerAppTool(
  server,
  'token_monitor_configure',
  {
    title: '配置 Token 监视器',
    description:
      '更新 Token 监视器配置：面板显示模式（auto/compact/full）、刷新间隔、macOS 菜单栏常驻开关与内容、置顶迷你悬浮条开关/透明度/前台跟随。',
    inputSchema: configureInputSchema,
    _meta: { ui: { resourceUri: APP_URI, visibility: ['model', 'app'] } },
  },
  handleConfigure,
);

registerAppResource(
  server,
  'Token 监视器界面',
  APP_URI,
  { mimeType: RESOURCE_MIME_TYPE, _meta: { ui: { prefersBorder: false } } },
  async () => ({
    contents: [
      {
        uri: APP_URI,
        mimeType: RESOURCE_MIME_TYPE,
        text: fs.readFileSync(appHtmlPath(), 'utf8'),
        _meta: { ui: { prefersBorder: false } },
      },
    ],
  }),
);

// Sync the native macOS HUD process with saved config on server startup.
try {
  const initialConfig = loadConfig(DATA_DIR);
  syncHudProcess(initialConfig, PLUGIN_ROOT, DATA_DIR);
} catch {
  // Never block MCP startup if companion launch fails.
}

await server.connect(new StdioServerTransport());
process.stdin.on('end', () => process.exit(0));
