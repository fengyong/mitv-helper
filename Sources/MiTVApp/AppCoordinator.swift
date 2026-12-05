import AppKit
import Foundation

/// 中央协调器：装配窗口三态、服务层、心跳黄条、toast/确认浮层/向导/设置。
/// 永不弹错误对话框——连接问题只用黄条与胶囊表达。
final class AppCoordinator: NSObject {

    // MARK: - 服务

    let store = TVStore()
    let staging = StagingStore()
    let picks = PickService()

    lazy var queue = QueueService(
        engineProvider: { EngineHolder.shared.engine() },
        endpointProvider: { [weak self] in self?.store.endpoint },
        capabilitiesProvider: { [weak self] in self?.store.capabilities },
        persistenceDirectory: TVStore.defaultDirectory(),
        concurrency: UserDefaults.standard.integer(forKey: "concurrency") == 0
            ? 2 : UserDefaults.standard.integer(forKey: "concurrency"))

    lazy var heartbeat = HeartbeatService(
        engineProvider: { EngineHolder.shared.engine() },
        endpointProvider: { [weak self] in self?.store.endpoint })

    lazy var files = TVFileService(
        engineProvider: { EngineHolder.shared.engine() },
        endpointProvider: { [weak self] in self?.store.endpoint },
        capabilitiesProvider: { [weak self] in self?.store.capabilities })

    // MARK: - 视图

    let window = AppCoordinator.buildWindow()
    private let rootDrop = RootDropView()
    private let header: HeaderBar
    private let banner = BannerView()
    private let content = NSView()
    private let statusBar = StatusBarView()
    private let toastHost = ToastHostView()

    private lazy var emptyView = EmptyStateView(
        onPickPhotos: { [weak self] in self?.openPhotoPicker() },
        onPickFiles: { [weak self] in self?.openFilePicker() })
    private lazy var queueView = QueueView(coordinator: self)
    private lazy var browserView = TVBrowserView(coordinator: self)

    enum Mode { case home, browser }
    private(set) var mode: Mode = .home
    private var heartbeatStatus: HeartbeatService.Status = .off
    private var connecting = false
    private var yellowBannerUp = false
    private var photoPicker: PhotoPickerController?
    private var locationPicker: DirPickerController?
    private var onboarding: OnboardingOverlay?
    var confirmOverlay: ConfirmOverlay? // 冒烟自动化需要访问；正常流程不受影响
    private var settingsController: SettingsController?
    /// 「删除前先下载」的批次登记：batchId → (待删文件, 完成回调)。整批取回成功后才执行删除
    private var pendingDeleteBatches: [String: (files: [FTPFileEntry], after: () -> Void)] = [:]
    /// 正在执行删除的批次（防止重连补删与完成回调重复触发同一批删除）
    private var deletingBatches: Set<String> = []
    /// 未连接时拖入的文件：先记下，连上后自动入队（旧实现直接丢弃，用户白拖一趟）
    private var pendingDropURLs: [URL] = []

    // MARK: 启动没连上时的自动重连

    /// 本次会话是否已成功连过：此后掉线由心跳接管退避重连，这里不再插手
    private var heartbeatOwnsConnection = false
    /// 启动自动重连在途（正在退避等待下一次重试，或正在重试）
    private var autoReconnect = false
    private var reconnectAttempt = 0
    private var reconnectWork: DispatchWorkItem?
    /// 与心跳同一套退避节奏（5s/15s/30s/60s/120s 封顶）
    private static let reconnectDelays: [TimeInterval] = [5, 15, 30, 60, 120]

    // MARK: 「删除前先下载」持久化（退出重启后批次完成仍要执行删除，否则用户意图丢失）

    private struct PendingDeleteEntry: Codable { var path: String; var name: String; var size: Int64 }
    private var pendingDeleteFile: URL { TVStore.defaultDirectory().appendingPathComponent("pending-deletes.json") }

    private func savePendingDeletes() {
        let map = pendingDeleteBatches.mapValues { pair in
            pair.files.map { PendingDeleteEntry(path: $0.path, name: $0.name, size: $0.size ?? 0) }
        }
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: pendingDeleteFile, options: .atomic)
        }
    }

    private func loadPendingDeletes() {
        guard let data = try? Data(contentsOf: pendingDeleteFile),
              let map = try? JSONDecoder().decode([String: [PendingDeleteEntry]].self, from: data) else { return }
        // 队列里已不存在的批次（取消/清空后退出）直接作废，避免永久残留
        let liveBatchIds = Set(queue.snapshot().compactMap { $0.batchId })
        for (batchId, entries) in map where liveBatchIds.contains(batchId) {
            let files = entries.map { FTPFileEntry(path: $0.path, name: $0.name, isDirectory: false, size: $0.size) }
            pendingDeleteBatches[batchId] = (files, {})
        }
        savePendingDeletes()
    }

    /// 确认浮层/首连向导是否在场（浏览器键盘监听据此让路，review D4）
    var hasModalOverlay: Bool { onboarding != nil || confirmOverlay != nil }

    /// 是否还有未完成的传输（关窗不退出据此判断）
    var hasActiveTransfers: Bool { queue.snapshot().contains { !$0.phase.isTerminal } }

    // MARK: - Init

    override init() {
        header = HeaderBar()
        super.init()
        assembleWindow()
        header.onNav = { [weak self] nav in self?.handleNav(nav) }
        header.onCapsuleTap = { [weak self] in self?.capsuleTapped() }
        header.onLocationTap = { [weak self] in self?.openLocationPicker() }
        header.onSettingsTap = { [weak self] in self?.openSettings() }
    }

    private static func buildWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "MiTV Helper"
        w.minSize = NSSize(width: 720, height: 480)
        w.titlebarAppearsTransparent = true
        w.center()
        return w
    }

    private func assembleWindow() {
        rootDrop.frame = NSRect(x: 0, y: 0, width: 880, height: 560)
        rootDrop.autoresizingMask = [.width, .height]
        window.contentView = rootDrop

        header.translatesAutoresizingMaskIntoConstraints = false
        banner.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        toastHost.translatesAutoresizingMaskIntoConstraints = false
        rootDrop.addSubview(header)
        rootDrop.addSubview(banner)
        rootDrop.addSubview(content)
        rootDrop.addSubview(statusBar)
        rootDrop.addSubview(toastHost)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: rootDrop.topAnchor),
            header.leadingAnchor.constraint(equalTo: rootDrop.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: rootDrop.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 54),

            banner.topAnchor.constraint(equalTo: header.bottomAnchor),
            banner.leadingAnchor.constraint(equalTo: rootDrop.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: rootDrop.trailingAnchor),

            content.topAnchor.constraint(equalTo: banner.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: rootDrop.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: rootDrop.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: rootDrop.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: rootDrop.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: rootDrop.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 30),

            toastHost.leadingAnchor.constraint(equalTo: rootDrop.leadingAnchor),
            toastHost.trailingAnchor.constraint(equalTo: rootDrop.trailingAnchor),
            toastHost.topAnchor.constraint(equalTo: banner.bottomAnchor),
            toastHost.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
        ])

        rootDrop.onFilesDropped = { [weak self] urls in
            self?.enqueueFileURLs(urls)
        }
    }

    // MARK: - 启动

    func startup() {
        UserDefaults.standard.register(defaults: [
            "useMockEngine": false,
            "notifyOnComplete": true,
            "soundOnComplete": true,
            "concurrency": 2,
        ])

        queue.onChanged = { [weak self] in self?.handleQueueChanged() }
        queue.onBatchCompleted = { [weak self] batchId, ok, bad in
            self?.handleBatchCompleted(batchId: batchId, ok: ok, bad: bad)
        }
        // 存放位置（设计稿 v2 §6.1/§6.3）：全局指定目录注入队列；失效降级回根目录后告知（D6，
        // 每批至多一次由 QueueService 去重）
        queue.targetDirProvider = { [weak self] in self?.store.state.customUploadDir }
        queue.onUploadFallback = { [weak self] _, _ in
            self?.showToast("指定的位置已不在电视上，文件已放到电视根目录")
        }
        // 暂存副本随队列条目走：条目清空/移除后，图库导出的那份副本再无用途（图库始终有原件）
        queue.onItemsRemoved = { [weak self] items in
            self?.staging.discard(items.map { $0.localPath })
        }
        // 启动清扫暂存区：上次会话遗留的孤儿副本 + 已完成项的副本（已送达电视）。
        // 未终结项（排队/暂停/失败/取消）引用的副本保留——重启续传/失败重试还要用
        staging.purgeOrphans(keeping: Set(queue.snapshot().filter { $0.phase != .completed }.map { $0.localPath }))
        loadPendingDeletes()
        heartbeat.onStatus = { [weak self] status in self?.handleHeartbeat(status) }

        showState(emptyView)
        showWindow()
        refreshHeader()
        updateStatusBar() // 启动即渲染状态栏（构建号从首帧可见，不等连接完成）

        if let endpoint = store.endpoint, store.state.onboardingDone {
            // 首次连上之前一切传输等待：启动那几秒里拖入的文件不得抢在探测前面，
            // 对着离线的电视逐个等满超时再判失败（恢复的旧条目在 QueueService.init 里已同样挂起）
            queue.autoPauseForDisconnect()
            connect(endpoint: endpoint, silent: true)
        } else {
            showOnboarding()
        }
        if queue.snapshot().isEmpty == false {
            showState(queueView)
            queueView.reload()
        }
        runSmokeHooksIfNeeded()
    }

    /// 退出前：停调度 + 强制原子写队列（重启后断点续传）
    func prepareForTermination() {
        cancelAutoReconnect()
        heartbeat.stop()
        queue.suspendForShutdown()
    }

    // MARK: - 冒烟辅助（GUI 自动化受限时用环境变量驱动；不影响正常使用）

    private func runSmokeHooksIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        // 快照钩子独立于其他钩子（仅冒烟验证用，不影响正常使用）
        if let snapPath = env["MITV_SNAPSHOT"] {
            let delay = Double(env["MITV_SNAPSHOT_DELAY"] ?? "3.0") ?? 3.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.writeSnapshot(to: snapPath)
                self?.prepareForTermination()
                exit(0)
            }
        }
        if let files = env["MITV_AUTO_ENQUEUE"], !files.isEmpty {
            let urls = files.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.enqueueFileURLs(urls)
            }
        }
        if env["MITV_AUTO_DROP"] == "1" {
            (EngineHolder.shared.engine() as? MockEngine)?.failNextPingCount = 3
        }
        guard let auto = env["MITV_AUTO"] else { return }
        if auto == "picker" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.openPhotoPicker()
            }
        }
        if auto == "location" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.openLocationPicker()
            }
        }
        if auto == "settings" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.openSettings()
            }
        }
        if auto == "browser" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.setMode(.browser)
                if let sel = env["MITV_AUTO_SEL"], let n = Int(sel), n > 0 {
                    self?.browserView.smokeSelectFirstFiles(n)
                }
                if env["MITV_AUTO_CONFIRM"] == "1" {
                    self?.browserView.smokeConfirmSelected()
                }
                if env["MITV_AUTO_ENTER"] == "1" {
                    self?.browserView.smokeEnterFirstDirectory()
                }
            }
        }
        if auto == "browser" {
            if env["MITV_AUTO_DELETE"] == "1" {
                self.browserView.smokeDeleteFirstFile()
            }
        }
        if auto == "queue" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.setMode(.home)
            }
        }
    }

    /// 离屏渲染窗口内容为 PNG（不依赖屏幕录制权限）；主窗口有 sheet 时一并渲染（sheet 是独立窗口）
    private func writeSnapshot(to path: String) {
        if let content = window.contentView, let png = Self.renderPNG(view: content) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
        for w in NSApp.windows where w.sheetParent === window {
            guard let content = w.contentView, let png = Self.renderPNG(view: content) else { continue }
            let sheetPath = path + ".sheet.png"
            try? png.write(to: URL(fileURLWithPath: sheetPath))
        }
    }

    private static func renderPNG(view: NSView) -> Data? {
        let scale: CGFloat = 2
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 状态切换（三态容器）

    private func showState(_ view: NSView) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.allowsImplicitAnimation = true
            for sub in content.subviews { sub.removeFromSuperview() }
            view.frame = content.bounds
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }, completionHandler: nil)
    }

    private func handleNav(_ nav: HeaderBar.Nav) {
        switch nav {
        case .photos: openPhotoPicker()
        case .videos: openFilePicker()
        case .tv: setMode(.browser)
        }
    }

    private func capsuleTapped() {
        // 正在连接时重复点击不再走 connect（它会被 connecting 守卫弹回 (false, nil)，
        // 旧实现把这当成失败弹「还是连不上」误导用户）
        guard !connecting else { return }
        if store.endpoint == nil || !store.state.onboardingDone {
            showOnboarding()
        } else if autoReconnect {
            // 启动自动重连在途（心跳尚未接管，不能走 checkNow）：退避等待中点一下立刻重试；
            // 正在重试途中则忽略
            if reconnectWork != nil {
                reconnectWork?.cancel()
                reconnectWork = nil
                if let ep = store.endpoint { connect(endpoint: ep) }
            }
        } else if case .lost = heartbeatStatus {
            heartbeat.checkNow()
        } else if heartbeatStatus == .off, let ep = store.endpoint {
            // 启动探测失败等场景（心跳未运行）：手动重连一次
            header.capsule.setLook(.connecting, "正在连接电视…")
            connect(endpoint: ep) { [weak self] ok, error in
                if !ok {
                    self?.showToast("还是连不上：\(error ?? "请确认电视上的「远程管理」还开着")")
                }
            }
        }
    }

    func setMode(_ newMode: Mode) {
        switch newMode {
        case .browser:
            guard store.endpoint != nil, store.state.onboardingDone else {
                showOnboarding()
                return
            }
            mode = .browser
            header.highlightNav(.tv)
            showState(browserView)
            browserView.reloadIfNeeded()
        case .home:
            mode = .home
            header.highlightNav(.photos)
            if queue.snapshot().isEmpty {
                showState(emptyView)
            } else {
                showState(queueView)
                queueView.reload()
            }
        }
        updateStatusBar()
    }

    private func handleQueueChanged() {
        abandonOrphanedPendingDeletes()
        if mode == .home {
            let has = queue.snapshot().isEmpty == false
            let current = content.subviews.first
            if has && (current === emptyView) {
                showState(queueView)
            } else if !has && (current === queueView) {
                showState(emptyView)
            } else if has && current === queueView {
                queueView.reload()
            }
        }
        updateStatusBar()
    }

    private func updateStatusBar() {
        let items = queue.snapshot()
        let busy = items.filter { $0.phase == .connecting || $0.phase == .running }
        let queued = items.filter { $0.phase == .queued }
        let speed = busy.reduce(0.0) { $0 + $1.bytesPerSecond }
        // 状态栏右侧常显构建号，一眼确认当前运行的是哪次 build
        let buildTag = "build \(appBuildNumber)"
        let right = queued.isEmpty ? buildTag : "\(buildTag) · 排队 \(queued.count) 项"
        if !busy.isEmpty {
            let totalLeft = busy.reduce(Int64(0)) { $0 + max(0, ($1.sizeBytes - $1.bytes)) }
            let ups = busy.filter { $0.direction == .upload }.count
            let verb = ups == busy.count ? "正在发送" : (ups == 0 ? "正在取回" : "正在传输")
            var text = "\(verb) \(busy.count) 项"
            if let eta = Fmt.eta(totalLeft, bps: speed) { text += " · \(eta)" }
            statusBar.set(left: text, right: right)
        } else if heartbeatStatus == .connected {
            statusBar.set(left: "就绪 · 电视已连接", right: right)
        } else if case .lost = heartbeatStatus {
            statusBar.set(left: "电视连接不上 · 正在等待重连", right: right)
        } else {
            statusBar.set(left: "就绪", right: right)
        }
    }

    // MARK: - 连接流程

    func connect(endpoint: FTPEndpoint, name: String? = nil, silent: Bool = false,
                 completion: ((Bool, String?) -> Void)? = nil) {
        guard !connecting else { completion?(false, nil); return }
        connecting = true
        header.capsule.setLook(.connecting, "正在连接电视…")
        EngineHolder.shared.engine().probeCapabilities(endpoint) { [weak self] result in
            guard let self = self else { return }
            self.connecting = false
            switch result {
            case .success(let caps):
                // 连上了：启动自动重连收尾。黄条、断线暂停的恢复由心跳 .connected 的状态变更统一处理
                // （首次 .off → .connected 必然触发 handleHeartbeat）
                cancelAutoReconnect()
                heartbeatOwnsConnection = true
                self.store.update {
                    $0.endpoint = endpoint
                    $0.capabilities = caps
                    if let n = name, !n.isEmpty { $0.tvName = n }
                    $0.onboardingDone = true
                }
                self.heartbeatStatus = .connected
                self.heartbeat.start()
                // 连接就绪：放行启动恢复的等待项 + 恢复断线暂停 + 自动重试连接类失败项
                // （启动时队列已按「等待连接」挂起，不与能力探测并发抢连接，review A1/A2）
                self.queue.connectionReady()
                self.refreshHeader()
                self.updateStatusBar()
                if !silent { self.showToast("已连接电视") }
                if !self.pendingDropURLs.isEmpty {
                    let urls = self.pendingDropURLs
                    self.pendingDropURLs = []
                    self.enqueueFileURLs(urls)
                }
                self.catchUpPendingDeletes()
                completion?(true, nil)
            case .failure(let error):
                if onboarding == nil, !heartbeatOwnsConnection,
                   store.endpoint != nil, store.state.onboardingDone {
                    // 已配过电视、还没连上过：进入自动重连（黄条 + 退避重试 + 队列挂起）
                    scheduleAutoReconnect()
                } else if !heartbeatOwnsConnection {
                    // 首次向导里连不上：用户正在手动重试，不叠加后台自动重连。
                    // （心跳已接管时状态归心跳，这里不动）
                    self.heartbeatStatus = .off
                }
                self.refreshHeader()
                self.updateStatusBar()
                completion?(false, error.localizedDescription)
            }
        }
    }

    /// 启动时没连上电视：进入「黄条 + 退避重试 + 队列挂起」。
    /// 心跳只在首连成功后才接管掉线重连，在那之前没有任何东西会再试——旧实现停在
    /// 「连接不上 · 点此重连」不再动，这期间拖入的文件还会逐个等满超时判失败
    /// （上轮 A1 只兜住了启动恢复的旧条目，没兜住启动后新拖入的）
    private func scheduleAutoReconnect() {
        guard reconnectWork == nil, !connecting, store.endpoint != nil else { return }
        autoReconnect = true
        let delay = Self.reconnectDelays[min(reconnectAttempt, Self.reconnectDelays.count - 1)]
        reconnectAttempt += 1
        // 未连接期间的外观与队列状态：黄条 + 胶囊「正在重试（第 N 次）」+ 队列挂起（新入队项等待连接）
        self.heartbeatStatus = .lost(attempt: reconnectAttempt)
        self.yellowBannerUp = true
        self.banner.show("电视连接不上 · 正在重试（第 \(reconnectAttempt) 次）… 文件已自动暂停")
        self.queue.autoPauseForDisconnect()
        self.refreshHeader()
        self.updateStatusBar()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.reconnectWork = nil
            guard let endpoint = self.store.endpoint else { return }
            self.connect(endpoint: endpoint, silent: true)
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 结束启动自动重连（连上 / 向导接管 / 退出）。返回它此前是否在途
    @discardableResult
    private func cancelAutoReconnect() -> Bool {
        let wasActive = autoReconnect
        autoReconnect = false
        reconnectAttempt = 0
        reconnectWork?.cancel()
        reconnectWork = nil
        return wasActive
    }

    /// 向导关闭后若仍未连上（已配过电视、心跳还没接管）→ 回到自动重连
    private func resumeAutoReconnectIfNeeded() {
        guard onboarding == nil, !heartbeatOwnsConnection, heartbeatStatus != .connected,
              store.endpoint != nil, store.state.onboardingDone else { return }
        scheduleAutoReconnect()
    }

    private func handleHeartbeat(_ status: HeartbeatService.Status) {
        heartbeatStatus = status
        switch status {
        case .connected:
            if yellowBannerUp {
                yellowBannerUp = false
                banner.hide()
                queue.autoResumeAfterReconnect()
                showToast("电视已重新连接")
                // 断线期间失败的缩略图允许重试；浏览页停在错误空态的目录自动重读
                files.resetThumbnailFailures()
                if mode == .browser { browserView.reloadAfterReconnect() }
            }
            // 心跳自动重连也是「下次连接」：删除失败保留的登记必须在这里续删，
            // 否则 toast 承诺的自动重试只在重启/手动重连时兑现
            catchUpPendingDeletes()
        case .lost(let attempt):
            yellowBannerUp = true
            banner.show("电视连接不上 · 正在重试（第 \(attempt) 次）… 文件已自动暂停")
            queue.autoPauseForDisconnect()
        case .off:
            if yellowBannerUp { yellowBannerUp = false; banner.hide() }
        }
        refreshHeader()
        updateStatusBar()
    }

    private func refreshHeader() {
        let name = store.state.tvName ?? "电视"
        switch heartbeatStatus {
        case .connected:
            header.capsule.setLook(.connected, "\(name) · 已连接")
        case .lost(let attempt):
            header.capsule.setLook(.lost, "\(name) · 连接不上，正在重试（第 \(attempt) 次）")
        case .off:
            header.capsule.setLook(.off, store.endpoint == nil ? "未连接电视 · 点此连接" : "\(name) · 连接不上 · 点此重连")
        }
        header.locationChip.setTarget(store.state.customUploadDir)
    }

    // MARK: - 入队

    func enqueueFilePaths(_ paths: [String]) {
        enqueueFileURLs(paths.map { URL(fileURLWithPath: $0) })
    }

    func enqueueFileURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // 与文件面板同路径：文件夹递归展开成媒体文件（否则整夹拖入会被当 .other 全部忽略）
        var expanded: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                expanded.append(contentsOf: PickService.expandFolder(url))
            } else {
                expanded.append(url)
            }
        }
        let result = PickService.filterMedia(expanded)
        guard !result.media.isEmpty else {
            showToast(expanded.count != urls.count ? "文件夹里没有可发送的照片或视频" : "这些文件不是照片或视频")
            return
        }
        guard store.endpoint != nil, store.state.onboardingDone else {
            // 追加而非覆盖：连上之前连续拖两次，前一次的待发清单不能被后一次冲掉
            pendingDropURLs.append(contentsOf: urls)
            showToast("先连接电视，连上后自动发送这些文件")
            showOnboarding()
            return
        }
        if result.ignored > 0 { showToast("已忽略 \(result.ignored) 个不支持的项目") }
        queue.addUploads(result.media)
        announceTargetIfCustom(count: result.media.count)
        setMode(.home)
    }

    /// 照片选择器导出完成 → 入队
    func enqueueStaged(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        queue.addUploads(urls)
        announceTargetIfCustom(count: urls.count)
        setMode(.home)
    }

    // MARK: - 存放位置（chip 与设置页共用入口，设计稿 v2 §5.1/§5.5/D7）

    /// 打开「选择存放位置」弹窗。未连接拦截（设计稿 §6.4）
    func openLocationPicker() {
        guard store.endpoint != nil, store.state.onboardingDone else {
            showToast("先连接电视才能选择存放位置")
            return
        }
        guard locationPicker == nil else { return }
        let picker = DirPickerController(coordinator: self)
        picker.onPicked = { [weak self] dir in
            guard let self = self else { return }
            self.locationPicker = nil
            self.applyUploadTarget(dir)
        }
        picker.onClose = { [weak self] in self?.locationPicker = nil }
        locationPicker = picker
        picker.present(asSheetOf: window)
    }

    /// 应用选择结果并刷新 chip：nil = 恢复智能分类；非 nil = 指定目录（记录最近使用供快切）
    func applyUploadTarget(_ dir: String?) {
        if let dir = dir {
            store.setUploadTarget(dir)
            store.recordRecentUploadDir(dir)
            showToast("已指定存放位置：\(targetDisplayPath(dir))")
        } else {
            store.setUploadTarget(nil)
            showToast("已恢复智能分类")
        }
        refreshHeader()
    }

    /// 界面显示名：去开头斜杠的完整层级（与队列卡片同源）；根目录叫「电视根目录」
    func targetDisplayPath(_ dir: String) -> String {
        dir == "/" ? "电视根目录" : String(dir.dropFirst())
    }

    /// 指定模式入队落点提示（设计稿 v2 §6.2/D3）：全局指定模式是常驻隐藏状态，chip 可见 ≠ 后果可见，
    /// 动作时刻报落点消除「照片悄悄进了电视剧目录」式惊讶；智能分类维持现状不加噪
    private func announceTargetIfCustom(count: Int) {
        guard let dir = store.state.customUploadDir else { return }
        showToast("\(count) 个文件即将存到 \(targetDisplayPath(dir))")
    }

    private func handleBatchCompleted(batchId: String, ok: Int, bad: Int) {
        // 「删除前先下载」的批次：整批取回成功才执行删除；有失败则保留登记，
        // 重试取回成功后完成回调会再次触发（QueueService 重试时重新武装批次通知）
        if let pending = pendingDeleteBatches[batchId] {
            if bad == 0 {
                runPendingDelete(batchId: batchId, tolerateMissing: false)
            } else {
                showToast("取回没有全部成功，已暂停删除 · 重试取回成功后会自动继续删除")
                pending.after()
            }
            return
        }
        let isDownload = queue.snapshot().first { $0.batchId == batchId }?.direction == .download
        if ok > 0 {
            // 电视写 U 盘是异步刷写：传完立刻播放/拔盘可能读到未落盘的空文件（实测 0 字节）
            showToast(isDownload ? "已把 \(ok) 个文件取回到本地" : "已把 \(ok) 个文件送到电视 · 稍等片刻再播放或拔盘")
            if UserDefaults.standard.bool(forKey: "soundOnComplete") {
                NSSound(named: NSSound.Name("Glass"))?.play()
            }
            if UserDefaults.standard.bool(forKey: "notifyOnComplete") {
                let body = isDownload ? "\(ok) 个文件已保存到本地" : "\(ok) 个文件已送到电视"
                postSystemNotification(title: isDownload ? "取回完成" : "发送完成", body: body)
            }
            NSApp.requestUserAttention(.informationalRequest)
            bounceWindow()
        }
        if bad > 0 {
            showToast(isDownload ? "有 \(bad) 个文件取回失败，可在列表里重试" : "有 \(bad) 个文件发送失败，可在列表里重试")
        }
    }

    private func bounceWindow() {
        let frame = window.frame
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            window.animator().setFrame(frame.offsetBy(dx: 0, dy: 12), display: false)
        }, completionHandler: { [weak self] in
            guard let self = self else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                self.window.animator().setFrame(frame, display: true)
            }
        })
    }

    func postSystemNotification(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = NSUserNotificationCenter.default
        let note = NSUserNotification()
        note.title = title
        note.informativeText = body
        center.deliver(note)
    }

    // MARK: - Toast

    func showToast(_ text: String, undo: (() -> Void)? = nil) {
        let toast = ToastView(text: text, actionTitle: undo == nil ? nil : "撤销", action: undo)
        toastHost.show(toast, in: toastHost.bounds) // 自动退场时长由宿主按有无撤销统一管理
    }

    // MARK: - 各入口

    func openPhotoPicker() {
        guard store.endpoint != nil, store.state.onboardingDone else { showOnboarding(); return }
        if photoPicker != nil { return }
        let picker = PhotoPickerController(onDone: { [weak self] staged in
            self?.enqueueStaged(staged)
            self?.photoPicker = nil
        }, onClose: { [weak self] in
            self?.photoPicker = nil
        })
        photoPicker = picker
        picker.present(asSheetOf: window)
    }

    func openFilePicker() {
        guard store.endpoint != nil, store.state.onboardingDone else { showOnboarding(); return }
        picks.chooseMedia(on: window) { [weak self] media, ignored in
            guard let self = self else { return }
            if !media.isEmpty {
                self.queue.addUploads(media)
                self.announceTargetIfCustom(count: media.count)
                self.setMode(.home)
            }
            if ignored > 0 { self.showToast("已忽略 \(ignored) 个不支持的项目") }
        }
    }

    func showOnboarding() {
        guard onboarding == nil else { return }
        // 向导在场 = 用户亲手驱动连接：暂停后台自动重连（否则后台重试会和向导里的「连接」
        // 抢同一次连接流程），它留下的黄条与「重试中」外观一并收起
        if cancelAutoReconnect() {
            if yellowBannerUp { yellowBannerUp = false; banner.hide() }
            if !heartbeatOwnsConnection { heartbeatStatus = .off }
            refreshHeader()
        }
        let overlay = OnboardingOverlay(coordinator: self)
        onboarding = overlay
        overlay.present(in: rootDrop) { [weak self] in
            self?.onboarding = nil
            // 向导关了还没连上（已配过电视）→ 回到自动重连
            self?.resumeAutoReconnectIfNeeded()
        }
    }

    func openSettings() {
        guard settingsController == nil else { return }
        let s = SettingsController(coordinator: self)
        settingsController = s
        s.present(asSheetOf: window) { [weak self] in
            self?.settingsController = nil
        }
    }

    /// 删除确认浮层（直删/不支持 两种文案）
    func confirmDelete(_ entries: [FTPFileEntry], completion: @escaping () -> Void) {
        let strategy = files.currentStrategy()
        let overlay = ConfirmOverlay.show(entries: entries, strategy: strategy, in: rootDrop) { [weak self] downloadFirst in
            guard let self = self else { return }
            self.performDelete(entries, downloadFirst: downloadFirst, after: completion)
        }
        overlay.dismissCompletion = { [weak self] in self?.confirmOverlay = nil }
        confirmOverlay = overlay
    }

    private func performDelete(_ entries: [FTPFileEntry], downloadFirst: Bool, after: @escaping () -> Void) {
        let filesToDelete = entries.filter { !$0.isDirectory }
        guard !filesToDelete.isEmpty else { after(); return }

        if downloadFirst {
            // 降级兜底：先把文件全部取回本地，整批取回成功后才真正删除（失败则中止，不再先删后赌）
            picks.chooseFolder(on: window) { [weak self] dir in
                guard let self = self, let dir = dir else { after(); return }
                let items = self.queue.addDownloads(filesToDelete, toDirectory: dir)
                guard let batchId = items.first?.batchId else { after(); return }
                self.pendingDeleteBatches[batchId] = (filesToDelete, after)
                self.savePendingDeletes()
                self.setMode(.home)
                self.showToast("先把 \(items.count) 项取回本地 · 全部成功后才会删除")
            }
            return
        }
        deleteRemote(filesToDelete, after: after)
    }

    private func deleteRemote(_ filesToDelete: [FTPFileEntry], tolerateMissing: Bool = false,
                              after: @escaping () -> Void, onFullyDeleted: (() -> Void)? = nil) {
        let total = filesToDelete.count
        showToast("正在移除 \(total) 项…")
        // 长列表删除每项一个连接往返，没有进度会像卡死：节流更新进度（review B3）
        var lastProgressAt = Date.distantPast
        files.deleteEntries(filesToDelete, tolerateMissing: tolerateMissing, progress: { [weak self] done, total, _ in
            guard let self = self, total > 3, done > 0, done < total else { return }
            let now = Date()
            guard now.timeIntervalSince(lastProgressAt) >= 1.0 else { return }
            lastProgressAt = now
            self.showToast("正在移除 \(done)/\(total) 项…")
        }) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let outcome):
                if outcome.failedNames.isEmpty {
                    self.showToast("已永久删除 \(outcome.deletedCount) 项")
                    onFullyDeleted?()
                } else if outcome.deletedCount > 0 {
                    self.showToast("已永久删除 \(outcome.deletedCount) 项 · \(outcome.failedNames.count) 项没有成功")
                } else {
                    self.showToast("删除没有完成：\(outcome.failedNames.joined(separator: "、"))")
                }
            case .failure(let error):
                self.showToast("删除没有完成：\(error.localizedDescription)")
            }
            after()
        }
    }

    /// 执行「删除前先下载」的删除。登记保留到全部删成功才移除：
    /// 删除中途进程被杀，重启后凭登记补删（已删掉的项 tolerateMissing 容忍）
    private func runPendingDelete(batchId: String, tolerateMissing: Bool) {
        guard let pending = pendingDeleteBatches[batchId], !deletingBatches.contains(batchId) else { return }
        deletingBatches.insert(batchId)
        deleteRemote(pending.files, tolerateMissing: tolerateMissing, after: { [weak self] in
            guard let self = self else { return }
            self.deletingBatches.remove(batchId)
            self.abandonOrphanedPendingDeletes()
            if self.pendingDeleteBatches[batchId] != nil {
                self.showToast("还有文件没有删掉 · 下次连接电视后会自动重试")
            }
            pending.after()
        }, onFullyDeleted: { [weak self] in
            guard let self = self else { return }
            self.pendingDeleteBatches.removeValue(forKey: batchId)
            self.savePendingDeletes()
        })
    }

    /// 连接成功后补删：重启前已整批取回成功的批次，重启后不会再触发 onBatchCompleted
    /// （全终态批次的完成通知在 init 时已预置），必须在这里主动续删，否则删除意图永久丢失
    private func catchUpPendingDeletes() {
        let snapshot = queue.snapshot()
        for batchId in Array(pendingDeleteBatches.keys) {
            let members = snapshot.filter { $0.batchId == batchId }
            guard !members.isEmpty, members.allSatisfy({ $0.phase == .completed }) else { continue }
            runPendingDelete(batchId: batchId, tolerateMissing: true)
        }
    }

    /// 清空已完成/单项移除把在册批次的成员清光 → 视为用户放弃删除：显式摘登记 + 告知。
    /// 不许静默作废（toast 承诺过自动重试）；也不许对空成员执行删除——
    /// 「取回全部成功」这条数据安全前提已无法验证
    private func abandonOrphanedPendingDeletes() {
        guard !pendingDeleteBatches.isEmpty else { return }
        let snapshot = queue.snapshot()
        for batchId in Array(pendingDeleteBatches.keys) {
            guard !deletingBatches.contains(batchId),
                  !snapshot.contains(where: { $0.batchId == batchId }),
                  let pending = pendingDeleteBatches.removeValue(forKey: batchId) else { continue }
            savePendingDeletes()
            showToast("已放弃删除 \(pending.files.count) 项 · 文件仍留在电视上")
        }
    }

    // MARK: - 浏览态下载

    /// 浏览页「上传到这里」（设计稿 v2 §5.3）：以当前浏览目录为批级目标入队，**不修改**全局存放位置。
    /// D5：首版不接照片图库入口——组合路径「chip 设指定 + 主页从照片图库挑选」已覆盖能力
    func uploadHere(at dir: String) {
        picks.chooseMedia(on: window) { [weak self] media, ignored in
            guard let self = self else { return }
            if ignored > 0 { self.showToast("已忽略 \(ignored) 个不支持的项目") }
            guard !media.isEmpty else { return }
            self.queue.addUploads(media, targetDir: dir)
            self.setMode(.home)
            self.showToast("\(media.count) 个文件即将存到 \(self.targetDisplayPath(dir))")
        }
    }

    func downloadEntries(_ entries: [FTPFileEntry], completion: ((Bool) -> Void)? = nil) {
        guard !entries.isEmpty else { completion?(false); return }
        picks.chooseFolder(on: window) { [weak self] dir in
            guard let self = self, let dir = dir else { completion?(false); return }
            self.queue.addDownloads(entries, toDirectory: dir)
            self.setMode(.home)
            self.showToast("已加入取回队列 \(entries.count) 项")
            completion?(true)
        }
    }
}
