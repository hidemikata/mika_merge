import Foundation

enum EOL: Int, CaseIterable {
    case lf, crlf, cr

    var string: String {
        switch self {
        case .lf: return "\n"
        case .crlf: return "\r\n"
        case .cr: return "\r"
        }
    }

    var title: String {
        switch self {
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        }
    }
}

enum TextEncoding: Int, CaseIterable {
    case utf8, utf8BOM, shiftJIS, eucJP, utf16LE, utf16BE, latin1

    var title: String {
        switch self {
        case .utf8: return "UTF-8"
        case .utf8BOM: return "UTF-8 (BOM)"
        case .shiftJIS: return "Shift_JIS"
        case .eucJP: return "EUC-JP"
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        case .latin1: return "ISO-8859-1"
        }
    }

    var encoding: String.Encoding {
        switch self {
        case .utf8, .utf8BOM: return .utf8
        case .shiftJIS: return TextFile.cp932
        case .eucJP: return .japaneseEUC
        case .utf16LE: return .utf16LittleEndian
        case .utf16BE: return .utf16BigEndian
        case .latin1: return .isoLatin1
        }
    }

    var bom: [UInt8] {
        switch self {
        case .utf8BOM: return [0xEF, 0xBB, 0xBF]
        case .utf16LE: return [0xFF, 0xFE]
        case .utf16BE: return [0xFE, 0xFF]
        default: return []
        }
    }
}

struct LoadedText {
    var text: String        // 改行は LF に正規化済み
    var encoding: TextEncoding
    var eol: EOL
    var exists: Bool
}

enum TextFileError: LocalizedError {
    case binary(String)
    case decode(String)
    case encode(String)

    var errorDescription: String? {
        switch self {
        case .binary(let p): return "バイナリファイルのため差分表示に対応していません。\n\(p)"
        case .decode(let p): return "テキストとして読み込めませんでした。\n\(p)"
        case .encode(let e): return "文字コード「\(e)」で表現できない文字が含まれているため保存できません。文字コードを変更してから保存してください。"
        }
    }
}

enum TextFile {
    static let cp932 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))

    static func isBinary(_ data: Data) -> Bool {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return false }
        return data.prefix(8192).contains(0)
    }

    static func isBinaryFile(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: 8192)) ?? Data()
        return isBinary(data)
    }

    static func load(_ url: URL) throws -> LoadedText {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return LoadedText(text: "", encoding: .utf8, eol: .lf, exists: false)
        }
        let data = try Data(contentsOf: url)
        if isBinary(data) { throw TextFileError.binary(url.path) }

        var enc: TextEncoding
        var str: String?
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            enc = .utf8BOM; str = String(data: data.dropFirst(3), encoding: .utf8)
        } else if data.starts(with: [0xFF, 0xFE]) {
            enc = .utf16LE; str = String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        } else if data.starts(with: [0xFE, 0xFF]) {
            enc = .utf16BE; str = String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        } else if let s = String(data: data, encoding: .utf8) {
            enc = .utf8; str = s
        } else if let s = String(data: data, encoding: .japaneseEUC) {
            enc = .eucJP; str = s
        } else if let s = String(data: data, encoding: cp932) {
            enc = .shiftJIS; str = s
        } else {
            enc = .latin1; str = String(data: data, encoding: .isoLatin1)
        }
        guard let s = str else { throw TextFileError.decode(url.path) }
        let eol = detectEOL(s)
        let normalized = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return LoadedText(text: normalized, encoding: enc, eol: eol, exists: true)
    }

    static func detectEOL(_ s: String) -> EOL {
        var lf = 0, crlf = 0, cr = 0
        var prevCR = false
        for b in s.utf8 {
            if b == 13 {
                if prevCR { cr += 1 }
                prevCR = true
            } else if b == 10 {
                if prevCR { crlf += 1 } else { lf += 1 }
                prevCR = false
            } else {
                if prevCR { cr += 1 }
                prevCR = false
            }
        }
        if prevCR { cr += 1 }
        if crlf >= lf && crlf >= cr && crlf > 0 { return .crlf }
        if cr > lf { return .cr }
        return .lf
    }

    static func encode(_ text: String, encoding: TextEncoding, eol: EOL) throws -> Data {
        let s = eol == .lf ? text : text.replacingOccurrences(of: "\n", with: eol.string)
        guard let body = s.data(using: encoding.encoding, allowLossyConversion: false) else {
            throw TextFileError.encode(encoding.title)
        }
        return Data(encoding.bom) + body
    }

    static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let target = url.resolvingSymlinksInPath()
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let perms = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions]
        try data.write(to: target, options: .atomic)
        if let perms { try? fm.setAttributes([.posixPermissions: perms], ofItemAtPath: target.path) }
    }
}

enum PathKind {
    case file, directory
    var label: String { self == .file ? "ファイル" : "ディレクトリ" }
}

enum PathUtil {
    static func normalize(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'")) {
            t = String(t.dropFirst().dropLast())
        }
        if t.hasPrefix("file://"), let u = URL(string: t) { t = u.path }
        t = (t as NSString).expandingTildeInPath
        if !t.isEmpty, !FileManager.default.fileExists(atPath: t), t.contains("\\") {
            let u = t.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
            if FileManager.default.fileExists(atPath: u) { t = u }
        }
        return t
    }

    static func kind(_ path: String) -> PathKind? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
        return isDir.boolValue ? .directory : .file
    }

    static func parseExtensions(_ s: String) -> Set<String> {
        let parts = s.components(separatedBy: CharacterSet(charactersIn: ",;、 \t\n"))
        return Set(parts.map { part -> String in
            var t = part.trimmingCharacters(in: .whitespaces).lowercased()
            while t.hasPrefix("*") || t.hasPrefix(".") { t.removeFirst() }
            return t
        }.filter { !$0.isEmpty })
    }
}

enum Prefs {
    private static let d = UserDefaults.standard
    static var leftPath: String {
        get { d.string(forKey: "leftPath") ?? "" }
        set { d.set(newValue, forKey: "leftPath") }
    }
    static var rightPath: String {
        get { d.string(forKey: "rightPath") ?? "" }
        set { d.set(newValue, forKey: "rightPath") }
    }
    static var ignoreText: String {
        get { d.string(forKey: "ignoreExtensions") ?? "" }
        set { d.set(newValue, forKey: "ignoreExtensions") }
    }
}
