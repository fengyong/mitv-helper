# MiTV Helper · 架构说明（ARCHITECTURE.md）

> 本文件描述**当前**代码的结构与约束。产品定位与界面设计见 `docs/PRODUCT_DESIGN.md`；
> 引擎实现细节见 `docs/ENGINE_NOTES.md`；尚未解决的问题见 `docs/KNOWN_ISSUES.md`。
>
> 源码注释里出现的「review A1 / D4 / S2 …」是历次评审的条目编号，评审报告已精简删除，
> 含义以注释正文为准。

MiTV Helper 是一个 macOS 客户端：把 Mac 上的照片/视频经局域网 FTP 送到小米电视的 U 盘，并可浏览、取回、删除电视上的文件。全程零术语——用户只需要知道「电视」。

---

## 1. 环境与构建

| 项 | 决定 |
|---|---|
| 编译器 | **系统 Swift 5.1**（`/usr/bin/swiftc`，CLT 自带，与 SDK 10.15 官方匹配） |
| SDK | `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk`（10.15） |
| 目标 | `x86_64-apple-macos10.15`（运行机为 Intel Mac） |
| 构建 | **Makefile**（不用 SwiftPM / Xcode）。`make` = cli + test + app；`make appbundle` 打 `.app`；`make typecheck` 只做类型检查 |
| 模块缓存 | `/tmp/mitv-modcache-51`（Makefile 已带 `-Xcc -fmodules-cache-path`，勿改路径） |
| 语言限制 | **Swift 5.1：无 async/await、无 resultBuilder、无 @main**。一律 GCD + 回调 |
| 可用框架 | Foundation / AppKit / Network / Photos / AVFoundation（SDK 10.15 内的版本） |
| 第三方依赖 | 无。不用 SwiftPM / Xcode：swift.org 工具链与 CLT 10.15 SDK 的模块不匹配、编译极慢，早期试过后已放弃，仓库里不保留 `Package.swift` |
| 测试 | **轻量自研 runner**（`Tests/MiTVCoreTests/main.swift`，非 XCTest）：`make test`，失败非零退出 |

注意事项：

- **首次编译慢**（AppKit 模块图约 90s，之后秒级）——批量改代码再编译，不要每写一行就 make。
- `make app` / `make appbundle` 每次会把 `Sources/MiTVApp/BuildInfo.swift` 的构建号 **+1**（显示在主窗口底部状态栏）。只想验证编译请用 `make typecheck`。
- 没有 SF Symbols API（macOS 11+ 才有 `NSImage(systemSymbolName:)`）→ 图标用 `NSImage(named:)` 的 10.15 名字集或自绘（`UICommon.swift` 的 `Icons`）。
- 没有 PHPickerViewController（macOS 11+ 才有）→ 照片选择用 **Photos 框架自建网格**（`PhotoPickerView.swift`）。

**单模块编译**：Makefile 把相关目录的源文件一次性合并编译为单模块（app 目标 = MiTVCore + MiTVEngine + MiTVApp 一个 swiftc 命令）。所以**跨目录不需要 import**，也不要写 `import MiTVCore`（会编译失败）。

---

## 2. 电视实测事实

目标电视：SwiFTP 6.0.33 @ `192.168.31.171:2121`，匿名可登录。**未经同意不对真实电视做实测**；需要时用离线单测 / Mock / pyftpdlib 替代。

| 探测项 | 实测 | 结论 |
|---|---|---|
| REST | **502** | 偏移续传不可用；续传 = SIZE 校验 + APPE 追加 |
| APPE | ✅ | STOR 前半 + APPE 后半 = 完整文件 |
| MKD | 随 U 盘/固件状态变化：某晚 550，2026-11-20 复测允许（根/嵌套均 257） | 能否新建目录以**每次连接探测**的 `caps.mkdir` 为准 |
| STOR 进现有子目录 | ✅ | 智能分流可行 |
| 文件名编码 | **GBK 全通**（中文 / `[]` / 空格 / 全角标点）；UTF-8 写入成功但电视端乱码 | 控制通道与文件名**恒定 GBK**（CP936） |
| EPSV | ❌ 仅 PASV | 数据连接只用 PASV |
| SIZE | ✅ 但**拒绝含 `/` 的路径**（550 No directory traversal allowed in SIZE param） | 先 CWD 父目录再发裸名 |
| 大文件 | 5.4GB 无碍 | 无 4GB 限制 |
| DELE / RNFR / RNTO | 成功 250；失败 = **450 泛化文本**（Error deleting file / Cannot rename nonexistent file） | 450 → `ioError`（文件可能还在）；补删缺席由服务层 LIST 确认 |
| MLSD | 502 | LIST 兜底 |

响应谱：LIST / STOR 缺目录 550「Can't CWD to invalid directory」；SIZE 缺对象 550「nonexistent」；SIZE 含 `/` 550「traversal」；DELE 成功 250「File successfully deleted」。

2026-11-20 真机回归全过：GBK 中文目录 `/电视剧` 列表 + 上传 + 下载字节级往返、引擎 GBK 删除、MKD 根 + 嵌套、APPE 真实追加、能力探针零残留。

---

## 3. 模块地图

| 目录 / 文件 | 内容 |
|---|---|
| `Sources/MiTVCore/` | 契约：`Models`（端点 / 条目 / 进度 / 能力矩阵 / 错误 / 取消句柄）、`TransferEngine` 协议、`NameCodec`、`FileDigest` |
| `Sources/MiTVEngine/` | 自研 FTP 引擎：`FTPSocket` / `FTPControlConnection` / `ListParser` / `TransferPlanner` / `SwiftFTPEngine` / `CapabilityProbe` |
| `Sources/mitvctl/` | 无头 CLI（引擎端到端冒烟） |
| `Sources/MiTVApp/` | macOS 客户端：AppKit 界面 + 服务层 + 演示模式 Mock 引擎（见 §6） |
| `Tests/MiTVCoreTests/` | 自研 runner：`NameCodecTests`、`EngineTests_A`（引擎离线单测）、`ServiceTests_B`（服务层）。新套件注册进 `main.swift` 的 `allSuites` |
| `scripts/ftp_e2e.sh` | 引擎端到端测试（pyftpdlib 模拟 GBK 电视端） |
| `packaging/Info.plist` | `.app` 打包描述（权限文案、文档类型） |
| `Makefile` | 构建入口 |

---

## 4. 共享契约摘要（详情读源文件）

- `FTPEndpoint`（host / port / user / password）、`FTPFileEntry`（path / name / isDirectory / size / modified）
- `TransferProgress`（bytes / totalBytes / bytesPerSecond / fraction）、`TransferPhase`（UI 状态机）
- `Capabilities`（8 个布尔探测位）、`EngineError`、`TransferHandle`（cancel()）
- `NameCodec`（GBK 可表示性判断、风险字符替换、按字节截断、重名顺延）
- `protocol TransferEngine`：ping / list / upload / download / **downloadPrefix** / delete / move / makeDirectory / size / probeCapabilities，**全部回调式**，回调统一主队列；progress ≥100ms 节流，结束时必有一次最终进度
- `protocol TransferEngineFactory`：注入用

---

## 5. 传输引擎（Sources/MiTVEngine + Sources/mitvctl）

- **连接模型**：每次引擎调用自建控制连接、用完 QUIT（断线重连属服务层）。
- **编码**：控制通道与文件名恒定 GBK。`Capabilities.utf8Filenames` 只作信息上报，引擎不按它切换。
- **续传**：`resume=true` → 先 SIZE；远端 >0 且 ≤ 本地 → 本地 seek + APPE；APPE 被拒（502）自动回退整传。**只有同一任务的续传才走 APPE**（首传一律整传 STOR，见 §6）。
- **list**：MLSD 优先（精确 size / mtime），失败自动回退 LIST。
- **完整性**：上传后 SIZE 复核，远端字节数 ≠ 本地即判失败并尽力删掉坏文件；下载先写同目录临时文件，SIZE 已知时校验字节数，成功后原子替换。
- **取消**：数据连接先关，服务器自行终止（426 由 QUIT 吸收），以 `EngineError.aborted` 收尾；已传部分留在服务器侧，恰好是续传的续点。
- **downloadPrefix**：RETR 后读够 maxBytes 即断数据连接（不等 EOF、不校验 226）。
- **能力探测**：对远端根做 8 项探测，临时文件 `mitv-probe-*` 前缀，结束后全部清理；单项失败不中断探测。
- **错误映射规约**见 `docs/ENGINE_NOTES.md` §4。

mitvctl CLI（无头验证）：

```
mitvctl ping   --host H [--port P]
mitvctl probe  --host H                 # 打印能力矩阵 JSON
mitvctl list   --host H --path /Movies
mitvctl upload --host H --file F --to /Movies/a.mp4 [--resume] [--progress]
mitvctl download --host H --from /Movies/a.mp4 --to F
mitvctl delete --host H --path P
mitvctl move   --host H --from A --to B
mitvctl mkdir  --host H --path P
```

退出码 0 成功；错误打印到 stderr 退出非零。本机 APFS 拒绝非 UTF-8 字节文件名，GBK 文件名场景只能对真机或 `handler.encoding="gbk"` 的 pyftpdlib 验证。

---

## 6. App 层（Sources/MiTVApp）

| 组件 | 职责 |
|---|---|
| `AppCoordinator` | 装配窗口三态、连接流程、启动自动重连、toast / 确认浮层 / 向导 / 设置、「删除前先下载」编排 |
| `MainWindow` / `DropZoneView` | 顶栏（状态胶囊 + 存放位置 chip + 导航）、断线黄条、状态栏、根拖放视图、空态 |
| `QueueView` | 队列卡片流、「已完成」折叠组、顶部摘要 |
| `TVBrowserView` | 电视文件网格：多选 / 键盘导航 / 面包屑 / 毛玻璃操作条 /「上传到这里」 |
| `RemoteDirPickerView` / `SettingsView` / `OnboardingView` | 「选择存放位置」弹窗与删除确认浮层 / 设置页 / 首连向导（含局域网扫描） |
| `PhotoPickerView` | 照片图库选择器（授权 → 相机胶卷 / 视频 / 相册 → 多选 → 导出原件到暂存区） |
| `QueueService` + `QueueModel` | 队列状态机、调度、上传目标解析、重名判定、持久化 |
| `HeartbeatService` | 10s NOOP 探活；连续两连失败判掉线；指数退避重连 5 / 15 / 30 / 60 / 120s 封顶 |
| `TVStore` | `tv.json` 持久化（端点 / 能力 / 昵称 / 上次目录 / 存放位置） |
| `TVFileService` | 浏览列表、直删、缩略图（内存 + SQLite 磁盘缓存，最多 2 路并发） |
| `StagingStore` | 图库导出暂存区及回收 |
| `PickService` | `NSOpenPanel` 封装、文件夹递归展开 |
| `ThumbCacheStore` / `ThumbnailLoader` | 缩略图磁盘索引 / 本地文件缩略图 |
| `SmartRouting` / `SoftDeletePolicy` / `BrowseFilter` | 纯逻辑：分流 / 删除策略 / 浏览可见性 |
| `MockEngine` + `EngineHolder` | 演示模式（设置页开关，UserDefaults `useMockEngine`，**默认真实引擎**） |

关键行为：

- **连接流程**：`connect()` = 能力探测成功 → 持久化端点与能力 → 启动心跳 → `queue.connectionReady()`。
  **启动时没连上**（电视没开）→ 自动重连（与心跳同一套退避节奏），期间显示黄条、队列挂起；
  首连成功之后掉线由心跳接管：黄条 + 队列自动暂停，重连后自动恢复。
- **队列调度**：并发默认 2（设置页 1–3）。两种互相独立的「不派新任务」原因：
  用户「全部暂停」（只被「全部继续」解除；单卡「继续 / 重试」是对该项的明确授权，照常起传）
  与断线 / 未连上（任何一次连接就绪解除）。**首次连上之前一切传输等待**，不会对着离线的电视超时判失败。
  断线暂停的项重连后自动恢复；连接类失败的项重连后自动重试；非连接类失败（磁盘满、写拒绝）等用户手动重试。
- **上传目标两层解析**：任务项批级目标（浏览页「上传到这里」）> 全局指定位置 > 智能分流（视频 `/Movies`、照片 `/Pictures`、其他根目录）。指定目录失效时尽力 MKD，仍失败回根目录并告知。设计详见 `docs/20261119_design_upload_target.md`。
- **重名与续传**：净化名 → 远端同名先比尺寸再比前 10MB 指纹：相同文件跳过；不同文件改名 `原名-<md5前8>.ext`；判定不了保守改名，**绝不覆盖**。首传整传 STOR；只有同任务的续传（重试 / 暂停恢复 / 重启恢复）才走 APPE。目录列表不可得时降级：先 SIZE 探同名（已存在则用指纹名），并禁用 APPE。
- **暂存区回收**：从照片图库挑选时导出的副本放在暂存区。条目离开队列（清空已完成 / 移除）即回收；每次启动清扫孤儿副本与「已完成」项的副本；导出中途取消当场回收。未终结项引用的副本保留。暂存区之外的文件永不删除。
- **持久化**：`~/Library/Application Support/MiTVHelper/` 下的 `tv.json`、`queue.json`（原子写）、`pending-deletes.json`（「删除前先下载」登记）、`Staging/`；缩略图缓存在 `~/Library/Caches/MiTVHelper/Thumbs/`。环境变量 `MITV_DATA_DIR` 可重定向数据目录（冒烟隔离用）。这些是用户数据，调试或清理本机时不要动。
- **界面约束**：无 SwiftUI；`NSVisualEffectView` 毛玻璃、自绘进度条、`NSAnimationContext` 动画、深浅色跟系统；**界面绝不出现 FTP / 端口 / 主机等术语**。

---

## 7. 删除决策表

直删（2026-11-19 产品决策：软删除 / 回收站 / 撤销全部废弃）。

| `Capabilities.deleteFile` | 行为 |
|---|---|
| true | 直删 DELE + 强确认「永久删除，无法撤销」+ 可选「删除前先下载到本地」兜底（整批取回成功后才真正删除；登记持久化，重启 / 重连后补删） |
| false | 删除按钮禁用 + 提示「这台电视不支持删除」 |

`SoftDeletePolicy.trashRoot` / `prefixTag` 仅为**旧版本残留的浏览过滤**保留：2026-11-19 之前软删除的文件可能还在电视上（`/.MITV-Trash/`、`.MITV-Trash--` 前缀文件），本机数据目录里的 `trash.json` 是它们的记账（原路径 ↔ 回收站路径）。当前版本不读写这份记账，也没有还原 / 清理入口。DELE 无关键词响应映射 `ioError`（fail-safe：文件可能还在，不误计已删）。

---

## 8. 开发与验证

| 想做什么 | 命令 |
|---|---|
| 全部测试 | `make test` |
| 只做类型检查 | `make typecheck` |
| 打 `.app` | `make appbundle`（产物 `dist/MiTVHelper.app`，ad-hoc 签名；装到 `/Applications/` 即可使用） |
| 引擎端到端 | `scripts/ftp_e2e.sh`（需 python3 + pyftpdlib；缺依赖时脚本会 `pip3 install --user`，不想装进系统 Python 的做法见脚本头部） |
| 提交与推送 | 见 `docs/git-push-guide.md`（标题前缀、`fengyong` 账号是硬规则） |

改到 `Sources/MiTVCore` / `MiTVEngine` 后：`make test` + 对照 `docs/ENGINE_NOTES.md` 的协议规约。改到 `Sources/MiTVApp` 的界面：用下面的快照钩子起 App 看截图，别只贴代码。

**冒烟钩子**（环境变量，只在自动化验证时使用；不带时行为与正常使用完全一致）：

| 变量 | 作用 |
|---|---|
| `MITV_DATA_DIR=<目录>` | 把数据目录指到隔离位置，不碰真实的 `tv.json` / `queue.json` / 暂存区 |
| `MITV_SNAPSHOT=<png>`（`MITV_SNAPSHOT_DELAY=<秒>`，默认 3） | 离屏渲染主窗口为 PNG 后退出（不依赖屏幕录制权限；有 sheet 时一并输出 `<png>.sheet.png`） |
| `MITV_AUTO=picker` / `location` / `settings` / `browser` / `queue` | 启动后自动打开对应界面 |
| `MITV_AUTO_SEL=N`、`MITV_AUTO_CONFIRM=1`、`MITV_AUTO_ENTER=1`、`MITV_AUTO_DELETE=1` | 浏览页：选前 N 个文件 / 弹确认浮层 / 进入第一个目录 / 选第一个文件并删除 |
| `MITV_AUTO_ENQUEUE=<路径,路径>` | 启动后自动把这些文件入队 |
| `MITV_AUTO_DROP=1` | 演示模式下让接下来 3 次心跳失败（演练断线黄条与退避） |
| `MITV_MOCK_MKDIR=1` | 演示模式下允许「新建文件夹」（走查 mkdir 两态） |
