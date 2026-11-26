# Antigravity Token Monitor (`agy-token-monitor`)

一个用于实时监控 **Google Antigravity** 对话上下文 Token 占用与模型额度（5 小时 / 每周限制）的内置插件，支持三种可配置的常驻展示形态。

> 纯本地只读：所有数据均来自本机 Antigravity Language Server，不联网、不上传任何对话内容、不修改 Antigravity 本体文件。

## 平台支持

| 功能模块 | macOS | Windows | Linux |
| :--- | :---: | :---: | :---: |
| Antigravity 内置面板（侧边栏紧凑 / 完整 / 全局页） | ✅ | ✅ | ✅ |
| 对话内查询与配置（`token_monitor` / `token_monitor_configure`） | ✅ | ✅ | ✅ |
| 系统菜单栏 / 托盘常驻 | ✅（Swift AppKit） | ✅（原生 .NET 托盘） | 暂不支持 |
| 置顶迷你悬浮条 | ✅（Swift AppKit） | ✅（原生 WinForms 置顶条） | 暂不支持 |

> Windows 版原生 HUD 使用系统自带的 `.NET Framework 4.x` (`csc.exe`) 编译，**无需安装 Visual Studio 或 .NET SDK**。

## 一键安装

环境要求：**Node.js >= 18**（优先直接下载 GitHub Releases 预编译包，无需 `git`、`npm install` 或本地编译器；若对应架构无预编译包会自动回退到临时目录源码构建并清理）。

### 方式一：让智能体一键安装（最省事）

直接把下面这句话发给 **Antigravity**（或其他支持终端工具的 AI 智能体），它会自动按你的系统运行一行安装脚本并刷新插件：

```text
请帮我安装 Antigravity Token Monitor 插件：根据当前系统运行一行安装命令（macOS/Linux 执行 curl -fsSL https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.sh | bash；Windows 执行 irm https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.ps1 | iex），完成后刷新 MCP 服务并确认插件已加载。
```

### 方式二：终端一行直装

#### macOS / Linux

```bash
curl -fsSL https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.sh | bash
```

卸载：
```bash
curl -fsSL https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.sh | bash -s -- --uninstall
```

#### Windows（PowerShell）

```powershell
irm https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.ps1 | iex
```

卸载：
```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.ps1))) -Uninstall
```

安装完成后会自动安装到 `~/.gemini/config/plugins/agy-token-monitor` 并启动常驻 HUD，**无需重启 Antigravity**。

## 功能特性

- **上下文窗口监控**
  - 实时显示当前活跃对话（或手动指定对话）的已用 / 上限 / 剩余 Token 及占用百分比。
  - 按来源拆分构成：系统提示词、内置工具、MCP 工具、技能、子代理、插件、规则、对话消息。
  - 统计单次与累计输入、缓存命中、输出 Token 及缓存命中率。
- **额度与重置时间监控**
  - 按模型组（Gemini / Claude & GPT 等）分别展示 **5 小时限制** 与 **每周限制** 的剩余百分比与具体重置时间点（如 `23:19 重置`、`12/3 18:19 重置`）。
- **三种可配置常驻形态**
  1. **右侧辅助面板紧凑常驻（`aux_pane`）**：内置于 Antigravity，支持 `自动（窄屏紧凑）` / `始终紧凑` / `始终完整` 三种布局，跟随宿主明暗主题。
  2. **系统菜单栏 / 托盘常驻**：macOS 在顶部菜单栏显示 `● Ctx 28% · 5h 65%`；Windows 在右下角托盘显示状态色圆点与悬停摘要，点击/右键展开完整详情。
  3. **置顶迷你悬浮条**：无边框置顶状态条，可自由拖动并记忆位置，支持自由勾选 `Ctx` / `5h (重置时间)` / `周额度`，支持透明度调节和“仅在 Antigravity 前台时显示”。

## 使用与配置

- **打开内置面板**：在 Antigravity 右侧辅助面板点击 `+` → **Token 监视器**（可拉窄常驻），或从左侧边栏全局入口打开。
- **界面配置**：点击面板右上角 `⚙` 图标，修改后点击“保存并生效”，配置会实时热同步到后台 HUD。
- **对话配置**：直接说“开启置顶悬浮条”、“只在前台显示悬浮条”、“刷新改成 5 秒”即可通过 `token_monitor_configure` 自动生效。
- **首次启用提示**：如果对话调用时提示工具未启用，在 Antigravity 的 **MCP Servers** 设置中开启 `agy-token-monitor_monitor` 即可。

### 配置文件参考

配置文件保存在 `~/.gemini/antigravity/plugin_data/agy-token-monitor/config.json`（Zod 校验 + 原子写入）：

```json
{
  "refreshIntervalMs": 10000,
  "panel": {
    "mode": "auto",
    "compactThresholdPx": 320
  },
  "menubar": {
    "enabled": true,
    "showContext": true,
    "show5h": true,
    "showWeekly": false
  },
  "overlay": {
    "enabled": false,
    "showContext": true,
    "show5h": true,
    "showWeekly": true,
    "opacity": 0.92,
    "onlyWhenAntigravityActive": false,
    "x": null,
    "y": null
  },
  "thresholds": {
    "contextWarn": 0.6,
    "contextDanger": 0.85,
    "quotaWarn": 0.5,
    "quotaDanger": 0.2
  }
}
```

## 项目结构

```text
agy-token-monitor/
├── install.sh                 # macOS / Linux 一键安装与卸载脚本
├── install.ps1                # Windows PowerShell 一键安装与卸载脚本
├── build.mjs                  # 跨平台统一构建脚本（JS/UI + macOS/Windows HUD）
├── package.json
├── src/
│   ├── server.mjs             # MCP Server（token_monitor / refresh / configure）
│   ├── lsdata.mjs             # 本机 Antigravity Language Server 只读 RPC 客户端
│   ├── config.mjs             # Zod 配置 Schema 与原子读写
│   ├── companion.mjs          # 桌面 HUD 进程生命周期管理（macOS & Windows）
│   ├── format.mjs             # 共享格式化与阈值分级工具函数
│   ├── app.js                 # MCP App 前端逻辑（完整/紧凑模式 + 设置面板）
│   └── app.css                # 主题自适应样式
├── macos/
│   └── TokenMonitorHUD.swift  # macOS 原生菜单栏 + 置顶毛玻璃悬浮条
├── windows/
│   └── TokenMonitorHUD.cs     # Windows 原生托盘 + 置顶圆角悬浮条（C# 5，零外部依赖）
├── plugin/
│   ├── plugin.json            # Antigravity 插件清单
│   ├── mcp_config.json        # 跨平台 MCP Server 启动配置
│   ├── assets/logo.svg        # 插件图标
│   ├── bin/hud.sh             # macOS HUD 启停管理脚本
│   └── skills/token-monitor/  # 内置 Agent Skill
└── test/
    └── unit.test.mjs          # 单元测试（node --test）
```

## 开发与测试

```bash
npm test          # 运行单元测试
npm run build     # 完整构建并安装到本地插件目录
npm run build:js  # 仅构建 JS 与面板 UI（跳过原生 HUD 编译）
```

## 工作原理与说明

本插件通过读取 `~/.gemini/antigravity/daemon/hub_*.json` 获取本机 Antigravity Language Server 的端口与 CSRF Token，以只读方式调用以下本地 RPC：
- `RetrieveUserQuotaSummary`（额度汇总与重置时间）
- `GetAllCascadeTrajectories`（对话列表）
- `GetCascadeTrajectoryGeneratorMetadata`（上下文占用与构成明细）

> 注意：上述本地 RPC 属于 Antigravity 内部接口，无公开稳定承诺。若后续 Antigravity 升级导致字段变更，可能需要相应更新 [src/lsdata.mjs](src/lsdata.mjs)、[macos/TokenMonitorHUD.swift](macos/TokenMonitorHUD.swift) 与 [windows/TokenMonitorHUD.cs](windows/TokenMonitorHUD.cs)。

## License

MIT
