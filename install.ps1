# One-command installer / uninstaller for Antigravity Token Monitor (Windows PowerShell).
# Usage:
#   .\install.ps1                # install from local checkout
#   .\install.ps1 -Uninstall     # stop HUD and remove installed plugin
param(
    [switch]$Uninstall,
    [string]$RepoUrl = ""
)

$ErrorActionPreference = "Stop"
$PluginDir = Join-Path $HOME ".gemini\config\plugins\agy-token-monitor"
$DataDir   = Join-Path $HOME ".gemini\antigravity\plugin_data\agy-token-monitor"
$PidFile   = Join-Path $DataDir "hud.pid"

function Stop-Hud {
    if (Test-Path $PidFile) {
        $pidText = (Get-Content $PidFile -ErrorAction SilentlyContinue | Out-String).Trim()
        if ($pidText -match '^\d+$') {
            Stop-Process -Id ([int]$pidText) -Force -ErrorAction SilentlyContinue
        }
        Remove-Item $PidFile -Force -ErrorAction SilentlyContinue
    }
}

if ($Uninstall) {
    Stop-Hud
    if (Test-Path $PluginDir) {
        Remove-Item $PluginDir -Recurse -Force
    }
    Write-Host "✅ 已卸载 agy-token-monitor（配置文件保留在 $DataDir）" -ForegroundColor Green
    exit 0
}

$nodeCmd = Get-Command node -ErrorAction SilentlyContinue
if (-not $nodeCmd) {
    Write-Error "❌ 未检测到 Node.js，请先安装 Node.js >= 18: https://nodejs.org"
    exit 1
}

$nodeMajor = [int](& node -p "process.versions.node.split('.')[0]")
if ($nodeMajor -lt 18) {
    Write-Error "❌ 当前 Node.js 版本为 v$nodeMajor，需要 >= 18"
    exit 1
}

$WorkDir = $null
$TempDir = $null

if ((Test-Path ".\build.mjs") -and (Test-Path ".\package.json")) {
    $WorkDir = (Get-Location).Path
} elseif (-not [string]::IsNullOrWhiteSpace($RepoUrl)) {
    $TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("agy-tm-" + [Guid]::NewGuid().ToString("N"))
    Write-Host "⬇ 正在克隆仓库 $RepoUrl ..."
    git clone --depth 1 $RepoUrl $TempDir
    $WorkDir = $TempDir
} else {
    Write-Error "❌ 请在项目根目录运行 .\install.ps1，或传入 -RepoUrl <git-url>"
    exit 1
}

try {
    Push-Location $WorkDir
    Write-Host "📦 正在安装依赖..."
    npm install --no-audit --no-fund
    Write-Host "🔨 正在构建插件与 Windows 原生托盘/悬浮条..."
    Stop-Hud
    npm run build

    $HudExe = Join-Path $PluginDir "bin\agy-token-hud.exe"
    if (Test-Path $HudExe) {
        New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
        Start-Process -FilePath $HudExe -ArgumentList "--data-dir", $DataDir -WindowStyle Hidden
        Write-Host "🚀 Windows 托盘与悬浮条 HUD 已启动" -ForegroundColor Cyan
    }

    Write-Host ""
    Write-Host "✅ 安装完成！插件已安装到: $PluginDir" -ForegroundColor Green
    Write-Host "👉 在 Antigravity 右侧面板点击「+」→「Token 监视器」即可打开（无需重启）。"
} finally {
    Pop-Location
    if ($TempDir -and (Test-Path $TempDir)) {
        Remove-Item $TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
