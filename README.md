# agy-menubar

轻量级、纯原生 macOS 菜单栏工具（Swift AppKit），用于实时监控 **Google Antigravity** 当前对话的上下文 Token 占用与模型额度（5 小时 / 每周限制）。

> **为什么独立于 Antigravity 插件体系？**
> 传统 MCP / 插件方式容易在 Antigravity 客户端更新重启后，因常驻子进程继承旧端口环境变量或插件刷新周期而失联。`agy-menubar` 完全脱离 Antigravity 插件与 MCP 体系，由 macOS `launchd` 独立托管，不占用 Agent 上下文，也不随客户端更新而失效。

## 核心特性

- **零插件侵入**：不修改 Antigravity 本体文件，不挂载任何 MCP Server 或 Skill。
- **更新后秒级自愈**：
  - 每次优先扫描 `~/.gemini/antigravity/daemon/hub_*.json` 并用 `kill(pid, 0)` 校验服务端存活性，不锁死旧随机端口或旧 CSRF Token。
  - 监听 `daemon/` 目录文件变更以及 `com.google.antigravity` 应用启停事件；客户端更新重启后自动清缓存并重连。
  - 客户端未运行时自动显示 `● AGY 离线`。
- **菜单栏原生交互**：
  - 状态栏实时展示 `● Ctx 14% · 5h 65%`（圆点颜色随阈值绿/橙/红分级）。
  - 下拉菜单展示当前活跃对话、上下文 Token 明细、模型与调用次数、各模型组 5 小时 / 每周额度及具体重置时间。
  - 菜单内直接勾选切换显示项（`Ctx` / `5h` / `Wk`）和刷新频率（`3s` / `5s` / `10s` / `30s`），支持 `⌘R` 立即刷新与 `⌘Q` 退出。
- **单文件、零第三方依赖**：纯 Swift + AppKit + Foundation，编译产物约 260 KB。

## 环境要求

- **macOS**（Darwin）
- **Xcode Command Line Tools**（提供 `swiftc` 编译器；若未安装可执行 `xcode-select --install`）

## 安装与使用

### 方式一：本地源码安装（推荐）

```bash
git clone https://github.com/YongzWang/agy-token-monitor.git
cd agy-token-monitor
make install
```

### 方式二：远程一键安装（推送到 GitHub 后可用）

```bash
curl -fsSL https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/scripts/install.sh | bash
```

安装脚本会自动完成以下操作：
1. 编译 `src/AgyMenuBar.swift` 到 `~/.local/bin/agy-menubar`
2. 渲染并写入 LaunchAgent 到 `~/Library/LaunchAgents/com.agy.menubar.plist`
3. 加载并启动服务（配置 `RunAtLoad=true`，仅异常退出时自动拉起；菜单中点击退出不会强行复活）

## 配置说明

运行配置保存在 `~/.config/agy-menubar/config.json`（也可通过菜单栏下拉项直接修改并自动持久化）：

```json
{
  "refreshIntervalSec": 10,
  "showContext": true,
  "show5h": true,
  "showWeekly": false,
  "contextWarn": 0.6,
  "contextDanger": 0.85,
  "quotaWarn": 0.5,
  "quotaDanger": 0.2
}
```

| 字段 | 说明 | 默认值 |
| :--- | :--- | :--- |
| `refreshIntervalSec` | 轮询刷新间隔（秒，范围 `3`–`300`） | `10` |
| `showContext` | 菜单栏是否显示上下文占用百分比（`Ctx`） | `true` |
| `show5h` | 菜单栏是否显示 5 小时剩余额度（`5h`） | `true` |
| `showWeekly` | 菜单栏是否显示每周剩余额度（`Wk`） | `false` |
| `contextWarn` / `contextDanger` | 上下文警告（橙）与危险（红）阈值 | `0.6` / `0.85` |
| `quotaWarn` / `quotaDanger` | 额度剩余警告（橙）与危险（红）阈值 | `0.5` / `0.2` |

## 常用管理命令

在仓库根目录执行：

```bash
make build      # 仅编译到 build/agy-menubar（不安装）
make install    # 编译并安装/更新 LaunchAgent 服务
make restart    # 重启后台菜单栏服务
make status     # 查看 launchd 与进程运行状态
make uninstall  # 彻底卸载服务、二进制与配置
make clean      # 清理 build/ 目录
```

## 项目结构

```text
agy-menubar/
├── .gitignore
├── LICENSE
├── Makefile
├── README.md
├── launchd/
│   └── com.agy.menubar.plist.template
├── scripts/
│   ├── install.sh
│   └── uninstall.sh
└── src/
    └── AgyMenuBar.swift
```

## 工作原理与说明

`agy-menubar` 通过读取 `~/.gemini/antigravity/daemon/hub_*.json` 获取本机 Antigravity Language Server 的端口与 `csrfToken`，以纯本地只读 HTTP POST 调用以下接口：

- `RetrieveUserQuotaSummary`（模型组 5 小时 / 每周额度与重置时间）
- `GetAllCascadeTrajectories`（活跃对话列表）
- `GetCascadeTrajectoryGeneratorMetadata`（当前对话上下文 Token 占用与模型调用统计）

> 注意：上述本地 RPC 属于 Antigravity 客户端内部接口，无官方跨版本兼容承诺。若未来客户端升级变更了接口路径或字段结构，只需更新 `src/AgyMenuBar.swift` 并重新执行 `make install` 即可。

## 卸载

```bash
make uninstall
# 或直接运行脚本（加上 --keep-config 可保留 config.json）：
./scripts/uninstall.sh
./scripts/uninstall.sh --keep-config
```

## License

[MIT](LICENSE)
