import AppKit

enum DirStatus: Int {
    case different = 0, leftOnly, rightOnly, error, same

    var label: String {
        switch self {
        case .different: return "差分あり"
        case .leftOnly: return "左のみ"
        case .rightOnly: return "右のみ"
        case .error: return "エラー"
        case .same: return "同一"
        }
    }

    var color: NSColor {
        switch self {
        case .different: return .systemRed
        case .leftOnly: return .systemBlue
        case .rightOnly: return .systemGreen
        case .error: return .systemOrange
        case .same: return .secondaryLabelColor
        }
    }

    var rowColor: NSColor? { self == .same ? nil : color.withAlphaComponent(0.12) }
    var hasDiff: Bool { self != .same }
}

final class DirEntry {
    let relPath: String
    var leftSize: Int64?
    var rightSize: Int64?
    var leftDate: Date?
    var rightDate: Date?
    var status: DirStatus = .same

    init(relPath: String) { self.relPath = relPath }
}

enum DirComparer {
    private static let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]

    static func isIgnored(_ name: String, _ ignore: Set<String>) -> Bool {
        if name == ".DS_Store" { return true }
        let lower = name.lowercased()
        return ignore.contains { lower.hasSuffix("." + $0) }
    }

    static func listFiles(_ root: URL, ignore: Set<String>) -> [String: URL] {
        let fm = FileManager.default
        let rootComps = root.standardizedFileURL.pathComponents
        var out: [String: URL] = [:]
        guard let en = fm.enumerator(at: root.standardizedFileURL, includingPropertiesForKeys: keys,
                                     options: [], errorHandler: { _, _ in true }) else { return out }
        for case let url as URL in en {
            let rv = try? url.resourceValues(forKeys: Set(keys))
            var isFile = rv?.isRegularFile == true
            if rv?.isSymbolicLink == true {
                var isDir: ObjCBool = false
                isFile = fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            }
            guard isFile, !isIgnored(url.lastPathComponent, ignore) else { continue }
            let comps = url.standardizedFileURL.pathComponents
            guard comps.count > rootComps.count else { continue }
            out[comps.dropFirst(rootComps.count).joined(separator: "/")] = url
        }
        return out
    }

    private static func info(_ url: URL) -> (Int64?, Date?) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        return ((attrs?[.size] as? NSNumber)?.int64Value, attrs?[.modificationDate] as? Date)
    }

    static func filesEqual(_ a: URL, _ b: URL) throws -> Bool {
        let ha = try FileHandle(forReadingFrom: a)
        defer { try? ha.close() }
        let hb = try FileHandle(forReadingFrom: b)
        defer { try? hb.close() }
        while true {
            let da = try ha.read(upToCount: 1 << 16) ?? Data()
            let db = try hb.read(upToCount: 1 << 16) ?? Data()
            if da != db { return false }
            if da.isEmpty { return true }
        }
    }

    static func makeEntry(rel: String, left: URL?, right: URL?) -> DirEntry {
        let e = DirEntry(relPath: rel)
        if let left { (e.leftSize, e.leftDate) = info(left) }
        if let right { (e.rightSize, e.rightDate) = info(right) }
        if let left, let right {
            if e.leftSize != e.rightSize {
                e.status = .different
            } else {
                do { e.status = try filesEqual(left, right) ? .same : .different } catch { e.status = .error }
            }
        } else {
            e.status = left != nil ? .leftOnly : .rightOnly
        }
        return e
    }

    static func compare(leftRoot: URL, rightRoot: URL, ignore: Set<String>,
                        progress: @escaping (Int, Int) -> Void) -> [DirEntry] {
        let l = listFiles(leftRoot, ignore: ignore)
        let r = listFiles(rightRoot, ignore: ignore)
        let all = Array(Set(l.keys).union(r.keys))
        var out: [DirEntry] = []
        out.reserveCapacity(all.count)
        for (i, rel) in all.enumerated() {
            out.append(makeEntry(rel: rel, left: l[rel], right: r[rel]))
            if i % 100 == 0 { progress(i, all.count) }
        }
        return out
    }
}

/// バイナリファイルは差分表示しない代わりに、同一かどうかだけ判定してダイアログで知らせる
enum BinaryCompare {
    /// どちらもバイナリでなければ false（通常のテキスト差分へ進む）。バイナリなら結果を表示して true。
    @discardableResult
    static func handleIfBinary(left: URL, right: URL, window: NSWindow?) -> Bool {
        let fm = FileManager.default
        let le = fm.fileExists(atPath: left.path), re = fm.fileExists(atPath: right.path)
        let isBin = (le && TextFile.isBinaryFile(left)) || (re && TextFile.isBinaryFile(right))
        guard isBin else { return false }

        let a = NSAlert()
        let paths = "左: \(left.path)\n右: \(right.path)"
        if le && re {
            do {
                if try DirComparer.filesEqual(left, right) {
                    a.alertStyle = .informational
                    a.messageText = "バイナリファイルは同一です"
                    a.informativeText = paths
                } else {
                    a.alertStyle = .warning
                    a.messageText = "バイナリファイルの内容が異なります"
                    a.informativeText = paths + "\n\nバイナリファイルは差分表示に対応していません。"
                }
            } catch {
                a.alertStyle = .warning
                a.messageText = "バイナリファイルを比較できませんでした"
                a.informativeText = paths + "\n\n" + error.localizedDescription
            }
        } else {
            a.alertStyle = .warning
            a.messageText = "バイナリファイルが片側にしか存在しません"
            a.informativeText = (le ? left.path : right.path) + "\n\nバイナリファイルは差分表示に対応していません。"
        }
        if let window { a.beginSheetModal(for: window) } else { a.runModal() }
        return true
    }
}
