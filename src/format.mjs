/**
 * Pure formatting and threshold evaluation helpers shared across server and UI.
 */

/**
 * Format a token count in human-readable form (e.g. 840000 -> "840.0k", 2410000 -> "2.41M").
 * @param {number | null | undefined} value
 * @returns {string}
 */
export function formatTokens(value) {
  if (value == null || Number.isNaN(value)) return '–';
  if (value >= 1e6) return `${(value / 1e6).toFixed(2)}M`;
  if (value >= 1e3) return `${(value / 1e3).toFixed(1)}k`;
  return String(Math.round(value));
}

/**
 * Format a ratio (0..1) as a percentage string.
 * @param {number} ratio
 * @returns {string}
 */
export function formatPercent(ratio) {
  const clamped = Math.max(0, Math.min(1, Number(ratio) || 0));
  const decimals = clamped > 0 && clamped < 0.1 ? 1 : 0;
  return `${(clamped * 100).toFixed(decimals)}%`;
}

/**
 * Format an ISO reset timestamp as a concise local wall-clock time string.
 * Today: "23:19 重置"; other dates: "11/27 00:20 重置".
 * @param {string | null | undefined} isoTime
 * @param {number} [nowMs]
 * @returns {string}
 */
export function formatResetTime(isoTime, nowMs = Date.now()) {
  if (!isoTime) return '未使用 · 满额';
  const target = new Date(isoTime);
  if (Number.isNaN(target.getTime())) return '未知';
  if (target.getTime() <= nowMs) return '即将重置';

  const now = new Date(nowMs);
  const sameDay =
    target.getFullYear() === now.getFullYear() &&
    target.getMonth() === now.getMonth() &&
    target.getDate() === now.getDate();

  const pad = (n) => String(n).padStart(2, '0');
  const hhmm = `${pad(target.getHours())}:${pad(target.getMinutes())}`;
  if (sameDay) return `${hhmm} 重置`;
  return `${target.getMonth() + 1}/${target.getDate()} ${hhmm} 重置`;
}

/**
 * Evaluate context usage severity ("ok" | "warn" | "bad").
 * Higher usage is worse.
 * @param {number} usedFraction
 * @param {{ contextWarn?: number, contextDanger?: number }} [thresholds]
 * @returns {'ok' | 'warn' | 'bad'}
 */
export function contextSeverity(usedFraction, thresholds = {}) {
  const warn = thresholds.contextWarn ?? 0.6;
  const danger = thresholds.contextDanger ?? 0.85;
  if (usedFraction >= danger) return 'bad';
  if (usedFraction >= warn) return 'warn';
  return 'ok';
}

/**
 * Evaluate quota remaining severity ("ok" | "warn" | "bad").
 * Lower remaining quota is worse.
 * @param {number} remainingFraction
 * @param {{ quotaWarn?: number, quotaDanger?: number }} [thresholds]
 * @returns {'ok' | 'warn' | 'bad'}
 */
export function quotaSeverity(remainingFraction, thresholds = {}) {
  const warn = thresholds.quotaWarn ?? 0.5;
  const danger = thresholds.quotaDanger ?? 0.2;
  if (remainingFraction <= danger) return 'bad';
  if (remainingFraction <= warn) return 'warn';
  return 'ok';
}

/**
 * Escape HTML special characters to prevent XSS when interpolating into markup.
 * @param {unknown} raw
 * @returns {string}
 */
export function escapeHtml(raw) {
  return String(raw ?? '').replace(/[&<>"]/g, (ch) => {
    switch (ch) {
      case '&': return '&amp;';
      case '<': return '&lt;';
      case '>': return '&gt;';
      case '"': return '&quot;';
      default: return ch;
    }
  });
}
