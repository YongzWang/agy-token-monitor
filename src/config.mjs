/**
 * Persistent, Zod-validated configuration management for agy-token-monitor.
 * Shared between the MCP server, the MCP App UI, and the native macOS HUD companion.
 */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { z } from 'zod';

export const ConfigSchema = z.object({
  refreshIntervalMs: z.number().int().min(3000).max(300000).default(10000),
  panel: z
    .object({
      mode: z.enum(['auto', 'compact', 'full']).default('auto'),
      compactThresholdPx: z.number().int().min(180).max(480).default(320),
    })
    .default(() => ({ mode: 'auto', compactThresholdPx: 320 })),
  menubar: z
    .object({
      enabled: z.boolean().default(true),
      showContext: z.boolean().default(true),
      show5h: z.boolean().default(true),
      showWeekly: z.boolean().default(false),
    })
    .default(() => ({
      enabled: true,
      showContext: true,
      show5h: true,
      showWeekly: false,
    })),
  overlay: z
    .object({
      enabled: z.boolean().default(false),
      showContext: z.boolean().default(true),
      show5h: z.boolean().default(true),
      showWeekly: z.boolean().default(true),
      opacity: z.number().min(0.4).max(1).default(0.92),
      onlyWhenAntigravityActive: z.boolean().default(false),
      x: z.number().nullable().default(null),
      y: z.number().nullable().default(null),
    })
    .default(() => ({
      enabled: false,
      showContext: true,
      show5h: true,
      showWeekly: true,
      opacity: 0.92,
      onlyWhenAntigravityActive: false,
      x: null,
      y: null,
    })),
  thresholds: z
    .object({
      contextWarn: z.number().min(0.1).max(0.95).default(0.6),
      contextDanger: z.number().min(0.2).max(0.99).default(0.85),
      quotaWarn: z.number().min(0.05).max(0.9).default(0.5),
      quotaDanger: z.number().min(0.01).max(0.8).default(0.2),
    })
    .default(() => ({
      contextWarn: 0.6,
      contextDanger: 0.85,
      quotaWarn: 0.5,
      quotaDanger: 0.2,
    })),
});

export const PartialConfigSchema = z.object({
  refreshIntervalMs: z.number().int().min(3000).max(300000).optional(),
  panel: z
    .object({
      mode: z.enum(['auto', 'compact', 'full']).optional(),
      compactThresholdPx: z.number().int().min(180).max(480).optional(),
    })
    .optional(),
  menubar: z
    .object({
      enabled: z.boolean().optional(),
      showContext: z.boolean().optional(),
      show5h: z.boolean().optional(),
      showWeekly: z.boolean().optional(),
    })
    .optional(),
  overlay: z
    .object({
      enabled: z.boolean().optional(),
      showContext: z.boolean().optional(),
      show5h: z.boolean().optional(),
      showWeekly: z.boolean().optional(),
      opacity: z.number().min(0.4).max(1).optional(),
      onlyWhenAntigravityActive: z.boolean().optional(),
      x: z.number().nullable().optional(),
      y: z.number().nullable().optional(),
    })
    .optional(),
  thresholds: z
    .object({
      contextWarn: z.number().min(0.1).max(0.95).optional(),
      contextDanger: z.number().min(0.2).max(0.99).optional(),
      quotaWarn: z.number().min(0.05).max(0.9).optional(),
      quotaDanger: z.number().min(0.01).max(0.8).optional(),
    })
    .optional(),
});

/** @typedef {z.infer<typeof ConfigSchema>} MonitorConfig */

/**
 * Resolve the persistent plugin data directory.
 * @param {string} [overrideDir]
 * @returns {string}
 */
export function resolveDataDir(overrideDir) {
  if (overrideDir) return overrideDir;
  if (process.env.TOKEN_MONITOR_DATA_DIR) return process.env.TOKEN_MONITOR_DATA_DIR;
  const appDir =
    process.env.ANTIGRAVITY_APP_DATA_DIR || path.join(os.homedir(), '.gemini', 'antigravity');
  return path.join(appDir, 'plugin_data', 'agy-token-monitor');
}

/**
 * Return the default configuration object.
 * @returns {MonitorConfig}
 */
export function defaultConfig() {
  return ConfigSchema.parse({});
}

/**
 * Deep-merge a validated partial patch onto a base config and re-validate.
 * @param {MonitorConfig} base
 * @param {unknown} patch
 * @returns {MonitorConfig}
 */
export function mergeConfig(base, patch) {
  const parsedPatch = PartialConfigSchema.parse(patch ?? {});
  return ConfigSchema.parse({
    refreshIntervalMs: parsedPatch.refreshIntervalMs ?? base.refreshIntervalMs,
    panel: { ...base.panel, ...(parsedPatch.panel ?? {}) },
    menubar: { ...base.menubar, ...(parsedPatch.menubar ?? {}) },
    overlay: { ...base.overlay, ...(parsedPatch.overlay ?? {}) },
    thresholds: { ...base.thresholds, ...(parsedPatch.thresholds ?? {}) },
  });
}

/**
 * Load config from disk, falling back to defaults if missing or malformed.
 * @param {string} [dataDir]
 * @returns {MonitorConfig}
 */
export function loadConfig(dataDir = resolveDataDir()) {
  const filePath = path.join(dataDir, 'config.json');
  try {
    const raw = JSON.parse(fs.readFileSync(filePath, 'utf8'));
    return ConfigSchema.parse(raw);
  } catch {
    return defaultConfig();
  }
}

/**
 * Atomically persist config to disk.
 * @param {MonitorConfig} config
 * @param {string} [dataDir]
 * @returns {MonitorConfig}
 */
export function saveConfig(config, dataDir = resolveDataDir()) {
  const validated = ConfigSchema.parse(config);
  fs.mkdirSync(dataDir, { recursive: true });
  const filePath = path.join(dataDir, 'config.json');
  const tmpPath = `${filePath}.tmp.${process.pid}`;
  fs.writeFileSync(tmpPath, JSON.stringify(validated, null, 2) + '\n', { mode: 0o600 });
  fs.renameSync(tmpPath, filePath);
  return validated;
}
