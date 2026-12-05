# MiTVEngine 实现笔记

> 面向后续维护者：`SwiftFTPEngine` 的关键设计决策、实测发现与已知边界。
> 架构与契约见 `docs/ARCHITECTURE.md` §4 / §5，接口以 `Sources/MiTVCore/TransferEngine.swift` 为准。

## 1. 结构

| 文件 | 内容 |
|---|---|
| `FTPSocket.swift` | POSIX BSD socket 封装：非阻塞 connect + poll 做连接超时；SO_RCVTIMEO / SO_SNDTIMEO 做读写超时；SO_NOSIGPIPE；半关（SHUT_WR）通知上传结束。只用 Foundation / Darwin，**未 import AppKit / Network.framework**（CLI 目标约束） |
| `FTPControlConnection.swift` | 控制连接（GBK 编码、多行响应 `ddd-` 容错、严格 PASV）、`FTPPASVParser`、`FTPErrorMapper`、`FTPPath` 工具 |
| `ListParser.swift` | `FTPListParser`（unix ls-l 为主，Windows 兜底，裸文件名 / 无日期 / 多空格名容错）+ `FTPMLSDParser` |
| `TransferPlanner.swift` | `FTPTransferPlanner.resumeOffset`（APPE 续传偏移纯函数）+ `FTPProgressThrottler`（≥100ms 节流） |
| `SwiftFTPEngine.swift` | `TransferEngine` 契约全实现；256KB 块传输；每块检查 `handle.isCanceled`；completion / onProgress 一律 `DispatchQueue.main.async` |
| `CapabilityProbe.swift` | 8 项探测；临时文件 `mitv-probe-*` 前缀、结束全清（DELE×N + RMD 兜底）；单项失败不中断探测 |

## 2. 关键决策

- **连接模型**：每次引擎调用自建控制连接、用完 QUIT；断线重连属服务层（心跳 / 协调器）。
- **编码**：控制通道与文件名**恒定 GBK（windowsCP936）**。`Capabilities.utf8Filenames` 只作信息上报，引擎不缓存探测结果、不按它切换（见 §5）。
- **续传**：`resume=true` → 先 SIZE；远端 >0 且 ≤ 本地 → 本地 seek + APPE；APPE 被拒（502）自动回退整传（发生在 150 之前，未发数据，安全）。REST 仅探测用，绝不用于续传。
- **首传不续传**（服务层规约）：队列层对**首次上传强制 `resume=false`**，只有同一任务的重试 / 暂停恢复 / 重启恢复才开 APPE。否则同名旧文件更小时，SIZE+APPE 会把新内容拼到旧文件尾部，产出「旧头 + 新尾」的坏文件。
- **完整性校验**：上传后 SIZE 复核，远端字节数 ≠ 本地即判失败并尽力删掉坏文件（防 FAT32 4GB 上限 / 磁盘满 / 嵌入式服务器静默截断）；下载先写同目录临时文件，SIZE 已知时校验字节数，成功后原子替换，失败不动已有本地文件。
- **list**：MLSD 优先（精确 size / mtime），失败（502 / 500 / 550）自动回退 LIST。
- **取消**：数据连接先关，服务器自行终止（426 留在控制缓冲，QUIT 时吸收），以 `EngineError.aborted` 收尾；取消后服务器侧保留已传部分，恰好是 APPE 续传的续点。
- **downloadPrefix**：RETR 后读够 maxBytes 即断数据连接（不等 EOF、不校验 226）——服务层上传重名的「相同文件」判定用。
- **重名策略**（服务层规约）：净化名 → 远端同名先比尺寸、再比前 10MB 指纹（小文件即全文件 md5）→ 相同文件跳过；不同文件改名 `原名-<md5前8>.ext`；判定不了保守改名，绝不覆盖。同名 / 顺延判定一律大小写不敏感（U 盘多为 FAT / exFAT）。同一本地路径的文件只有在大小也没变时才按「已传过」收敛。
- **progress**：≥100ms 节流 + 成功结束强制一次最终进度；速度为 0.6 / 0.4 平滑的滑动采样。

## 3. 实测发现（本机，影响 E2E 设计）

1. **本机 APFS 拒绝非 UTF-8 字节文件名**（OS 层 EILSEQ，Errno 92）——GBK 字节名无法直接落盘，与电视端行为（自有存储可收 GBK 字节）不同。
2. **pyftpdlib 2.2.0 默认 `unicode_errors="replace"`**，命令解码编码可配。E2E 用 `handler.encoding="gbk"`：引擎发 GBK 字节 → 服务端解码为真实中文 → os 层按 UTF-8 落盘 → LIST 再按 GBK 编码返回。与真机「GBK 控制通道 + 服务端自有存储」语义等价，GBK 往返全程字节级验证通过。

## 4. 错误映射规约（实现于 `FTPErrorMapper`）

| 服务器响应 | EngineError |
|---|---|
| 550 / 553 + "permission / denied / not allowed / forbidden" | `permissionDenied` |
| 550 / 553 + "not found / no such / …"；读路径默认 | `remoteNotFound` |
| 550 / 553 写操作默认（STOR / APPE / MKD / RNTO / RMD） | `permissionDenied`（如 SwiFTP MKD 550） |
| 550 / 553 + DELE 无关键词 | `ioError`（文件可能还在；落 `remoteNotFound` 会被补删 tolerateMissing 误计删成功） |
| 530 / 531 | `authFailed` |
| 500 / 501 / 502 / 504 | `unsupported(cmd)` |
| **452**（系统存储空间不足 = U 盘满） | `ioError`——不是连接问题，不得在重连后被自动重试 |
| 421 / 425 / 426、其余 4xx | `connectionFailed` |
| 552 | `ioError`（存储超限） |
| 450 + DELE / RNFR / RNTO | `ioError`（SwiFTP 真机删除 / 改名失败回 450 泛化文本，区分不了缺失与写保护；补删的缺席确认由服务层 LIST 负责） |
| 其余 5xx | `protocolError(code, text)` |

## 5. 已知边界 / 遗留

- **`utf8Filenames` 未接线**：探测位从未反馈到引擎编码，引擎恒用 GBK。目标电视（SwiFTP）GBK 全通；对 UTF-8 文件名的其他服务器 / 固件，中文名会乱码。
- **550 的 `remoteNotFound` vs `permissionDenied`** 靠响应文本的英文关键词判别，遇到非英文响应会落入默认分支。DELE 的默认分支是 `ioError`（fail-safe：宁可保留登记重试，不误报已删）。
- **重名判定**：前 10MB 相同且尺寸相同的不同文件会误判为相同而跳过（现实概率极低，卡片有「已跳过」提示兜底）。
- **列表不可得的降级路径**：先 SIZE 探同名，已存在则改用指纹名并禁用 APPE。SIZE 也不可用的设备退化为「原名整传」，覆盖风险窗口仍在（远小于拼接）。
- **断点续传只覆盖上传的单文件内偏移**（SIZE + APPE）；下载失败从头重下。
- SwiFTP 真机 MKD 随 U 盘 / 固件状态时通时不通，一切以每次连接的探测结果为准。

## 6. 验证

- `make test`：496 项全绿（NameCodec + EngineTests_A + ServiceTests_B，`-O` 构建）。
- `make typecheck`：通过。
- `scripts/ftp_e2e.sh`（pyftpdlib，GBK 模式）：ping / probe / list / 上传中文名 / 下载往返 / APPE 续传 / delete / move / mkdir / 探针零残留。
- 真机回归（2026-11-20，SwiFTP）：ping / probe、GBK 中文目录 `/电视剧` 列表 + 上传 + 下载字节级往返、引擎 GBK 删除、MKD 根 + 嵌套、APPE 真实追加、探针零残留——全过。
- 真机怪癖 G1 / G2 已修：SIZE 改 CWD 父目录 + 裸名（SwiFTP 拒绝含 `/` 的 SIZE）；450 + dele / rnfr / rnto 映射 `ioError`，补删缺席改由服务层 LIST 确认。
