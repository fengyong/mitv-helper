# mitv-helper · 提交与推送指南

> 面向所有参与 mitv-helper 的同学，以及所有接手这个仓库的 AI agent。
> 目标：**看完能自己把改动安全地送上 GitHub**，
> 不再出现「push 被拒 / 超时 / 分不清该推哪个分支 / 推完 CI 红」这类来回折腾。
>
> 项目：MiTV 批量上传助手（Swift：Core / Engine / App / mitvctl）
> 最后核对：2026-12-06（身份与地址按本机实测重写；日常直接提交 `main`，不切分支）。

---

## 0. 必读：两条硬规则

> 这两条没有例外。**违反其中任何一条，这次提交 / 推送就不算数。**

### 规则一 · 提交标题必须以「工具名 / 模型名」开头

格式：

```
<工具名>/<模型名> <类型>(<作用域>): <一句话摘要>
```

- **工具名**：你实际用的那个 agent / CLI / IDE 插件
- **模型名**：完整模型标识
- **类型**：`feat` / `fix` / `docs` / `chore` / `refactor` / `test` / `perf` / `build`
- **作用域**：不明显时可省

本机在用的前缀（照抄，或写你自己的）：

| 前缀 | 工具 | 模型 |
|---|---|---|
| `mimocode/M31.1-flash` | MiniMax Code（mimocode） | MiniMax-M3.1-Flash |
| `zcode/GLM-5.4` | ZCode | GLM-5.4 |
| `zcode/GLM-5.3-Flash` | ZCode | GLM-5.3-Flash |
| `deepseek/DeepSeek-Flash` | DeepSeek | DeepSeek-Flash |
| `hy4/HY4-Flash` | HY4 | HY4-Flash |
| `qoder/<你在用的模型>` | Qoder | 按实际填 |

真实例子：

```
mimocode/M31.1-flash feat: 上传目标目录合并后队列状态机调整
zcode/GLM-5.4 fix: 启动连不上电视时自动重连，队列等待而不是判失败
deepseek/DeepSeek-Flash test: 补一轮契约用例
```

要点：

- 前缀必须在**标题行开头**。不能写成 `fix(ui): mimocode/M31.1-flash ...`（前缀跑到类型后面就失去意义了）。
- **换了工具或模型就换前缀。** 出问题时按前缀一筛，就能把「同一工具 / 同一模型引入的一批提交」全捞出来定位。
- 只有标题行受约束。正文（`git commit -m "标题" -m "正文"`）正常写，正文讲**为什么**，别复述 diff。
- 2026-11-22 之前的历史提交多数没带前缀，那是历史；新提交一律带上。

### 规则二 · 推送一律用 `fengyong` 账号，走 SSH

```bash
ssh -T git@github-fengyong                                      # 必须回 Hi fengyong!
git push git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/main
```

本机现状（2026-12-07 实测）：

 - **默认 SSH 身份对本仓库没有写权限**。必须走 `github-fengyong` 别名。
- `fengyong` 用独立密钥 `~/.ssh/id_ed25519_fengyong` + `~/.ssh/config` 里的 Host 别名 `github-fengyong`，与默认身份隔离。
- 写权限挂在 `fengyong` 账号上。`git push --dry-run git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/main` 回 `Everything up-to-date`，就说明可推。
- 本机 `~/.gitconfig` 有一条 `url.git@github.com:.insteadof = https://github.com/` 全局改写，所以 https 地址也会落到默认身份；已另加一条更长的 `url.git@github-fengyong:.insteadof = https://github.com/fengyong/`，让 `fengyong` 命名空间的 https clone 走别名。
- git 操作一律走 SSH：HTTPS 到 `github.com` 在这条网络下时通时不通（连接超时），SSH 稳定。

> **旧命令不要再抄。** 2026-12-06 版指南写的是「默认身份是 `fengyong`，直接用 `git@github.com:` 地址」，
> 那是另一台机器的状态。在本机上那样推会得到
>  `ERROR: Permission to fengyong/mitv-helper.git denied`。
> 规则没变（必须以 `fengyong` 身份推），命令以本节为准。
> 在一台默认身份**就是** `fengyong` 的机器上，才可以直接用 `git@github.com:fengyong/mitv-helper.git`。

### 两条规则合起来的完整命令

```bash
git add <显式文件路径>                             # 别用 git add -A，会误吞别人在制品
git -c user.name=fengyong -c user.email=fengyong@ustc.edu commit \
    -m "zcode/GLM-5.4 fix: 一句话说清做了什么" -m "为什么这么改"      # 身份见 §2.6
git push git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/main
```

---

## 1. 分支模型：日常直接提交到 `main`

维护者决定（2026-12-06）：**这个仓库只有 `main` 一条线**。日常改动不切分支、不开 PR，
验证全绿后直接提交并推送到 `main`。

- **提交之前 `make test` 和 `make typecheck` 必须全绿。** 没有 PR 审阅和 CI 兜底，
  主线上的每一个提交都得自己验证过。
- 推送到 `main` 只能是快进（`git push … HEAD:refs/heads/main`）。被拒（non-fast-forward）就先拉取、rebase，再推。
- 确有需要（多人并行、需要单独审阅的大改动）才切短分支：从 `main` 切，
  合入后立即删除远端和本地的分支，不要留在仓库里。
- 不要跨分支 merge。需要别人的改动时用 `rebase`，不要 `git merge <别的分支>`——
  历史上出过把无关分支 merge 进 feature 分支、导致 PR 里混进上百个无关提交的事故。

清理遗留的过期分支之前，先核对它没有独有提交：

```bash
git fetch --prune git@github-fengyong:fengyong/mitv-helper.git "+refs/heads/*:refs/remotes/origin/*"
gh api repos/fengyong/mitv-helper/branches --jq '.[].name'        # 远端现在有哪些分支
git rev-list --left-right --count main...origin/<分支>              # 左 = main 独有，右 = 该分支独有
git merge-base --is-ancestor origin/<分支> main && echo "已完全包含，可删"
gh api -X DELETE repos/fengyong/mitv-helper/git/refs/heads/<分支>
```

右侧为 0（该分支是 `main` 的祖先）才能直接删，删了不丢任何提交；有独有提交的先问维护者。

> 本指南只维护在主检出目录（`mitv-helper/`）这一份，别处不要复制。

---

## 2. 首次配置

### 2.1 确认仓库与写权限

`origin` 已经指向规范账号：

```bash
git remote -v
# origin  git@github-fengyong:fengyong/mitv-helper.git (fetch/push)
```

写权限挂在 `fengyong` 账号上。需要用自己的身份推别的分支时，让维护者把你加成
`fengyong/mitv-helper` 的 collaborator —— 但**规则二**决定你「该用谁的身份推」，
项目规范是后者：统一用 `fengyong`。

### 2.2 `fengyong` 账号的 SSH key

本机用独立密钥 `~/.ssh/id_ed25519_fengyong`（登记在 `fengyong` 账号下，`ssh -T git@github-fengyong` 回 `Hi fengyong!`）。

换一台新机器，或者默认身份不是 `fengyong` 时，从零配一把专属 key：

```bash
ssh-keygen -t ed25519 -C "fengyong" -f ~/.ssh/id_ed25519_fengyong
# 把公钥贴到 GitHub → fengyong 账号 → Settings → SSH and GPG keys → New SSH key
cat ~/.ssh/id_ed25519_fengyong.pub
```

### 2.3 配一个专属 Host 别名（**本机已配好**）

编辑 `~/.ssh/config`：

```
Host github-fengyong
    HostName github.com
    User git
    IdentityFile ~/.ssh/id_ed25519_fengyong
    IdentitiesOnly yes
```

`IdentitiesOnly yes` 是关键：不加的话 SSH 可能先拿默认 key 去试，身份就串到别的账号去了。
配好之后，规则二里的地址用 `git@github-fengyong:fengyong/mitv-helper.git`。

### 2.4 验证身份（关键一步）

```bash
ssh -T git@github-fengyong    # 必须回 Hi fengyong!
git push --dry-run git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/main   # Everything up-to-date
```

如果第一条显示的账号不是 `fengyong`，直接 `git push` 会得到
`ERROR: Permission to fengyong/<repo>.git denied to <那个人>`。

### 2.5 `gh` 命令行

本机装有 `gh`（`/usr/local/bin/gh`），已登录 `fengyong`，用它开 PR、查分支、删分支：

```bash
gh auth status                                          # 确认登录账号是 fengyong
gh pr create --base main --head <分支> --title "..." --body "..."
gh api repos/fengyong/mitv-helper/branches --jq '.[].name'
```

`gh` 走的是 `api.github.com`，这条网络下可用。它配置的 git 协议是 HTTPS，
所以**克隆、拉取、推送仍然用 SSH 地址**，不要让 `gh` 替你走 HTTPS 去 clone / sync。

### 2.6 提交作者

本机没有配置 `user.name` / `user.email`，直接 `git commit` 会报 `Please tell me who you are`。
提交时逐次带上身份（不要为此去改 `~/.gitconfig`）：

```bash
git -c user.name=fengyong -c user.email=fengyong@ustc.edu commit -m "<前缀> fix: 一句话说清做了什么"
```

历史里 2026-11-22 之前有部分提交用的是别的账号；新提交一律署 `fengyong`（GitHub 账号资料里公开的邮箱）。

---

## 3. 标准提交流程

```bash
# 1. 拉最新基线；远端有新提交时把自己的改动接上去（工作区有未提交改动时先提交或 stash）
git fetch --prune git@github-fengyong:fengyong/mitv-helper.git "+refs/heads/*:refs/remotes/origin/*"
git rebase origin/main

# 2. 改代码 → 本地验证（见第 4 节）→ 提交
#    前缀规则见第 0 节，身份见 §2.6；用显式路径 add，别用 git add -A
git add <显式文件路径>
git -c user.name=fengyong -c user.email=fengyong@ustc.edu commit -m "<工具/模型> fix: 一句话说清做了什么" -m "正文讲为什么"

# 3. 推送到 main
git push git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/main
```

确需切短分支时（见 §1）：

```bash
git switch -c fix/my-change origin/main
# …提交同上…
git push git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/fix/my-change
gh pr create --base main --head fix/my-change --title "<标题>" --body "<正文>"
# 合回 main 之后删掉分支（远端 + 本地）
gh api -X DELETE repos/fengyong/mitv-helper/git/refs/heads/fix/my-change && git branch -d fix/my-change
```

需要把别人的新提交接进来时：

```bash
git fetch --prune git@github-fengyong:fengyong/mitv-helper.git "+refs/heads/*:refs/remotes/origin/*"
git rebase origin/main      # 不要 merge
# 有冲突就解决后 git add + git rebase --continue
git push git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/fix/my-change
```

> **为什么不加 `-u`**：`git push -u <URL>` 会把 `branch.<名字>.remote` 写成那个 URL。
> 会让 `git status` 看起来有 upstream，但配置里多出一条指向临时地址的 remote，
> 后续 `git pull` / 换身份时容易互相打架。统一走显式命令更可控。

---

## 4. 提交前必须跑的检查

### 4.1 必跑（全绿才算能提交）

```bash
make test        # 单元 + 集成，项数以实际输出为准
make typecheck   # 收集编译器告警当客观证据
make all         # cli + test + app 三件套
```

### 4.2 改到这些文件时的额外动作

| 你改了什么 | 必须额外执行 | 为什么 |
|---|---|---|
| `Sources/MiTVCore` / `MiTVEngine` | `make test` + 协议层对照文档；有条件再跑 `scripts/ftp_e2e.sh` | 协议 / 状态机改动 mock 测不出来 |
| `Sources/MiTVApp` | 用快照钩子（`MITV_DATA_DIR` / `MITV_AUTO_ENQUEUE` / `MITV_SNAPSHOT`）起 App 看界面 | UI 改动要有截图证据，别只贴代码；钩子见 `docs/ARCHITECTURE.md` §8 |

> 未经同意**不对真实电视做实测**；需要时用离线 / Mock 证据替代。
> 冒烟一律用隔离数据目录（`MITV_DATA_DIR`），不要动本机真实的 `tv.json` / `queue.json` / 暂存区。
> 本机的临时产物不要散落在仓库里，`build/`、`dist/` 之外的用完即清。

---

## 5. 提交信息规范

格式（**前缀不可省**，见第 0 节规则一）：

```
<工具名>/<模型名> <类型>(<作用域>): <一句话摘要>
```

- **前缀**：工具名 / 模型名，必填，`工具/模型` 斜杠分隔
- **类型**：`feat` / `fix` / `docs` / `chore` / `refactor` / `test` / `perf` / `build`
- **作用域**：不明显时可省

真实示例：

```
mimocode/M31.1-flash feat: 上传目标目录合并后队列状态机调整
mimocode/M31.1-flash fix: beginUpload 定名现算 inflight，消除同名竞态
zcode/GLM-5.4 refactor: 删除只被测试引用的定名影子副本
```

写不下的细节放正文（`git commit -m "标题" -m "正文"`），正文讲**为什么**，别复述 diff。
正文不受前缀约束。

---

## 6. PR 与 CI

### 6.1 开 PR（仅切了短分支时）

日常直接提交 `main`，不开 PR。切了短分支时，推完分支后开 PR：

```bash
gh pr create --base main --head <分支> --title "<标题>" --body "<正文>"
```

或手动打开 `https://github.com/fengyong/mitv-helper/pull/new/<你的分支>`。

**base 必须选对**：改动 → `main`

PR 正文写三件事：改了什么、为什么改、怎么验证的（测试项数、截图、端到端结果）。

### 6.2 CI

本仓库**没有配置 GitHub Actions**，推出去不会有 CI 反馈。第 4 节的命令必须自己跑过。

评审 / 走查发现的**未解决**项记到 `docs/KNOWN_ISSUES.md`（修掉即删）；已修复的内容写进提交正文，
不再单独留评审报告（历次报告里已修复的部分已按此清理）。

---

## 7. 故障排查：push 失败的典型情况

### 7.1 `Permission to fengyong/mitv-helper.git denied to <某人>`

说明你用的是**别人的 SSH 身份**。

```bash
ssh -T git@github-fengyong    # 看它回显的是谁，应该是 fengyong
```

不是 `fengyong` 就按 §2.2 / §2.3 配好专属 key，再用对应的地址推。
不要去改 remote、不要换 HTTPS、不要动 `~/.gitconfig`。

### 7.2 `Could not resolve hostname github-fengyong`

命令里用了本机不存在的别名。本机已配 `github-fengyong`（见 §2.3），
`origin` 也已指向 `git@github-fengyong:fengyong/mitv-helper.git`，直接 `git push` 即可。

### 7.3 `Recv failure: Operation timed out` / `Failed to connect to github.com port 443`

这是 HTTPS 链路的问题：`github.com` 的 443 在这条网络下时通时不通，SSH 是通的。

```bash
ssh -T git@github-fengyong  # 通 → 一律走 SSH，别折腾 HTTP/1.1 或代理
```

换成 SSH 地址即可，不需要设置代理。

### 7.4 `HTTP2 framing layer` 之类

同 7.3，本质是 HTTPS 链路问题。改为 SSH 地址。不要靠 `-c http.version=HTTP/1.1` 硬顶，那只是偶尔能绕过，不稳定。

### 7.5 `! [rejected] ... (non-fast-forward)`

远程有你没有的提交。

```bash
git fetch --prune git@github-fengyong:fengyong/mitv-helper.git "+refs/heads/*:refs/remotes/origin/*"
git rebase origin/main
git push git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/main
```

**永远不要用 `--force` 去碾压**（见第 8 节）。

---

## 8. 禁止事项

- ❌ **提交标题不带工具 / 模型前缀**（第 0 节规则一）。这是硬要求，不是建议。
- ❌ **用 `fengyong` 以外的身份推送**（第 0 节规则二）。规范身份只有 `fengyong`。
- ❌ **把分支留在仓库里**（第 1 节）。确需切分支时合入后立即删除，仓库里只留 `main`。
- ❌ **没跑 `make test` / `make typecheck` 就往 `main` 上推**。没有 PR 和 CI 兜底，主线上的每个提交都得自己验证过。
- ❌ `git push --force` / `--force-with-lease` 到任何共享分支。
  force push 会改写别人已拉取的历史，还会让依赖提交事件触发的 CI 彻底失效。
- ❌ `git commit --amend` 一个**已经推送过**的提交（等于改写历史）。
  要修正就新开一个提交。
- ❌ `git merge <其他分支>` 合入别人的代码，用 `rebase`。
- ❌ 修改 `~/.gitconfig`（尤其是 `insteadOf` 那类全局改写）来解决单人 push 问题。
- ❌ `git add -A` 在多人 / 多 agent 共享的 worktree 里一把梭 —— 会把别人的在制品文件吞进提交。
  用显式路径。
- ❌ 把本机绝对路径、私有备份、真实业务数据提交进仓库。

---

## 9. 快速对照表

| 我想…… | 命令 |
|---|---|
| 提交（带工具 / 模型前缀） | `git -c user.name=fengyong -c user.email=fengyong@ustc.edu commit -m "zcode/GLM-5.4 fix: 一句话说清做了什么"` |
| 确认推送身份 | `ssh -T git@github-fengyong` → 期望 `Hi fengyong!` |
| 推送到 main | `git push git@github-fengyong:fengyong/mitv-helper.git HEAD:refs/heads/main` |
| 开 PR（仅短分支） | `gh pr create --base main` |
| 拉最新基线 | `git fetch --prune git@github-fengyong:fengyong/mitv-helper.git "+refs/heads/*:refs/remotes/origin/*"` |
| 把基线接进来 | `git rebase origin/main` |
| 提交前自检 | `make test && make typecheck` |
| 看远端有哪些分支 | `gh api repos/fengyong/mitv-helper/branches --jq '.[].name'` |
| 删掉已合入的分支 | 先核对独有提交为 0，再 `gh api -X DELETE repos/fengyong/mitv-helper/git/refs/heads/<分支>` |

---

## 10. 项目必读文档

| 文档 | 什么时候读 |
|---|---|
| [`README.md`](../README.md) | 项目入口 |
| [`docs/ARCHITECTURE.md`](ARCHITECTURE.md) | 架构、构建环境、模块与契约 |
| [`docs/PRODUCT_DESIGN.md`](PRODUCT_DESIGN.md) | 产品设计 |
| [`docs/ENGINE_NOTES.md`](ENGINE_NOTES.md) | 引擎实现笔记 |
| [`docs/20261119_design_upload_target.md`](20261119_design_upload_target.md) | 「存放位置」功能的设计 |
| [`docs/KNOWN_ISSUES.md`](KNOWN_ISSUES.md) | 遗留事项，动手前先看 |

> 本指南**只维护这一份，在主检出目录**。worktree 里干活时以这份为准 ——
> 同一个仓库、同一套规则，不要在 worktree 里另写一份。
