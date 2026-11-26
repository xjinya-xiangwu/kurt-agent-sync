# 小红书文案与运营助手（xiaohongshu-copywriter）

一个面向 WorkBuddy 生态的 **方法型 Skill（纯 Skill，无 MCP）**：把小红书内容创作与运营的"方法论 + 模板"封装成可复用技能，让 AI 一键产出可直接用的成果。

> 主体是最轻量的 **Skill 形态**（个人即可发布、无外部系统/鉴权），符合 WorkBuddy 官方推荐、也最容易过审。若后续要做"拉取真实后台数据/自动发布"，再叠加 **连接器（MCP Server）**。

## 一、这是什么

- **形态**：Skill（SKILL.md 核心，纯方法 + 模板，无网络/无内部服务）。
- **一句话**：写小红书笔记、做账号与内容运营诊断、辅助评论回复、分析热门内容 —— 一条龙。
- **触发方式**：用户在对话里说"写篇小红书""帮我想标题""分析下我账号""这条评论怎么回""最近什么内容火"，模型根据 frontmatter `description` 自动调用本 Skill。

## 二、能力（满足用户哪些需求 / 痛点）

| 能力 | 解决用户痛点 |
|---|---|
| **文案撰写** | 没选题、标题不吸引人、正文像说明书、不会用标签/封面 |
| **账号与内容运营分析** | 没定位、不知发什么、数据看不懂、不知道怎么涨粉 |
| **辅助评论回复** | 不会回评、负面/杠精怕出事、不会用评论区促互动 |
| **热门内容分析** | 不知什么内容火、不会追热点、追热点怕翻车、不会拆爆款 |

## 三、包结构

```
xiaohongshu-copywriter/
├── SKILL.md                      # 必选核心：frontmatter(触发词) + 操作指令
├── skill-meta.json               # 上架字段（名称/描述/分类/示例，供市场排序）
├── icon.svg                      # 图标（小红书红）
├── references/                   # 方法论（AI 工作时按需读取）
│   ├── copywriting.md            # 文案撰写方法论
│   ├── account-operation.md      # 账号与内容运营方法论
│   ├── comment-reply.md          # 评论回复方法论
│   └── trending-analysis.md      # 热门内容分析方法论
└── assets/                       # 模板（原样复用，保证输出一致）
    ├── note-template.md          # 小红书笔记模板
    ├── account-audit-template.md # 账号诊断报告模板
    ├── comment-reply-bank.md     # 评论回复话术库
    └── trending-template.md      # 热门内容分析模板
```

> 设计遵循 WorkBuddy 官方「三层资源」规范：SKILL.md 只做主流程编排（<500 行），方法论放 `references/`（按需读取），可复用成果放 `assets/`（原样填充）。

## 四、本地验证

把 `xiaohongshu-copywriter/` 拷贝到 `~/.workbuddy/skills/`，发送 `/reload-skills` 或重启客户端，即可在技能列表看到。测试话术：

- "帮我写一篇小红书种草笔记，推一款适合油皮的防晒"
- "我的号数据不好，做个运营诊断和优化方案"
- "这条评论怎么回？用户问怎么买、多少钱"
- "最近什么内容火？帮我分析热门内容并给几个可蹭的选题"

> 看不到新技能：优先检查 SKILL.md frontmatter 是否合法（只用 name/description/license/allowed-tools/metadata 五字段），目录名是否与 `name` 字段一致。

## 五、上架到 SkillHub（open.workbuddy.cn）

1. 登录开放平台 → **我的资产 → 创建 → Skill**；
2. 按 `skill-meta.json` 填：名称（display_name）、图标（icon.svg）、分类（内容营销）、介绍、示例；
3. **上传代码包**：把 `xiaohongshu-copywriter/` 打成 zip 上传（含 SKILL.md + references + assets）；
4. 提交审核（内容合规 + 安全扫描）；`allowed-tools` 已收窄为 `Read, Write, WebFetch`，并在说明中声明 WebFetch 用于热点/趋势联网核实，安全等级低、过审快；
5. 审核通过 → 上架 SkillHub（skillhub.cn / clawhub.ai），用户可安装。

## 六、安全与合规说明

- **只读 + 轻写**能力为主；`allowed-tools: Read, Write, WebFetch` 权限最小化。
- `WebFetch` 仅用于**热点/趋势联网核实**（主动声明外部请求，便于过审）。
- 本 Skill **不访问小红书后台**、不读取真实账号数据；账号分析需用户自行提供数据，无数据时如实说明，不编造。
- 内容合规：不使用违禁/夸大/绝对化表述，不鼓励刷量、虚假人设、恶意引流（见 SKILL.md「合规与边界」）。

## 七、进阶方向

- **叠加连接器（MCP）**：若要做"拉取真实后台数据/自动发布/定时"等，再加一个 MCP Server（连接器），管数据与动作，本 Skill 管内容与方法。
- **上线运营**：参考 `release/上架清单.md`，做好排序三要素（下载量/更新频率/评价）、多渠道分发与内容营销。
