# DSH 配置迁移包

DeepSeek Harness 的个人配置快照：省 token 调优 + 全局规则 + 使用手册。
新机器上装好 DSH 后，把本目录内容铺回 `%USERPROFILE%\.dsh` 即可，约 2 分钟。

---

## 一、本机改了什么

相对 DSH 出厂状态，只动了 5 处：

| # | 文件 | 改动 | 效果 |
|---|---|---|---|
| 1 | `profiles/desktop/cordis.patch.yml` | `spill-policy.maxInlineTokens` 12500 → **6000** | 单条工具输出内联上限降一半，超出部分落盘 |
| 2 | `profiles/desktop/cordis.patch.yml` | 新增预设 `efficient`（复制自 standard） | 压缩阈值 0.8→**0.3**、保留 0.16→**0.05**、裁剪 8192→**4000** 字符 |
| 3 | `profiles/desktop/cordis.patch.yml` | 默认预设 standard → **efficient** | 新会话自动用省 token 版本 |
| 4 | `profiles/desktop/cordis.patch.yml` | `group/never-stuck` 的 `maxTokens` 458752 → **64000** | 输出上限回归正常（网关实际上限 524288） |
| 5 | `AGENTS.md` | 重写为 4 组 12 条（精简原有 9 条，新增破坏性操作红线与验证证据） | 问/改/交付/省 token 四类纪律，可判定、无冲突 |

`standard` 预设原样保留，随时可在「设置 → 通用 → 智能体预设」切回。
`skills/dsh-doc/` 是 DSH 自带的 DSH 文档技能，拷到 `~/.dsh/skills/` 是为了让新预设仍能回答 DSH 自身的问题（原预设靠指向安装目录的相对路径，迁移后会失效）。

第 4 条位于 `- id: llm-pi-ai # magpie` 这个条目里，**归 magpie 管**：magpie 连着网关时会持续按自己的路由重写这一段（模型清单、`maxTokens`、`defaultMaxTokens`）。安装器因此不覆盖本机已有的 magpie 条目，包内那份只当新机器的兜底。

---

## 二、新机器迁移

**前提**：先装好 DSH Desktop，并至少启动一次（生成 `%USERPROFILE%\.dsh`）。

```powershell
# 1. 把整个 dsh-dotfiles 目录拷到新机器，例如 C:\Users\<你>\dsh-dotfiles
# 2. 双击 install.cmd（或在 PowerShell 里跑下面这条）
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

装之前想先看会动哪些文件：加 `-DryRun`（只打印计划，不写盘）。
无人值守：加 `-Force`（跳过确认；非交互宿主不加会直接退出 2，不会卡住）。

**密钥不随包迁移**（安全考虑）。新机器上二选一：

- 让 magpie 重新接入一次（推荐，它会自动写回 `settings.yaml` 和网关配置）；
- 或手动在 `%USERPROFILE%\.dsh\.env` 里写一行：`MAGPIE_GATEWAY_KEY=你的key`。

**验证**：
1. 重启后新建会话，看「设置 → 通用 → 智能体预设」是否显示并选中「高效编码（省 token）」。
2. 随便问一句，能正常回答即说明预设激活成功。
3. 会话用量面板里，首个请求的固定开销应明显低于切回 standard 时。

### 为什么以前不能直接执行

三个坑叠在一起，任一都能让「双击/直接跑」失败：

| 现象 | 原因 | 现在的处理 |
|---|---|---|
| 双击没反应，或打开记事本 | Windows 默认没把 `.ps1` 关联到「运行」 | 提供 `install.cmd`，双击即装 |
| 报「无法加载文件……禁止运行脚本」 | `RemoteSigned` 策略下，带「来自 Internet」标记的文件被拦 | `install.cmd` 用 `-ExecutionPolicy Bypass` 起进程，不看策略 |
| 报「字符串缺少终止符」「意外的标记」 | 脚本存成 UTF-8 **无 BOM**，Windows PowerShell 5.1 按 GBK 解码，中文字符把引号吃掉 | 存成 UTF-8 **带 BOM** + CRLF |

### 安装器做了什么

- 只动本包管理的 6 项（`AGENTS.md`、`docs/` 手册、`cordis.patch.yml`、`package.json`、`settings.yaml`、`skills/dsh-doc/`）；`.env`、`.credentials.yaml`、`sessions/` 一律不碰。
- `profiles/desktop/cordis.patch.yml` **按顶层条目合并**：带 `# magpie` 标记的条目（`llm-pi-ai`、`agent-default-model`、`web-search-deepseek`、MCP 那条）用本机现有的，其余条目（`spill-policy`、`preset-efficient`、默认预设等调优）用包里的；本机自加的条目原样保留。
- `profiles/desktop/package.json` **合并**：保留本机已装的插件（如 `dsh-caveman`、`dsh-rtk-bridge`），只补缺失项，输出仍是 2 空格 npm 格式。
- `settings.yaml` **按内部配置补齐**：逐键比对包内内容，缺哪个补哪个，本机已有的值（含 magpie 写的 `defaultMaxTokens`、模型清单）一律不动；文件不存在时整份写入。判据是「配置齐全」，不是「文件存在」。
- 每个文件覆盖前备份到 `%USERPROFILE%\.dsh\.install-backup\<时间戳>\`，并写 `manifest.json`；默认保留最近 5 批。
- 装完用 SHA256 逐个比对，任何不一致以退出码 1 结束；退出码：`0` 成功 / `1` 失败 / `2` 取消。
- 同内容文件跳过，重复执行不会重复备份。

### 为什么 cordis.patch.yml / settings.yaml 以前每次都被判为变更

因为这两项都有**外部写手**，装完立刻被改回自己的版本，下次安装自然又看到差异：

- **magpie** 在 `~/.cache/magpie/logs/app.log` 里明写 `wrote dsh's route again in C:\Users\<你>\.dsh\profiles\desktop\cordis.patch.yml`，并在 `~/.cache/magpie/dsh-rounds.json` 里存着每个 DSH 主目录的文件指纹（`files` / `models`）——指纹一变就重写自己的路由块。
- **settings.yaml** 是 DSH 旧版本留下的导入文件：DSH 启动时把它的段落导进 profile 配置，并把文件改名成 `settings.yaml.imported`；magpie 又会重新写一份。

现在按条目合并、`settings.yaml` 按内部键补齐：本机 magpie 条目与包内快照不同也不再触发整文件重写，缺的配置照样补上。

---

## 三、回滚

一条命令回到安装前：

```powershell
.\install.cmd -Rollback                 # 最近一次
.\install.cmd -Rollback -Stamp 20261212-124257   # 指定批次
.\install.cmd -Rollback -DryRun         # 只看会还原什么
```

`-Rollback` 会把备份覆盖回去，并删掉「安装前不存在」的新增文件（如 `skills/dsh-doc`）。

按影响面从小到大，也可以手工回：

1. **只想回预设**：设置 → 通用 → 智能体预设 → 选回 standard。
2. **只想回 AGENTS.md**：删掉文件里 `## 四、省 token` 那一节即可（其余是你原有的 9 条规则）。
3. **连 magpie 模型路由一起回**：`cordis.patch.yml` 的 `- id: llm-pi-ai` 段由 magpie 管，直接在 magpie 里重新接入/断开就会重写。

---

## 四、目录结构

```
dsh-dotfiles/
├─ README.md                    ← 本文件
├─ install.cmd                  ← 双击入口（Bypass 策略后调 install.ps1）
├─ install.ps1                  ← 安装/回滚主体（备份 + 校验）
├─ test-install.ps1             ← 回归测试：在 %TEMP% 造假 .dsh 跑安装/回滚
├─ AGENTS.md                    ← 全局规则（4 组 12 条）
├─ settings.yaml                ← 新机器兜底（本机已有则不动）
├─ profiles/desktop/
│  ├─ cordis.patch.yml          ← 核心：调优条目 + magpie 路由兜底
│  └─ package.json              ← bundle 基线（安装时与本机合并）
├─ skills/dsh-doc/              ← DSH 文档技能（43 个文件）
└─ docs/DSH省token手册.md        ← 使用习惯手册
```

改了安装器先跑一遍回归：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\test-install.ps1
```

它在 `%TEMP%` 造一个假 `.dsh`，覆盖安装、内容补齐、幂等、回滚、`-DryRun`、前置条件失败、`install.cmd` 入口 9 组断言，不碰真实配置。

---

## 五、注意

- **不要**把 `.credentials.yaml` / `.env` 提交到公开仓库。
- 本包**不含**第三方 bundle。`package.json` 只做合并，本机已有的插件不会被删；但插件本身要另外跑 `dsh plugin --profile desktop install` 才能装上。
- 调参方向：想更省 → 继续降 `thresholdRatio`（0.3 → 0.25）和 `maxInlineTokens`（6000 → 4000）；想少丢上下文 → 调高 `retainRatio`（0.05 → 0.08）。改完必须重启。
- `cordis.patch.yml` 里的 `!!js process.platform === 'win32'` 是平台判断，**不要删**，否则 Windows 上会挂载不存在的 bash 工具。
- 安装时 DSH 正在运行会有提示：`settings.yaml` 可能在 DSH 退出时被回写，装完重启一次最稳。
