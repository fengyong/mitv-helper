import AppKit
import Foundation

/// 照片/视频导出暂存区：照片库导出的原文件先落到这里，再进入上传队列。
///
/// 回收策略（照片图库始终保有原件，这里的每一份都是可再生的副本，不该永久堆积）：
/// - 队列条目离开队列（清空已完成 / 移除）→ 副本随之回收
/// - 每次启动清扫：不被任何队列项引用的孤儿副本 + 只被「已完成」项引用的副本
///   （已送达电视；条目留在列表里只为展示，下次启动即回收）
/// - 导出中途取消 → 已导出的副本当场回收
/// - 未终结项（排队/传输/暂停/失败/取消）引用的副本一律保留：失败重试还要用
/// 暂存区之外的文件（用户从文件夹挑选/拖入的）永远不碰。
final class StagingStore {

    let root: URL

    init(root: URL? = nil) {
        if let root = root {
            self.root = root
        } else {
            self.root = TVStore.defaultDirectory().appendingPathComponent("Staging", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true, attributes: nil)
    }

    /// 把外部文件（临时导出文件）移入暂存区，重名自动顺延；后台执行。
    /// 导出原件可能几个 GB：移动代替拷贝，省一次整文件读写（跨卷等移动失败时退回拷贝）。
    func stage(from url: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let dest = self.uniquedURL(for: self.root.appendingPathComponent(url.lastPathComponent))
            do {
                do {
                    try FileManager.default.moveItem(at: url, to: dest)
                } catch {
                    try FileManager.default.copyItem(at: url, to: dest)
                }
                DispatchQueue.main.async { completion(.success(dest)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func uniquedURL(for proposed: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: proposed.path) else { return proposed }
        let stem = proposed.deletingPathExtension().lastPathComponent
        let ext = proposed.pathExtension
        var i = 2
        while true {
            let name = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            let candidate = root.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            i += 1
        }
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// 队列里引用的源文件是否还在（供双击完成项 / 重试前检查）
    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    // MARK: - 回收

    func isStaged(_ path: String) -> Bool {
        StagingStore.isStagedPath(path, root: root)
    }

    /// 路径是否为暂存区**直接**存放的文件。只有这类文件归本模块回收：
    /// 暂存区之外的路径、经 `..` 逃出去的路径、暂存区里的子目录都不算。
    static func isStagedPath(_ path: String, root: URL) -> Bool {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard !url.lastPathComponent.isEmpty else { return false }
        return url.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
    }

    /// 回收一批已无队列项引用的暂存副本（后台、尽力而为；暂存区之外的路径一律忽略）
    func discard(_ paths: [String]) {
        let targets = paths.filter { isStaged($0) }
        guard !targets.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            for p in targets { try? FileManager.default.removeItem(atPath: p) }
        }
    }

    /// 启动清扫的枚举部分（同步，供测试）：暂存区根下不在 keeping 里的常规文件。
    /// 不递归、不动目录；目录项与指向目录的符号链接一律跳过
    static func purgeablePaths(in root: URL, keeping: Set<String>) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        var out: [String] = []
        for name in names {
            let path = root.appendingPathComponent(name).path
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue,
                  !keeping.contains(path) else { continue }
            out.append(path)
        }
        return out.sorted()
    }

    /// 启动清扫（后台）：删掉 keeping 之外的所有暂存副本。completion 主队列，带删除数。
    /// 只在启动时调用一次（此时不可能有导出在进行；之后新导出的文件不在枚举结果里）
    func purgeOrphans(keeping: Set<String>, completion: ((Int) -> Void)? = nil) {
        DispatchQueue.global(qos: .utility).async { [root] in
            let targets = StagingStore.purgeablePaths(in: root, keeping: keeping)
            var removed = 0
            for p in targets where (try? FileManager.default.removeItem(atPath: p)) != nil { removed += 1 }
            if let completion = completion { DispatchQueue.main.async { completion(removed) } }
        }
    }
}
