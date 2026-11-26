# One-line installer / uninstaller for Antigravity Token Monitor (Windows PowerShell).
# Remote install:
#   irm https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.ps1 | iex
# Local install / uninstall:
#   .\install.ps1
#   .\install.ps1 -Uninstall
param(
    [switch]$Uninstall,
    [string]$RepoSlug = "YongzWang/agy-token-monitor"
)

$ErrorActionPreference = "Stop"
$RepoUrl   = "https://github.com/$RepoSlug.git"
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

$TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("agy-tm-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $TempDir -Force | Out-Null

try {
    Stop-Hud

    if ((Test-Path ".\build.mjs") -and (Test-Path ".\package.json")) {
        Write-Host "📦 正在从本地源码安装依赖并构建..."
        npm install --no-audit --no-fund
        npm run build
    } else {
        $Asset   = "agy-token-monitor-win32-x64.zip"
        $ZipUrl  = "https://github.com/$RepoSlug/releases/latest/download/$Asset"
        $ZipPath = Join-Path $TempDir $Asset
        $Downloaded = $false

        try {
            Write-Host "⬇ 正在下载预编译包 ($Asset)..."
            Invoke-WebRequest -Uri $ZipUrl -OutFile $ZipPath -UseBasicParsing
            $Downloaded = $true
        } catch {
            Write-Host "ℹ 未找到预编译包，自动切换为源码构建..." -ForegroundColor Yellow
        }

        if ($Downloaded) {
            if (Test-Path $PluginDir) { Remove-Item $PluginDir -Recurse -Force }
            New-Item -ItemType Directory -Path $PluginDir -Force | Out-Null
            Expand-Archive -Path $ZipPath -DestinationPath $PluginDir -Force
            Write-Host "✨ 预编译包安装成功" -ForegroundColor Green
        } else {
            $RepoDir = Join-Path $TempDir "repo"
            git clone --depth 1 $RepoUrl $RepoDir
            Push-Location $RepoDir
            try {
                npm install --no-audit --no-fund
                npm run build
            } finally {
                Pop-Location
            }
        }
    }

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
    if (Test-Path $TempDir) {
        Remove-Item $TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
