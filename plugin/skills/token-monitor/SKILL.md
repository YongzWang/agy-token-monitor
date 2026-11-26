---
name: token-monitor
description: 查看或配置 Antigravity 上下文 token 占用与 5 小时 / 每周额度监视器（支持侧边栏紧凑模式、macOS 菜单栏常驻、置顶迷你悬浮条）。用户问到 token 用量、上下文还剩多少、额度、5 小时限制、何时重置，或要开启/关闭菜单栏与悬浮条时使用。
---

# Token 监视器

提供两个工具（来自 `agy-token-monitor_monitor` 服务器）：

1. **`token_monitor`**：查看当前对话上下文占用与 5 小时 / 每周额度，并在侧边栏打开可视化面板。
   - 传入 `conversation_id` = 当前对话 ID（或留空自动选最近活跃对话）。
   - 上下文超过 85% 时提醒用户可用 `/compact` 压缩；5 小时额度偏低时告知重置时间并建议切换模型组。

2. **`token_monitor_configure`**：更新监视器配置并立即生效（支持部分字段更新）：
   - `panel.mode`: `"auto"`（窄屏自动紧凑）| `"compact"` | `"full"`
   - `refreshIntervalMs`: 刷新间隔毫秒（3000–300000）
   - `menubar`: `{ enabled, showContext, show5h, showWeekly }`（macOS 顶部菜单栏常驻）
   - `overlay`: `{ enabled, opacity, onlyWhenAntigravityActive }`（置顶迷你悬浮条）
