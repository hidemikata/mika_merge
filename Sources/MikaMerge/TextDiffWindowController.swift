import AppKit

final class EscClosableWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(nil) }
}

final class TextDiffWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSTextStorageDelegate {
    final class Side {
        /// nil は無題（新規テキスト差分で貼り付け用に開いた側）
        var url: URL?
        var existed: Bool
        var savedText: String
        var savedEncoding: TextEncoding
        var savedEOL: EOL
        var encoding: TextEncoding
        var eol: EOL

        init(url: URL?, loaded: LoadedText) {
            self.url = url
            existed = loaded.exists
            savedText = loaded.text
            savedEncoding = loaded.encoding
            savedEOL = loaded.eol
            encoding = loaded.encoding
            eol = loaded.eol
        }
    }

    let left: Side
    let right: Side
    let leftTV: DiffTextView
    let rightTV: DiffTextView
    let leftScroll: NSScrollView
    let rightScroll: NSScrollView
    private let gutter = GutterView()
    private var leftRuler: LineNumberRuler!
    private var rightRuler: LineNumberRuler!

    private let leftPathLabel = NSTextField(labelWithString: "")
    private let rightPathLabel = NSTextField(labelWithString: "")
    private let leftEncPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rightEncPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let leftEOLPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rightEOLPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var leftSaveButton: NSButton!
    private var rightSaveButton: NSButton!
    private let statusLabel = NSTextField(labelWithString: "")

    private(set) var leftLines: [String] = [""]
    private(set) var rightLines: [String] = [""]
    private(set) var chunks: [Chunk] = []
    private(set) var hunks: [Chunk] = []
    private var currentHunk = -1
    private var syncing = false
    private var diffPending = false
    private var suppressSelection = false
    var forceClose = false

    var onSaved: ((TextDiffWindowController) -> Void)?
    var onClosed: ((TextDiffWindowController) -> Void)?

    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var baseAttributes: [NSAttributedString.Key: Any] = [:]

    convenience init(leftURL: URL, rightURL: URL, maximized: Bool) throws {
        let l = try TextFile.load(leftURL)
        let r = try TextFile.load(rightURL)
        self.init(left: Side(url: leftURL, loaded: l), right: Side(url: rightURL, loaded: r), maximized: maximized)
    }

    /// 左右とも空の新規テキスト差分（手動でテキストを貼り付けて比較する）
    convenience init(untitled: Void) {
        let empty = LoadedText(text: "", encoding: .utf8, eol: .lf, exists: false)
        self.init(left: Side(url: nil, loaded: empty), right: Side(url: nil, loaded: empty), maximized: false)
    }

    private init(left l: Side, right r: Side, maximized: Bool) {
        left = l
        right = r
        (leftScroll, leftTV) = TextDiffWindowController.makeTextArea()
        (rightScroll, rightTV) = TextDiffWindowController.makeTextArea()

        let window = EscClosableWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 360)
        super.init(window: window)
        window.delegate = self

        setupTextViews(leftText: l.savedText, rightText: r.savedText)
        buildLayout()

        for scroll in [leftScroll, rightScroll] {
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }

        recomputeDiff()
        updateTitle()

        if maximized, let screen = NSScreen.main ?? NSScreen.screens.first {
            window.setFrame(screen.visibleFrame, display: false)
        } else {
            window.center()
        }
        window.initialFirstResponder = leftTV
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - 構築

    private static func makeTextArea() -> (NSScrollView, DiffTextView) {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = false
        scroll.borderType = .noBorder

        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let tc = NSTextContainer(containerSize: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                       height: CGFloat.greatestFiniteMagnitude))
        tc.widthTracksTextView = false
        tc.heightTracksTextView = false
        lm.addTextContainer(tc)

        let tv = DiffTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: tc)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.autoresizingMask = [.width, .height]
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 2)
        scroll.documentView = tv
        return (scroll, tv)
    }

    private func setupTextViews(leftText: String, rightText: String) {
        let font = TextDiffWindowController.font
        let lm = leftTV.layoutManager!
        var lineHeight = lm.defaultLineHeight(for: font)
        if let jp = NSFont(name: "HiraginoSans-W3", size: font.pointSize) {
            lineHeight = max(lineHeight, lm.defaultLineHeight(for: jp))
        }
        lineHeight = ceil(lineHeight)
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        baseAttributes = [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: para]

        for (tv, text) in [(leftTV, leftText), (rightTV, rightText)] {
            tv.host = self
            tv.font = font
            tv.defaultParagraphStyle = para
            tv.string = text
            tv.textStorage?.setAttributes(baseAttributes, range: NSRange(location: 0, length: tv.textLength))
            tv.typingAttributes = baseAttributes
            tv.recomputeLineStarts()
            tv.delegate = self
            tv.textStorage?.delegate = self
        }
        leftRuler = LineNumberRuler(textView: leftTV, scrollView: leftScroll)
        rightRuler = LineNumberRuler(textView: rightTV, scrollView: rightScroll)
        for (scroll, ruler) in [(leftScroll, leftRuler!), (rightScroll, rightRuler!)] {
            scroll.verticalRulerView = ruler
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
        }
        gutter.host = self
    }

    private func setupPopups(enc: NSPopUpButton, eol: NSPopUpButton, side: Side, tag: Int) {
        enc.addItems(withTitles: TextEncoding.allCases.map(\.title))
        enc.selectItem(at: side.encoding.rawValue)
        eol.addItems(withTitles: EOL.allCases.map(\.title))
        eol.selectItem(at: side.eol.rawValue)
        for p in [enc, eol] {
            p.tag = tag
            p.controlSize = .small
            p.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            p.target = self
            p.setContentHuggingPriority(.required, for: .horizontal)
            p.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        enc.action = #selector(encodingChanged(_:))
        eol.action = #selector(eolChanged(_:))
        enc.toolTip = "保存時の文字コード"
        eol.toolTip = "保存時の改行コード"
    }

    private func makeHeader(label: NSTextField, enc: NSPopUpButton, eol: NSPopUpButton, save: NSButton) -> NSStackView {
        label.lineBreakMode = .byTruncatingHead
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        save.controlSize = .small
        save.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        save.setContentCompressionResistancePriority(.required, for: .horizontal)
        let s = NSStackView(views: [label, enc, eol, save])
        s.orientation = .horizontal
        s.spacing = 6
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func buildLayout() {
        guard let root = window?.contentView else { return }

        let prev = NSButton(title: "▲ 前の差分", target: self, action: #selector(prevDiff(_:)))
        let next = NSButton(title: "▼ 次の差分", target: self, action: #selector(nextDiff(_:)))
        let allL2R = NSButton(title: "すべて 左 → 右", target: self, action: #selector(copyAllLeftToRight(_:)))
        let allR2L = NSButton(title: "すべて 右 → 左", target: self, action: #selector(copyAllRightToLeft(_:)))
        prev.toolTip = "⌥⌘↑"
        next.toolTip = "⌥⌘↓"
        let hint = NSTextField(labelWithString: "中央の ▶ / ◀ で差分を反映（⌥⌘→ / ⌥⌘←）・ESCで閉じる")
        hint.textColor = .secondaryLabelColor
        hint.font = NSFont.systemFont(ofSize: 11)
        statusLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)

        let toolbar = NSStackView()
        toolbar.orientation = .horizontal
        toolbar.spacing = 8
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        for v in [prev, next, allL2R, allR2L, statusLabel] { toolbar.addView(v, in: .leading) }
        toolbar.addView(hint, in: .trailing)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        setupPopups(enc: leftEncPopup, eol: leftEOLPopup, side: left, tag: 0)
        setupPopups(enc: rightEncPopup, eol: rightEOLPopup, side: right, tag: 1)
        leftSaveButton = NSButton(title: "左を保存", target: self, action: #selector(saveLeft(_:)))
        rightSaveButton = NSButton(title: "右を保存", target: self, action: #selector(saveRight(_:)))
        let leftHeader = makeHeader(label: leftPathLabel, enc: leftEncPopup, eol: leftEOLPopup, save: leftSaveButton)
        let rightHeader = makeHeader(label: rightPathLabel, enc: rightEncPopup, eol: rightEOLPopup, save: rightSaveButton)

        gutter.translatesAutoresizingMaskIntoConstraints = false
        let topLine = NSBox(); topLine.boxType = .separator; topLine.translatesAutoresizingMaskIntoConstraints = false

        for v in [toolbar, leftHeader, rightHeader, topLine, leftScroll, gutter, rightScroll] as [NSView] {
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),

            leftHeader.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            leftHeader.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            leftHeader.trailingAnchor.constraint(equalTo: leftScroll.trailingAnchor, constant: -4),
            rightHeader.topAnchor.constraint(equalTo: leftHeader.topAnchor),
            rightHeader.leadingAnchor.constraint(equalTo: rightScroll.leadingAnchor, constant: 4),
            rightHeader.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),

            topLine.topAnchor.constraint(equalTo: leftHeader.bottomAnchor, constant: 6),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            leftScroll.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            leftScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            leftScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            gutter.topAnchor.constraint(equalTo: leftScroll.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: leftScroll.bottomAnchor),
            gutter.leadingAnchor.constraint(equalTo: leftScroll.trailingAnchor),
            gutter.widthAnchor.constraint(equalToConstant: 56),

            rightScroll.topAnchor.constraint(equalTo: leftScroll.topAnchor),
            rightScroll.bottomAnchor.constraint(equalTo: leftScroll.bottomAnchor),
            rightScroll.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            rightScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rightScroll.widthAnchor.constraint(equalTo: leftScroll.widthAnchor),
        ])
    }

    // MARK: - 状態

    /// 無題側は貼り付け用の一時領域なので未保存扱いにしない（閉じる際に確認しない）
    private func isModified(_ s: Side, _ tv: DiffTextView) -> Bool {
        guard s.url != nil else { return false }
        return s.encoding != s.savedEncoding || s.eol != s.savedEOL || tv.string != s.savedText
    }

    var isModified: Bool { isModified(left, leftTV) || isModified(right, rightTV) }

    private func updateTitle() {
        if left.url == nil && right.url == nil {
            window?.title = "新規テキスト差分"
        } else {
            window?.title = "\(left.url?.lastPathComponent ?? "無題") ⇔ \(right.url?.lastPathComponent ?? "無題")"
        }
    }

    private func updateHeaders() {
        let items: [(Side, DiffTextView, NSTextField, NSButton, NSPopUpButton, NSPopUpButton)] = [
            (left, leftTV, leftPathLabel, leftSaveButton, leftEncPopup, leftEOLPopup),
            (right, rightTV, rightPathLabel, rightSaveButton, rightEncPopup, rightEOLPopup),
        ]
        var any = false
        for (side, tv, label, save, enc, eol) in items {
            let mod = isModified(side, tv)
            any = any || mod
            if let url = side.url {
                var text = url.path
                if !side.existed { text = "（存在しません）" + text }
                label.stringValue = (mod ? "● " : "") + text
                label.textColor = mod ? .systemOrange : (side.existed ? .labelColor : .secondaryLabelColor)
                label.toolTip = url.path
                save.isEnabled = mod
            } else {
                label.stringValue = "無題（テキストを貼り付けてください）"
                label.textColor = .secondaryLabelColor
                label.toolTip = nil
                save.isEnabled = !tv.string.isEmpty
            }
            enc.selectItem(at: side.encoding.rawValue)
            eol.selectItem(at: side.eol.rawValue)
        }
        window?.isDocumentEdited = any
    }

    private func updateStatus() {
        if hunks.isEmpty {
            var notes: [String] = []
            if left.eol != right.eol { notes.append("改行コード（\(left.eol.title) / \(right.eol.title)）") }
            if left.encoding != right.encoding { notes.append("文字コード（\(left.encoding.title) / \(right.encoding.title)）") }
            statusLabel.stringValue = notes.isEmpty
                ? "差分はありません"
                : "テキストの差分はありません。" + notes.joined(separator: "・") + " が異なります"
            statusLabel.textColor = notes.isEmpty ? .systemGreen : .systemOrange
        } else {
            let cur = hunks.indices.contains(currentHunk) ? "\(currentHunk + 1) / " : ""
            statusLabel.stringValue = "差分 \(cur)\(hunks.count) 箇所"
            statusLabel.textColor = .labelColor
        }
    }

    private func refreshAll() {
        leftTV.needsDisplay = true
        rightTV.needsDisplay = true
        gutter.needsDisplay = true
        leftRuler.needsDisplay = true
        rightRuler.needsDisplay = true
    }

    // MARK: - 差分計算

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        (textStorage === leftTV.textStorage ? leftTV : rightTV).recomputeLineStarts()
        scheduleDiff()
    }

    private func scheduleDiff() {
        guard !diffPending else { return }
        diffPending = true
        let delay = (leftTV.textLength + rightTV.textLength) > 1_000_000 ? 0.3 : 0.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.flushDiff() }
    }

    private func flushDiff() {
        guard diffPending else { return }
        diffPending = false
        recomputeDiff()
    }

    private func recomputeDiff() {
        leftLines = leftTV.string.components(separatedBy: "\n")
        rightLines = rightTV.string.components(separatedBy: "\n")
        chunks = Differ.diff(leftLines, rightLines)
        hunks = chunks.filter { !$0.equal }
        if let tv = focusedTextView, let idx = hunkAtCaret(tv) { currentHunk = idx }
        if currentHunk >= hunks.count { currentHunk = hunks.count - 1 }
        applyIntraline()
        leftRuler.updateThickness()
        rightRuler.updateThickness()
        refreshAll()
        updateHeaders()
        updateStatus()
    }

    /// 変更行どうしの行内差分（共通の前後を除いた部分）を強調する
    private func applyIntraline() {
        for tv in [leftTV, rightTV] {
            tv.layoutManager?.removeTemporaryAttribute(.backgroundColor,
                                                       forCharacterRange: NSRange(location: 0, length: tv.textLength))
        }
        var budget = 5000
        for h in hunks where h.lc > 0 && h.rc > 0 {
            for i in 0..<min(h.lc, h.rc) {
                budget -= 1
                if budget < 0 { return }
                let a = Array(leftLines[h.l + i].utf16), b = Array(rightLines[h.r + i].utf16)
                if a.count > 5000 || b.count > 5000 { continue }
                var p = 0
                while p < a.count && p < b.count && a[p] == b[p] { p += 1 }
                var s = 0
                while s < a.count - p && s < b.count - p && a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
                if p == 0 && s == 0 { continue }
                if a.count - p - s > 0 {
                    leftTV.layoutManager?.addTemporaryAttribute(.backgroundColor, value: DiffColors.intra,
                        forCharacterRange: NSRange(location: leftTV.lineStarts[h.l + i] + p, length: a.count - p - s))
                }
                if b.count - p - s > 0 {
                    rightTV.layoutManager?.addTemporaryAttribute(.backgroundColor, value: DiffColors.intra,
                        forCharacterRange: NSRange(location: rightTV.lineStarts[h.r + i] + p, length: b.count - p - s))
                }
            }
        }
    }

    // MARK: - 描画

    private func firstHunk(endingAtOrAfter line: Int, isLeft: Bool) -> Int {
        var lo = 0, hi = hunks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            let h = hunks[mid]
            let end = isLeft ? h.l + h.lc : h.r + h.rc
            if end < line { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    func drawHighlights(in tv: DiffTextView, rect: NSRect) {
        guard !hunks.isEmpty else { return }
        let isLeft = tv === leftTV
        let first = tv.lineIndex(atY: rect.minY)
        let last = tv.lineIndex(atY: rect.maxY) + 1
        let width = max(tv.bounds.width, rect.maxX)
        var i = firstHunk(endingAtOrAfter: first, isLeft: isLeft)
        while i < hunks.count {
            let h = hunks[i]
            let s = isLeft ? h.l : h.r
            let c = isLeft ? h.lc : h.rc
            if s > last { break }
            let color = DiffColors.base(h)
            if c == 0 {
                let y = tv.lineTop(s)
                color.withAlphaComponent(0.85).setFill()
                NSBezierPath(rect: NSRect(x: 0, y: y - 1, width: width, height: 2)).fill()
            } else {
                let top = tv.lineTop(s), bottom = tv.lineTop(s + c)
                let r = NSRect(x: 0, y: top, width: width, height: bottom - top)
                color.withAlphaComponent(i == currentHunk ? DiffColors.fillAlpha * 1.6 : DiffColors.fillAlpha).setFill()
                NSBezierPath(rect: r).fill()
                if i == currentHunk {
                    color.withAlphaComponent(0.9).setStroke()
                    let p = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5))
                    p.lineWidth = 1
                    p.stroke()
                }
            }
            i += 1
        }
    }

    func drawGutter(_ g: GutterView) {
        g.hits = []
        guard !hunks.isEmpty else { return }
        let lv = leftTV.visibleRect, rv = rightTV.visibleRect
        let lf = leftTV.lineIndex(atY: lv.minY), ll = leftTV.lineIndex(atY: lv.maxY) + 1
        let rf = rightTV.lineIndex(atY: rv.minY), rl = rightTV.lineIndex(atY: rv.maxY) + 1
        let w = g.bounds.width

        func gy(_ tv: DiffTextView, _ line: Int) -> CGFloat {
            g.convert(NSPoint(x: 0, y: tv.lineTop(line)), from: tv).y
        }

        for (i, h) in hunks.enumerated() {
            if h.l > ll && h.r > rl { break }
            let visL = h.l <= ll && h.l + h.lc >= lf
            let visR = h.r <= rl && h.r + h.rc >= rf
            if !(visL || visR) { continue }
            let lt = gy(leftTV, h.l), lb = h.lc > 0 ? gy(leftTV, h.l + h.lc) : lt
            let rt = gy(rightTV, h.r), rb = h.rc > 0 ? gy(rightTV, h.r + h.rc) : rt
            let color = DiffColors.base(h)

            let path = NSBezierPath()
            path.move(to: NSPoint(x: 0, y: lt))
            path.curve(to: NSPoint(x: w, y: rt), controlPoint1: NSPoint(x: w / 2, y: lt), controlPoint2: NSPoint(x: w / 2, y: rt))
            path.line(to: NSPoint(x: w, y: rb))
            path.curve(to: NSPoint(x: 0, y: lb), controlPoint1: NSPoint(x: w / 2, y: rb), controlPoint2: NSPoint(x: w / 2, y: lb))
            path.close()
            color.withAlphaComponent(i == currentHunk ? 0.35 : 0.2).setFill()
            path.fill()
            color.withAlphaComponent(0.7).setStroke()
            path.lineWidth = 1
            path.stroke()

            let arrowColor = NSColor.labelColor.withAlphaComponent(0.75)
            g.hits.append((drawArrow(center: NSPoint(x: 10, y: (lt + lb) / 2), right: true, color: arrowColor), i, true))
            g.hits.append((drawArrow(center: NSPoint(x: w - 10, y: (rt + rb) / 2), right: false, color: arrowColor), i, false))
        }
    }

    private func drawArrow(center c: NSPoint, right: Bool, color: NSColor) -> NSRect {
        let s: CGFloat = 5
        let p = NSBezierPath()
        if right {
            p.move(to: NSPoint(x: c.x - s, y: c.y - s))
            p.line(to: NSPoint(x: c.x + s, y: c.y))
            p.line(to: NSPoint(x: c.x - s, y: c.y + s))
        } else {
            p.move(to: NSPoint(x: c.x + s, y: c.y - s))
            p.line(to: NSPoint(x: c.x - s, y: c.y))
            p.line(to: NSPoint(x: c.x + s, y: c.y + s))
        }
        p.close()
        color.setFill()
        p.fill()
        return NSRect(x: c.x - 10, y: c.y - 10, width: 20, height: 20)
    }

    // MARK: - スクロール同期

    @objc private func clipBoundsChanged(_ n: Notification) {
        gutter.needsDisplay = true
        leftRuler.needsDisplay = true
        rightRuler.needsDisplay = true
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }

        let fromLeft = (n.object as? NSClipView) === leftScroll.contentView
        let src = fromLeft ? leftTV : rightTV
        let dst = fromLeft ? rightTV : leftTV
        let srcClip = (fromLeft ? leftScroll : rightScroll).contentView
        let dstScroll = fromLeft ? rightScroll : leftScroll
        let dstClip = dstScroll.contentView

        let origin = srcClip.bounds.origin
        let visH = srcClip.bounds.height
        let dstVisH = dstClip.bounds.height
        let maxDst = max(0, dst.bounds.height - dstVisH)
        var targetY: CGFloat
        if origin.y <= 0 {
            targetY = 0
        } else if origin.y >= src.bounds.height - visH - 1 {
            targetY = maxDst
        } else {
            let mapped = mapY(origin.y + visH / 2, fromLeft: fromLeft)
            targetY = min(max(0, mapped - dstVisH / 2), maxDst)
        }
        let rect = dstClip.constrainBoundsRect(NSRect(origin: NSPoint(x: origin.x, y: targetY), size: dstClip.bounds.size))
        dstClip.scroll(to: rect.origin)
        dstScroll.reflectScrolledClipView(dstClip)
    }

    private func mapY(_ y: CGFloat, fromLeft: Bool) -> CGFloat {
        let src = fromLeft ? leftTV : rightTV
        let dst = fromLeft ? rightTV : leftTV
        guard !chunks.isEmpty else { return y }
        let line = src.lineIndex(atY: y)

        var lo = 0, hi = chunks.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            let s = fromLeft ? chunks[mid].l : chunks[mid].r
            if s <= line { lo = mid } else { hi = mid - 1 }
        }
        var idx = lo
        while idx > 0 && (fromLeft ? chunks[idx].lc : chunks[idx].rc) == 0 { idx -= 1 }
        let ch = chunks[idx]
        let (s, c, t, tc) = fromLeft ? (ch.l, ch.lc, ch.r, ch.rc) : (ch.r, ch.rc, ch.l, ch.lc)
        let sTop = src.lineTop(s), sBot = src.lineTop(s + c)
        let tTop = dst.lineTop(t), tBot = dst.lineTop(t + tc)
        let frac = sBot > sTop ? min(max((y - sTop) / (sBot - sTop), 0), 1) : 0
        return tTop + frac * (tBot - tTop)
    }

    // MARK: - ナビゲーション

    /// カーソル位置にある差分ブロックの番号
    private func hunkAtCaret(_ tv: DiffTextView) -> Int? {
        let line = tv.lineIndex(forChar: tv.selectedRange().location)
        let isLeft = tv === leftTV
        return hunks.firstIndex { h in
            let s = isLeft ? h.l : h.r, c = isLeft ? h.lc : h.rc
            return c == 0 ? line == s : (line >= s && line < s + c)
        }
    }

    private var focusedTextView: DiffTextView? {
        window?.firstResponder as? DiffTextView
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !suppressSelection, let tv = notification.object as? DiffTextView, !diffPending else { return }
        if let idx = hunkAtCaret(tv), idx != currentHunk {
            currentHunk = idx
            refreshAll()
            updateStatus()
        }
    }

    private func scroll(_ tv: DiffTextView, in scroll: NSScrollView, toLine line: Int) {
        let clip = scroll.contentView
        let y = max(0, tv.lineTop(line) - clip.bounds.height * 0.3)
        let r = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size))
        clip.scroll(to: r.origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func goToHunk(_ i: Int) {
        guard hunks.indices.contains(i) else { NSSound.beep(); return }
        currentHunk = i
        let h = hunks[i]
        suppressSelection = true
        leftTV.setSelectedRange(NSRange(location: leftTV.charStart(ofLine: h.l), length: 0))
        rightTV.setSelectedRange(NSRange(location: rightTV.charStart(ofLine: h.r), length: 0))
        suppressSelection = false
        syncing = true
        scroll(leftTV, in: leftScroll, toLine: h.l)
        scroll(rightTV, in: rightScroll, toLine: h.r)
        syncing = false
        refreshAll()
        updateStatus()
    }

    func showFirstDiff() {
        if !hunks.isEmpty { goToHunk(0) }
    }

    @objc func prevDiff(_ sender: Any?) {
        flushDiff()
        goToHunk(currentHunk < 0 ? hunks.count - 1 : currentHunk - 1)
    }

    @objc func nextDiff(_ sender: Any?) {
        flushDiff()
        goToHunk(currentHunk + 1)
    }

    // MARK: - 反映

    func copyHunk(_ i: Int, leftToRight: Bool) {
        flushDiff()
        guard hunks.indices.contains(i) else { NSSound.beep(); return }
        let h = hunks[i]
        currentHunk = i
        if leftToRight {
            var tgt = rightLines
            tgt.replaceSubrange(h.r..<(h.r + h.rc), with: leftLines[h.l..<(h.l + h.lc)])
            apply(tgt.joined(separator: "\n"), to: rightTV)
        } else {
            var tgt = leftLines
            tgt.replaceSubrange(h.l..<(h.l + h.lc), with: rightLines[h.r..<(h.r + h.rc)])
            apply(tgt.joined(separator: "\n"), to: leftTV)
        }
        flushDiff()
    }

    /// 変化した範囲だけを置き換える（取り消し可能）
    private func apply(_ newText: String, to tv: DiffTextView) {
        let old = tv.string as NSString
        let new = newText as NSString
        let minLen = min(old.length, new.length)
        var p = 0
        while p < minLen && old.character(at: p) == new.character(at: p) { p += 1 }
        var s = 0
        while s < minLen - p && old.character(at: old.length - 1 - s) == new.character(at: new.length - 1 - s) { s += 1 }
        let range = NSRange(location: p, length: old.length - p - s)
        let repl = new.substring(with: NSRange(location: p, length: new.length - p - s))
        if range.length == 0 && repl.isEmpty { return }
        if tv.shouldChangeText(in: range, replacementString: repl) {
            tv.textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: repl, attributes: baseAttributes))
            tv.didChangeText()
            tv.undoManager?.setActionName("差分の反映")
        }
    }

    private func targetHunk() -> Int {
        flushDiff()
        if let tv = focusedTextView, let idx = hunkAtCaret(tv) { return idx }
        return currentHunk
    }

    @objc func copyLeftToRight(_ sender: Any?) { copyHunk(targetHunk(), leftToRight: true) }
    @objc func copyRightToLeft(_ sender: Any?) { copyHunk(targetHunk(), leftToRight: false) }
    @objc func copyAllLeftToRight(_ sender: Any?) { apply(leftTV.string, to: rightTV); flushDiff() }
    @objc func copyAllRightToLeft(_ sender: Any?) { apply(rightTV.string, to: leftTV); flushDiff() }

    @objc private func encodingChanged(_ sender: NSPopUpButton) {
        let side = sender.tag == 0 ? left : right
        side.encoding = TextEncoding(rawValue: sender.indexOfSelectedItem) ?? .utf8
        updateHeaders()
        updateStatus()
    }

    @objc private func eolChanged(_ sender: NSPopUpButton) {
        let side = sender.tag == 0 ? left : right
        side.eol = EOL(rawValue: sender.indexOfSelectedItem) ?? .lf
        updateHeaders()
        updateStatus()
    }

    // MARK: - 保存

    @discardableResult
    private func save(isLeft: Bool, to newURL: URL? = nil) -> Bool {
        flushDiff()
        let side = isLeft ? left : right
        let tv = isLeft ? leftTV : rightTV
        guard let target = newURL ?? side.url else { return saveAs(isLeft: isLeft) }
        do {
            let data = try TextFile.encode(tv.string, encoding: side.encoding, eol: side.eol)
            try TextFile.write(data, to: target)
        } catch {
            let a = NSAlert()
            a.alertStyle = .critical
            a.messageText = "保存できませんでした"
            a.informativeText = "\(target.path)\n\n\(error.localizedDescription)"
            a.runModal()
            return false
        }
        side.url = target
        side.existed = true
        side.savedText = tv.string
        side.savedEncoding = side.encoding
        side.savedEOL = side.eol
        updateHeaders()
        updateTitle()
        updateStatus()
        onSaved?(self)
        return true
    }

    private func saveAs(isLeft: Bool) -> Bool {
        let side = isLeft ? left : right
        let panel = NSSavePanel()
        panel.message = isLeft ? "左側のファイルを名前を付けて保存" : "右側のファイルを名前を付けて保存"
        if let url = side.url {
            panel.directoryURL = url.deletingLastPathComponent()
            panel.nameFieldStringValue = url.lastPathComponent
        } else {
            panel.nameFieldStringValue = isLeft ? "左.txt" : "右.txt"
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return save(isLeft: isLeft, to: url)
    }

    @objc private func saveLeft(_ sender: Any?) { save(isLeft: true) }
    @objc private func saveRight(_ sender: Any?) { save(isLeft: false) }

    @objc func saveDocument(_ sender: Any?) {
        flushDiff()
        let focusLeft = window?.firstResponder !== rightTV
        if (focusLeft ? left : right).url == nil { _ = saveAs(isLeft: focusLeft); return }
        if isModified(left, leftTV) { guard save(isLeft: true) else { return } }
        if isModified(right, rightTV) { save(isLeft: false) }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        _ = saveAs(isLeft: window?.firstResponder !== rightTV)
    }

    // MARK: - 閉じる

    /// 未保存の変更があれば「上書き保存 / 名前を付けて保存 / 変更を破棄」を選ばせる。閉じてよければ true。
    func confirmClose() -> Bool {
        flushDiff()
        let dl = isModified(left, leftTV), dr = isModified(right, rightTV)
        if !dl && !dr { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "変更が保存されていません"
        var lines: [String] = []
        if dl { lines.append("左: \(left.url?.path ?? "無題")") }
        if dr { lines.append("右: \(right.url?.path ?? "無題")") }
        alert.informativeText = lines.joined(separator: "\n") + "\n\n変更内容をどうしますか？"
        alert.addButton(withTitle: "上書き保存")
        alert.addButton(withTitle: "名前を付けて保存…")
        alert.addButton(withTitle: "変更を破棄")
        alert.addButton(withTitle: "キャンセル").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if dl && !save(isLeft: true) { return false }
            if dr && !save(isLeft: false) { return false }
            return true
        case .alertSecondButtonReturn:
            if dl && !saveAs(isLeft: true) { return false }
            if dr && !saveAs(isLeft: false) { return false }
            return true
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        forceClose || confirmClose()
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        onClosed?(self)
    }
}
