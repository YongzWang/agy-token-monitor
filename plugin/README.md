# Token 监视器（agy-token-monitor）

Antigravity 上下文 token 与 5 小时 / 每周额度监视器，支持三种可配置的常驻方式：

1. **右侧辅助面板紧凑常驻（`aux_pane`）**：支持 `自动（窄屏紧凑）` / `始终紧凑` / `始终完整` 三种布局，拉窄后贴在对话右侧不占空间。
2. **macOS 顶部菜单栏常驻**：在系统顶部菜单栏实时显示 `● Ctx 14% · 5h 40%`，可配置显示项，点开查看全部详情与倒计时。
3. **置顶迷你悬浮条**：可拖动的毛玻璃置顶状态条，自动记住位置，支持调节透明度和“仅在 Antigravity 前台显示”。

## 配置方式

- 在插件面板右上角点 **⚙** 图标直接配置，保存后立即生效。
- 或直接在对话里说，例如“开启置顶悬浮条”、“关闭菜单栏常驻”、“把刷新频率改成 5 秒”。
- 配置文件位置：`~/.gemini/antigravity/plugin_data/agy-token-monitor/config.json`。
- 也可手动控制 macOS 常驻进程：`~/.gemini/config/plugins/agy-token-monitor/bin/hud.sh {start|stop|restart|status}`。

## 开发与测试

```bash
npm run build   # 构建插件并编译 macOS 原生 HUD
npm test        # 运行单元测试
```
