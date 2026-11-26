/**
 * Lifecycle manager for the native desktop HUD companion (Menu Bar/Tray + Floating Overlay).
 * Supports macOS (Swift AppKit binary) and Windows (built-in .NET C# binary).
 */
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

function isSupportedPlatform() {
  return process.platform === 'darwin' || process.platform === 'win32';
}

function resolveHudBinary(pluginRoot) {
  const filename = process.platform === 'win32' ? 'agy-token-hud.exe' : 'agy-token-hud';
  return path.join(pluginRoot, 'bin', filename);
}

/**
 * Read the PID file and verify whether the process is still alive.
 * @param {string} dataDir
 * @returns {number | null}
 */
export function getRunningHudPid(dataDir) {
  const pidPath = path.join(dataDir, 'hud.pid');
  try {
    const pid = Number(fs.readFileSync(pidPath, 'utf8').trim());
    if (!Number.isInteger(pid) || pid <= 0) return null;
    process.kill(pid, 0);
    return pid;
  } catch {
    return null;
  }
}

/**
 * Return current companion status for display in the UI.
 * @param {string} pluginRoot
 * @param {string} dataDir
 */
export function getHudStatus(pluginRoot, dataDir) {
  const supported = isSupportedPlatform();
  const binaryPath = resolveHudBinary(pluginRoot);
  const available = supported && fs.existsSync(binaryPath);
  const pid = available ? getRunningHudPid(dataDir) : null;
  return {
    supported,
    platform: process.platform,
    available,
    running: pid != null,
    pid,
  };
}

/**
 * Ensure the desktop HUD companion state matches the given config.
 * - If menubar/tray or overlay is enabled: start if not running, or signal reload.
 * - If both are disabled: stop if running.
 * @param {import('./config.mjs').MonitorConfig} config
 * @param {string} pluginRoot
 * @param {string} dataDir
 */
export function syncHudProcess(config, pluginRoot, dataDir) {
  if (!isSupportedPlatform()) {
    return getHudStatus(pluginRoot, dataDir);
  }

  const binaryPath = resolveHudBinary(pluginRoot);
  if (!fs.existsSync(binaryPath)) {
    return getHudStatus(pluginRoot, dataDir);
  }

  const shouldRun = Boolean(config.menubar?.enabled || config.overlay?.enabled);
  const pid = getRunningHudPid(dataDir);

  if (shouldRun) {
    if (pid != null) {
      if (process.platform === 'darwin') {
        try {
          process.kill(pid, 'SIGUSR1');
        } catch {
          // Ignore race if process exited right before signaling.
        }
      }
      // On Windows, FileSystemWatcher inside agy-token-hud.exe reloads config.json automatically.
      return { supported: true, platform: process.platform, available: true, running: true, pid };
    }

    fs.mkdirSync(dataDir, { recursive: true });
    const child = spawn(binaryPath, ['--data-dir', dataDir], {
      detached: true,
      stdio: 'ignore',
      windowsHide: true,
      env: {
        ...process.env,
        TOKEN_MONITOR_DATA_DIR: dataDir,
      },
    });
    child.unref();
    return {
      supported: true,
      platform: process.platform,
      available: true,
      running: true,
      pid: child.pid ?? null,
    };
  }

  if (pid != null) {
    try {
      process.kill(pid, 'SIGTERM');
    } catch {
      // Ignore if already exited.
    }
  }
  return { supported: true, platform: process.platform, available: true, running: false, pid: null };
}
