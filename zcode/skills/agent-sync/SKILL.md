---
name: agent-sync
description: Agent-sync 一键同步。当用户说"同步环境 / asyn / 同步一下 / 推记忆 / 拉技能 / 换机器恢复环境"时使用：运行 ~/Agent-sync/go.ps1（push 收集+安全门+上推，再 pull+install 部署 memory/skills/全局指令/项目文档）。
---

# Agent-sync 一键同步

## 何时使用

- 用户说"同步环境 / asyn / 同步一下 / 推记忆 / 拉技能 / 换机器恢复环境 / 帮我一键初始化环境"（包括直接粘贴 README「第一次运行：自动路由」的 Agent Prompt）——都走本技能
- 机器状态不确定时（不知是否已同步/有无仓库）：先跑 `go.ps1 -ScanOnly` 看路由判定，再执行

统一入口（任何终端的 Bash 工具里执行，Windows 机器通用）：

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File "$USERPROFILE/Agent-sync/go.ps1"
```

等价方式：cmd / PowerShell 里直接运行 `asyn`（install 已部署到 `~\bin` 并加入用户 PATH，新开终端生效）。

## 动作语义

`asyn` 先进入 go.ps1 验证路由。以下是已绑定设备调用底层 sync 的语义，恢复动线不自动首次 push：

1. **push**：收集本机新增/更新的 memory、skills、workspace 文档回仓库 → 三道安全门（白名单收集 / 拒收路径 / 内容级密钥扫描）→ commit + rebase + push
2. **pull + install**：拉平远端（另一台机器推的内容）→ 部署 skills junction / 全局指令 / memory / workspace 到本机

关键输出：`pushed.`（本机内容已上推）、`nothing to push`（本机无新增）、`backlog pushed.`（补推了之前网络失败留下的欠账）、`[sync] deployed at <hash>`（部署完成）。

## 失败处理

- **exit 5**：密钥扫描或拒收路径命中（SYN-E-LINT-001）——按打码提示从源文件删除真实值后重跑；绝不把真实密钥写进同步区
- **exit 4**：同机并发锁（`.sync.lock`，10 分钟自动过期）
- `git pull --rebase 失败`：两台机器分叉，本地提交已保留，去 `$HOME/Agent-sync` 手工解决后重推

## 新机器 bootstrap

**通用首跑（推荐）**：任何状态的机器（不确定是新是旧、有没有仓库）直接跑路由器，它扫描环境自动选动线（已同步→更新；老用户新机器→clone；全新用户→引导建仓库）：

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File "$USERPROFILE/Agent-sync/go.ps1" -ScanOnly  # 先看判定
powershell -NoProfile -ExecutionPolicy Bypass -File "$USERPROFILE/Agent-sync/go.ps1"           # 执行
```

（go.ps1 从任意副本运行；唯一交互 = 首跑 gh 浏览器登录。）

**本机已有私有环境时的固定入口**：

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File "$USERPROFILE/Agent-sync/go.ps1"
```

本公开仓库是程序分发源，不是设备绑定环境。首次运行由 `go.ps1` 的 R1 路由在当前 GitHub 账号下创建隔离的私有 `<owner>/Agent-sync`；不要 clone 他人的私有环境。

## 边界（勿违反）

- `~/.zcode/skills`、`~/.codex/skills` 等是指向仓库的 junction/symlink——在里面做的任何改动都直接改仓库，不要放机器私有的内容
- 凭据（config.json / config.toml 里的 token）永远手动合并，不在同步范围（占位符模板除外）
- 白名单外改动（仓库代码/文档）不会被 sync 自动提交，需手动 commit 才发布

## v2 路由优先
用户请求 asyn/同步时统一调用 go.ps1（asyn 已指向它）。下载 checkout 不等于绑定设备。WAIT 不绕过；认证后重扫。新机默认恢复不首次 push；旧 skills 保存于本机，自动收编仍待审。credentials/MCP/L2-L4 不由部署完成推断。

## Task context (v1)
If the user asks to synchronize this task/conversation context, first follow agent-context to capture a reviewed work-only immutable packet, then run go.ps1. Ordinary asyn only transports existing packets; it does not read this chat. For continue/handoff use context.ps1 index/show and verify current source state before reader-specific LOADED/RESUMED receipts. Never write long-term memory just to capture a task.
