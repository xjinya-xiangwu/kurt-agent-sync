# SIAH hook 接入模板(方式 1:hook 化写入口,D29)

把 SIAH 广播管线接进宿主 CLI 的生命周期 hook:session-start 拉取+未读提示,stop/session-end 兜底提交 outbox 草稿并同步。**hook 绝不读取 transcript/会话原文**;摘要是否加载进上下文仍由用户选择(注入面知情,红线见 broadcast/siah-hooks.ps1 头注)。

## 安装(通用)

1. 确认引擎已初始化:`powershell -NoProfile -ExecutionPolicy Bypass -File <Agent-sync>\broadcast\siah-sync-broadcast.ps1 -Action init`(已有 `~/.asp/sync/device.json` 则跳过)
2. 把对应模板中的 `__SIAH_SYNC_DIR__` 替换为 Agent-sync 仓库本机路径(默认 `$HOME\Agent-sync`),按下述方式合并进各端配置。

## Claude Code(`~/.claude/settings.json` 的 hooks 字段)

取 `claude-code-settings.hooks.json` 内容,合并进 settings.json 的 `hooks` 键(同事件已有人工 hook 时,把 `hooks` 数组元素追加,不要整段替换)。stdin 会自动传 cwd/session_id,脚本只哈希 session_id 用于排障,不打开 transcript。

## Codex(`~/.codex/hooks.json`)

取 `codex-siah.hooks.json` 的 `Stop`/`SessionStart` 两个条目,合并进现有 hooks.json(本仓库 install.ps1 只在文件不存在时整装,已存在需手动合并)。

## ZCode(ZCode cli 配置的 hooks.events)

取 `zcode-siah.hooks.json`,合并进 `hooks.events`(process 型,command+args 分离)。

## 验证

手动触发一次(模拟宿主调用):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File <Agent-sync>\broadcast\siah-hooks.ps1 -Event stop -Agent claude-code
# 期望 stderr 无 SYNC-E-*;~/.asp/sync/hooks.log 有事件记录;
# 首次运行会自动登记身份卡(write_broadcast+read_digest),identity list 可见
```

## 身份与撤销(方式 3)

- 首见 agent 自动登记(一次授权长期生效):`granted_by=auto`,scopes 仅广播两域
- 手动授予/查看/吊销:
  `... -Action identity -Mode list`
  `... -Action identity -Mode grant -Reader cursor -Scopes write_broadcast,read_digest`
  `... -Action identity -Mode revoke -Reader codex`(吊销后该 agent 的写/读全部拒绝,identities.json 随通道同步 → 全端生效)
