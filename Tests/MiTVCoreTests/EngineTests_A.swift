// EngineTests_A —— FTP 引擎离线单测（不依赖网络）。
// 覆盖：LIST/MLSD 解析、PASV 响应解析、APPE 偏移计算、进度节流、GBK 命令编码字节、错误映射、路径工具、响应行切分。
import Foundation

enum EngineTests_A {
    static func run() {

        // MARK: PASV 响应解析

        let p1 = FTPPASVParser.parse("227 Entering Passive Mode (192,168,1,5,10,20).")
        assertTrue(p1 != nil, "PASV 标准括号格式可解析")
        assertEqual(p1?.host ?? "", "192.168.1.5", "PASV host")
        assertEqual(p1?.port ?? 0, 10 * 256 + 20, "PASV port = p1*256+p2")

        let p2 = FTPPASVParser.parse("227 Entering passive mode (127,0,0,1,160,132)")
        assertEqual(p2?.host ?? "", "127.0.0.1", "PASV 小写 passive")
        assertEqual(p2?.port ?? 0, 160 * 256 + 132, "PASV 大端口 41092")

        let p3 = FTPPASVParser.parse("227 Passive mode h1,h2,h3,h4,p1,p2 (1,2,3,4,5,6)")
        assertTrue(p3 != nil, "无括号文本可解析")
        assertEqual(p3?.host ?? "", "1.2.3.4", "多组数字取最后一组")

        let p4 = FTPPASVParser.parse("227 Entering Passive Mode (192,168,1,300,10,20)")
        assertTrue(p4 == nil, "段超 255 拒绝")

        let p5 = FTPPASVParser.parse("500 PASV not understood")
        assertTrue(p5 == nil, "非 227 文本返回 nil")

        // MARK: SIZE 路径拆分（SwiFTP 拒绝含 / 的 SIZE 参数，550 traversal）
        let sz1 = FTPPath.sizeSplit("/mitv.bin")
        assertEqual(sz1.dir, "/", "SIZE 拆分：根级文件父目录 = /（免 CWD）")
        assertEqual(sz1.name, "mitv.bin", "SIZE 拆分：根级裸名")
        let sz2 = FTPPath.sizeSplit("/Movies/a.mp4")
        assertEqual(sz2.dir, "/Movies", "SIZE 拆分：嵌套父目录")
        assertEqual(sz2.name, "a.mp4", "SIZE 拆分：嵌套裸名")
        let sz3 = FTPPath.sizeSplit("/电视剧/庆余年2/e01.mp4")
        assertEqual(sz3.dir, "/电视剧/庆余年2", "SIZE 拆分：GBK 多级父目录")
        assertEqual(sz3.name, "e01.mp4", "SIZE 拆分：GBK 裸名")

        // MARK: LIST 解析（unix ls -l 风格）

        let unix = FTPListParser.parse([
            "total 24",
            "-rw-r--r-- 1 owner group 12345 Nov 18 10:30 周岁生日.mp4",
            "drwxr-xr-x 5 owner group     4096 Nov 18 10:31 Movies",
            "-rw-r--r-- 1 owner group  88 Nov 18 10:32 with double  space.txt",
            "",
            ".",
            "..",
        ], parentPath: "/")
        assertEqual(unix.count, 3, "噪声行/./.. 被跳过")
        assertEqual(unix[0].name, "周岁生日.mp4", "unix 中文文件名")
        assertEqual(unix[0].path, "/周岁生日.mp4", "根路径拼接")
        assertFalse(unix[0].isDirectory, "unix 文件类型位 -")
        assertEqual(unix[0].size ?? -1, 12345, "unix size")
        assertTrue(unix[0].modified != nil, "unix 传统日期可解析")
        assertEqual(unix[1].name, "Movies", "unix 目录名")
        assertTrue(unix[1].isDirectory, "unix 目录类型位 d")
        assertEqual(unix[1].size ?? -1, 4096, "unix 目录 size")
        assertEqual(unix[2].name, "with double  space.txt", "名字内空格保留原文")
        assertEqual(unix[2].size ?? -1, 88, "多空格行 size 不受影响")

        // busybox/toybox 风格（ISO 日期 + 数字 owner/group）
        let busy = FTPListParser.parse([
            "-rw-rw-r-- 1000 1000 777 2020-01-01 12:00 a.mp4",
            "drwxrwx--x root sdcard_r 4096 2021-02-03 08:05 DCIM",
        ], parentPath: "/Movies")
        assertEqual(busy.count, 2, "busybox 两行都解析")
        assertEqual(busy[0].size ?? -1, 777, "busybox 数字 uid/gid 逆序取 size")
        assertEqual(busy[0].path, "/Movies/a.mp4", "子目录路径拼接")
        assertEqual(busy[1].name, "DCIM", "busybox 目录")
        assertTrue(busy[1].isDirectory, "busybox 目录类型")

        // 符号链接 + 尾斜杠目录
        let link = FTPListParser.parse([
            "lrwxrwxrwx 1 u g 7 Nov 18 10:30 latest.mp4 -> v2.mp4",
            "drwxr-xr-x 2 u g 4096 Nov 18 10:30 dirslash/",
        ], parentPath: "/")
        assertEqual(link[0].name, "latest.mp4", "符号链接剥离 -> 目标")
        assertFalse(link[0].isDirectory, "符号链接按文件")
        assertEqual(link[1].name, "dirslash", "尾斜杠目录名剥离")
        assertTrue(link[1].isDirectory, "尾斜杠识别为目录")

        // 无日期行 + 裸文件名行
        let odd = FTPListParser.parse([
            "-rw-r--r-- 1 u g 42 ftf.mp4",
            "bare-name.mkv",
        ], parentPath: "/")
        assertEqual(odd.count, 2, "无日期/裸行容错")
        assertEqual(odd[0].name, "ftf.mp4", "无日期行取末 token")
        assertEqual(odd[0].size ?? -1, 42, "无日期行 size 逆序提取")
        assertEqual(odd[1].name, "bare-name.mkv", "裸文件名行")

        // d/l/b/c/p/s 开头的多词裸文件名：不得被误判为 unix 权限行而截成最后一个词
        let bareMulti = FTPListParser.parse([
            "dance party.mp4",
            "live concert 2024.mkv",
            "screenshots backup.png",
        ], parentPath: "/")
        assertEqual(bareMulti.count, 3, "多词裸名全部保留")
        assertEqual(bareMulti[0].name, "dance party.mp4", "d 开头多词名不截断")
        assertEqual(bareMulti[1].name, "live concert 2024.mkv", "l 开头多词名不截断")
        assertEqual(bareMulti[2].name, "screenshots backup.png", "s 开头多词名不截断")

        // 无时间字段（部分嵌入式服务器省略时间/年份）——不得整行丢弃
        let noTime = FTPListParser.parse([
            "-rw-r--r-- 1 u g 42 Nov 18 file.mp4",
            "-rw-r--r-- 1 u g 42 2020-01-01 iso.mp4",
            "drwxr-xr-x 2 u g 4096 Nov 18 2020 年份目录",
        ], parentPath: "/")
        assertEqual(noTime.count, 3, "无时间字段三行全部解析")
        assertEqual(noTime[0].name, "file.mp4", "月名+日 无时间字段取名字")
        assertEqual(noTime[0].size ?? -1, 42, "月名+日 无时间字段 size")
        assertTrue(noTime[0].modified == nil, "无时间字段 modified 为空（不误读名字当时间）")
        assertEqual(noTime[1].name, "iso.mp4", "ISO 日期无时间字段")
        assertEqual(noTime[2].name, "年份目录", "月名+年份仍正确")

        // 文件名本身以「时间样式」开头——不得被时间字段跳过误吞
        let timeName = FTPListParser.parse([
            "-rw-r--r-- 1 u g 999 Nov 18 10:30 10:30 backup.mp4",
        ], parentPath: "/")
        assertEqual(timeName.count, 1, "时间样式开头文件名仍解析")
        assertEqual(timeName.first?.name, "10:30 backup.mp4", "名字内时间样式保留")

        // Windows 风格
        let win = FTPListParser.parse([
            "11-18-26  10:30AM  <DIR>  Movies",
            "11-18-26  10:31AM  12345  a b.mp4",
        ], parentPath: "/")
        assertEqual(win.count, 2, "Windows 两行")
        assertTrue(win[0].isDirectory, "Windows <DIR>")
        assertEqual(win[1].size ?? -1, 12345, "Windows size")
        assertEqual(win[1].name, "a b.mp4", "Windows 名带空格")

        // MARK: MLSD 解析

        let ml = FTPMLSDParser.parse([
            "type=dir;size=0;modify=20201118103000; Movies",
            "type=file;size=12345;modify=20201118103045; 周岁生日.mp4",
            "type=unix.symlink;size=0;modify=20201118103000; link.mp4",
            "",
        ], parentPath: "/Movies")
        assertEqual(ml.count, 3, "MLSD 三行")
        assertTrue(ml[0].isDirectory, "MLSD type=dir")
        assertEqual(ml[0].path, "/Movies/Movies", "MLSD 路径")
        assertEqual(ml[1].size ?? -1, 12345, "MLSD size")
        assertTrue(ml[1].modified != nil, "MLSD modify 时间戳")
        assertFalse(ml[2].isDirectory, "MLSD OS.* 类型按文件兜底")
        // RFC 3659：modify 是 UTC。20201118103045 → UTC 10 点（按本地时区解释会偏 8 小时）
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(identifier: "UTC")!
        let utcComps = utcCal.dateComponents([.year, .month, .day, .hour, .minute], from: ml[1].modified!)
        assertEqual(utcComps.hour, 10, "MLSD modify 按 UTC 解释（小时）")
        assertEqual(utcComps.minute, 30, "MLSD modify 按 UTC 解释（分钟）")
        assertEqual(utcComps.day, 18, "MLSD modify 日期")

        // MARK: APPE 续传偏移计算（SIZE 校验 + APPE，REST 不可用）

        assertEqual(FTPTransferPlanner.resumeOffset(remoteSize: 100, localSize: 500) ?? -1, 100,
                    "远端<本地 → seek 到远端大小")
        assertEqual(FTPTransferPlanner.resumeOffset(remoteSize: 500, localSize: 500) ?? -1, 500,
                    "远端==本地 → seek 到末尾（0 字节追加收尾）")
        assertTrue(FTPTransferPlanner.resumeOffset(remoteSize: 600, localSize: 500) == nil,
                   "远端>本地 → 整传")
        assertTrue(FTPTransferPlanner.resumeOffset(remoteSize: 0, localSize: 500) == nil,
                   "远端不存在(0) → 整传")
        assertTrue(FTPTransferPlanner.resumeOffset(remoteSize: -1, localSize: 500) == nil,
                   "远端异常值 → 整传")
        assertTrue(FTPTransferPlanner.resumeOffset(remoteSize: 100, localSize: 0) == nil,
                   "本地空文件 → 整传")

        // MARK: 进度节流（≥100ms）

        let t = FTPProgressThrottler(minInterval: 0.1)
        assertTrue(t.shouldEmit(now: 10.0), "首次必发")
        assertFalse(t.shouldEmit(now: 10.05), "50ms 内被节流")
        assertFalse(t.shouldEmit(now: 10.099), "99ms 内被节流")
        assertTrue(t.shouldEmit(now: 10.11), "间隔 ≥100ms 放行（避开浮点边界）")
        t.forceEmit(now: 10.15)
        assertFalse(t.shouldEmit(now: 10.2), "forceEmit 后重新计时")

        // MARK: GBK 命令编码字节（严格 GBK = windowsCP936）

        let gbkCmd = "STOR /周岁.mp4\r\n".data(using: NameCodec.gbkEncoding) ?? Data()
        assertEqual(Array(gbkCmd),
                    [0x53, 0x54, 0x4F, 0x52, 0x20, 0x2F, 0xD6, 0xDC, 0xCB, 0xEA, 0x2E, 0x6D, 0x70, 0x34, 0x0D, 0x0A],
                    "STOR 中文路径按 GBK 逐字节编码（周=D6DC 岁=CBEA）")

        let gbkName = "周岁生日 [高清]。mp4".data(using: NameCodec.gbkEncoding) ?? Data()
        assertEqual(gbkName.count, 20, "实测中文名 GBK 字节数")
        assertEqual(Array(gbkName.prefix(4)), [0xD6, 0xDC, 0xCB, 0xEA], "『周岁』GBK 字节")

        // 控制通道解码：GBK 字节 → 中文
        let decoded = FTPControlConnection.decode([0x32, 0x35, 0x30, 0x20, 0xD6, 0xD0], encoding: NameCodec.gbkEncoding)
        assertEqual(decoded, "250 中", "GBK 响应解码")

        assertTrue(NameCodec.isGBKRepresentable("周岁生日 [高清]。mp4"), "实测字符集可 GBK 编码（对齐契约）")

        // MARK: 错误映射（550/530/502/421 规约）

        let e1 = FTPErrorMapper.map(code: 550, text: "No such file or directory.", op: .retr, cmd: "RETR")
        assertTrue(matches(e1) { if case .remoteNotFound = $0 { return true }; return false },
                   "550 not found → remoteNotFound")
        let e2 = FTPErrorMapper.map(code: 550, text: "Permission denied.", op: .retr, cmd: "RETR")
        assertTrue(matches(e2) { if case .permissionDenied = $0 { return true }; return false },
                   "550 denied → permissionDenied")
        let e3 = FTPErrorMapper.map(code: 550, text: "Couldn't create directory", op: .mkd, cmd: "MKD")
        assertTrue(matches(e3) { if case .permissionDenied = $0 { return true }; return false },
                   "550 MKD 无关键词 → 写操作按 permissionDenied")
        let e4 = FTPErrorMapper.map(code: 550, text: "Could not create file.", op: .stor, cmd: "STOR")
        assertTrue(matches(e4) { if case .permissionDenied = $0 { return true }; return false },
                   "550 STOR 默认 → permissionDenied")
        let e4b = FTPErrorMapper.map(code: 550, text: "Could not delete file", op: .dele, cmd: "DELE")
        assertTrue(matches(e4b) { if case .ioError = $0 { return true }; return false },
                   "550 DELE 无关键词 → ioError（文件可能还在，不得落 remoteNotFound 致补删误报成功）")
        let e4c = FTPErrorMapper.map(code: 550, text: "No such file or directory.", op: .dele, cmd: "DELE")
        assertTrue(matches(e4c) { if case .remoteNotFound = $0 { return true }; return false },
                   "550 DELE 关键词命中 → remoteNotFound（补删幂等依赖）")
        let e4d = FTPErrorMapper.map(code: 550, text: "File unavailable.", op: .retr, cmd: "RETR")
        assertTrue(matches(e4d) { if case .remoteNotFound = $0 { return true }; return false },
                   "550 读路径默认仍 remoteNotFound（不受 DELE 分支影响）")
        let e4e = FTPErrorMapper.map(code: 450, text: "Error deleting file", op: .dele, cmd: "DELE")
        assertTrue(matches(e4e) { if case .ioError = $0 { return true }; return false },
                   "450 DELE（SwiFTP 真机缺失/泛化失败）→ ioError，不得落 connectionFailed 致补删容忍失效")
        let e4f = FTPErrorMapper.map(code: 450, text: "Cannot rename nonexistent file", op: .rnfr, cmd: "RNFR")
        assertTrue(matches(e4f) { if case .ioError = $0 { return true }; return false },
                   "450 RNFR → ioError（与 DELE 同谱）")
        let e4g = FTPErrorMapper.map(code: 450, text: "Some temporary failure", op: .stor, cmd: "STOR")
        assertTrue(matches(e4g) { if case .connectionFailed = $0 { return true }; return false },
                   "450 非删除/改名操作仍 connectionFailed（4xx 谱不变）")
        let e4h = FTPErrorMapper.map(code: 421, text: "bye", op: .dele, cmd: "DELE")
        assertTrue(matches(e4h) { if case .connectionFailed = $0 { return true }; return false },
                   "421 DELE 仍 connectionFailed（断线谱不受 450 分支影响）")
        let e4i = FTPErrorMapper.map(code: 452, text: "Insufficient storage space in system.", op: .stor, cmd: "STOR")
        assertTrue(matches(e4i) { if case .ioError = $0 { return true }; return false },
                   "452 存储空间不足（U 盘满）→ ioError：不是连接失败，不得在重连后被自动重试")
        let e4j = FTPErrorMapper.map(code: 452, text: "Insufficient storage space in system.", op: .retr, cmd: "RETR")
        assertTrue(matches(e4j) { if case .ioError = $0 { return true }; return false }, "452 任何操作都 → ioError")
        let e5 = FTPErrorMapper.map(code: 530, text: "Login incorrect.", op: .auth, cmd: "USER")
        assertTrue(matches(e5) { if case .authFailed = $0 { return true }; return false },
                   "530 → authFailed")
        let e6 = FTPErrorMapper.map(code: 502, text: "Command not implemented.", op: .rest, cmd: "REST")
        assertTrue(matches(e6) { if case .unsupported = $0 { return true }; return false },
                   "502 → unsupported")
        let e7 = FTPErrorMapper.map(code: 421, text: "Service not available.", op: .noop, cmd: "NOOP")
        assertTrue(matches(e7) { if case .connectionFailed = $0 { return true }; return false },
                   "421 → connectionFailed")

        // MARK: 路径工具

        assertEqual(FTPPath.normalize(""), "/", "空路径 → 根")
        assertEqual(FTPPath.normalize("Movies"), "/Movies", "无前导斜杠补全")
        assertEqual(FTPPath.normalize("/Movies/"), "/Movies", "尾斜杠剥离")
        assertEqual(FTPPath.normalize("/"), "/", "根保持")
        assertEqual(FTPPath.join("/", "Movies"), "/Movies", "根下拼接")
        assertEqual(FTPPath.join("/Movies/", "a.mp4"), "/Movies/a.mp4", "子目录拼接")

        // MARK: 响应/数据行切分（CRLF / 裸 LF / 尾行无换行）

        let lines = FTPControlConnection.splitLines(Array("a\r\nbb\r\nccc".utf8), encoding: .utf8)
        assertEqual(lines, ["a", "bb", "ccc"], "CRLF+尾行切分")
        let lines2 = FTPControlConnection.splitLines(Array("x\ny\n".utf8), encoding: .utf8)
        assertEqual(lines2, ["x", "y"], "裸 LF 切分")

        // MARK: 文件指纹（重名判定用：前 min(size,10MB) 字节 md5）

        assertEqual(FileDigest.md5Hex(Data("abc".utf8)), "900150983cd24fb0d6963f7d28e17f72", "MD5 已知向量")
        assertEqual(FileDigest.md5Hex(Data()), "d41d8cd98f00b204e9800998ecf8427e", "空数据 MD5")
        let tmpDir = NSTemporaryDirectory()
        let fp = URL(fileURLWithPath: tmpDir).appendingPathComponent("mitv-digest-\(UUID().uuidString).bin")
        try! Data([0x41, 0x42, 0x43, 0x44]).write(to: fp) // "ABCD"
        assertEqual(FileDigest.fingerprint(url: fp, fileSize: 4)?.hex, FileDigest.md5Hex(Data("ABCD".utf8)),
                    "小文件指纹=全文件 md5")
        assertEqual(FileDigest.fingerprint(url: fp, fileSize: 4)?.prefixLen, 4, "前缀长度=文件大小")
        try! Data(repeating: 0x5A, count: 64).write(to: fp)
        let half = FileDigest.fingerprint(url: fp, fileSize: 64)
        assertEqual(half?.prefixLen, 64, "小文件前缀=全文件")
        let over = FileDigest.fingerprint(url: fp, fileSize: FileDigest.prefixLimit * 2)
        assertTrue(over == nil, "声称大小超过实际文件 → nil（IO 异常保护）")

        // 大文件路径：真实 12MB 内容 → 指纹恰为前 10MB 的 md5
        let big = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mitv-digest-big-\(UUID().uuidString).bin")
        try! Data(repeating: 0x5A, count: 12 * 1024 * 1024).write(to: big)
        let bigFP = FileDigest.fingerprint(url: big, fileSize: 12 * 1024 * 1024)
        assertEqual(bigFP?.prefixLen, FileDigest.prefixLimit, "大文件前缀=10MB 上限")
        let bigHead = FileDigest.readPrefix(at: big, maxBytes: FileDigest.prefixLimit)
        assertEqual(bigFP?.hex, bigHead.map { FileDigest.md5Hex($0) }, "大文件指纹=前 10MB 的 md5")
        try? FileManager.default.removeItem(at: big)

        let missing = FileDigest.fingerprint(url: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), fileSize: 100)
        assertTrue(missing == nil, "文件不存在 → nil")
        try? FileManager.default.removeItem(at: fp)
    }

    /// EngineError 带关联值无法 ==，用模式匹配判定
    private static func matches(_ e: Error, _ test: (EngineError) -> Bool) -> Bool {
        guard let engineError = e as? EngineError else { return false }
        return test(engineError)
    }
}
