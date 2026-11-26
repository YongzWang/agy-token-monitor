import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  defaultConfig,
  loadConfig,
  mergeConfig,
  saveConfig,
} from '../src/config.mjs';
import {
  contextSeverity,
  escapeHtml,
  formatPercent,
  formatResetTime,
  formatTokens,
  quotaSeverity,
} from '../src/format.mjs';
import { parseContextMetadata, parseQuotaResponse } from '../src/lsdata.mjs';

test('formatTokens formats small, thousands, and millions', () => {
  assert.equal(formatTokens(null), '–');
  assert.equal(formatTokens(502), '502');
  assert.equal(formatTokens(19737), '19.7k');
  assert.equal(formatTokens(2_410_000), '2.41M');
});

test('formatPercent clamps and formats decimals for <10%', () => {
  assert.equal(formatPercent(0), '0%');
  assert.equal(formatPercent(0.056), '5.6%');
  assert.equal(formatPercent(0.863), '86%');
  assert.equal(formatPercent(1.5), '100%');
});

test('formatResetTime handles empty, past, same-day, and future dates', () => {
  const now = new Date(2026, 10, 26, 12, 0, 0).getTime();
  assert.equal(formatResetTime(null, now), '未使用 · 满额');
  assert.equal(formatResetTime(new Date(2026, 10, 26, 11, 59, 0).toISOString(), now), '即将重置');
  assert.equal(formatResetTime(new Date(2026, 10, 26, 23, 19, 0).toISOString(), now), '23:19 重置');
  assert.equal(formatResetTime(new Date(2026, 10, 28, 8, 5, 0).toISOString(), now), '11/28 08:05 重置');
});

test('severity evaluators respect custom thresholds', () => {
  assert.equal(contextSeverity(0.3), 'ok');
  assert.equal(contextSeverity(0.65), 'warn');
  assert.equal(contextSeverity(0.9), 'bad');
  assert.equal(quotaSeverity(0.8), 'ok');
  assert.equal(quotaSeverity(0.4), 'warn');
  assert.equal(quotaSeverity(0.15), 'bad');
});

test('escapeHtml neutralizes HTML tags and quotes', () => {
  assert.equal(escapeHtml('<img src="x">&'), '&lt;img src=&quot;x&quot;&gt;&amp;');
});

test('config save/load/merge round-trip and validation', () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'agy-tm-test-'));
  try {
    const base = loadConfig(tmpDir);
    assert.deepEqual(base, defaultConfig());

    const merged = mergeConfig(base, {
      refreshIntervalMs: 5000,
      panel: { mode: 'compact' },
      overlay: { enabled: true, opacity: 0.85, onlyWhenAntigravityActive: true },
    });
    saveConfig(merged, tmpDir);

    const reloaded = loadConfig(tmpDir);
    assert.equal(reloaded.refreshIntervalMs, 5000);
    assert.equal(reloaded.panel.mode, 'compact');
    assert.equal(reloaded.overlay.enabled, true);
    assert.equal(reloaded.overlay.opacity, 0.85);
    assert.equal(reloaded.overlay.onlyWhenAntigravityActive, true);
    assert.equal(reloaded.menubar.enabled, true);

    assert.throws(() => mergeConfig(base, { refreshIntervalMs: 100 }));
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('parseQuotaResponse and parseContextMetadata normalize LS payloads', () => {
  const quota = parseQuotaResponse({
    response: {
      groups: [
        {
          displayName: 'Gemini Models',
          description: 'Models within this group: Gemini 4 Neon',
          buckets: [
            { bucketId: 'gemini-5h', window: '5h', displayName: '5h', remainingFraction: 0.8 },
          ],
        },
      ],
    },
  });
  assert.equal(quota.groups.length, 1);
  assert.equal(quota.groups[0].models, 'Gemini 4 Neon');
  assert.equal(quota.groups[0].buckets[0].remaining, 0.8);

  const ctx = parseContextMetadata('conv-1', {
    generatorMetadata: [
      {
        chatModel: {
          modelDisplayName: 'Gemini 4 Neon (Medium)',
          chatStartMetadata: {
            contextWindowMetadata: {
              estimatedTokensUsed: 50000,
              maxContextTokens: 840000,
              tokenBreakdown: {
                groups: [{ name: 'Skills', numTokens: 12000, type: 'TOKEN_TYPE_SKILLS' }],
              },
            },
          },
          usage: { inputTokens: '4000', outputTokens: '1000', cacheReadTokens: '48000' },
        },
      },
    ],
  });
  assert.equal(ctx.used, 53000);
  assert.equal(ctx.max, 840000);
  assert.equal(ctx.totals.calls, 1);
  assert.equal(ctx.breakdown[0].tokens, 12000);
});
