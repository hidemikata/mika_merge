import AppKit

enum DiffColors {
    static func base(_ h: Chunk) -> NSColor {
        if h.lc == 0 { return .systemGreen }   // 右にだけある行
        if h.rc == 0 { return .systemRed }     // 左にだけある行
        return .systemBlue                     // 変更行
    }
    static let fillAlpha: CGFloat = 0.16
    static let intra = NSColor.systemOrange.withAlphaComponent(0.45)
}

final class DiffTextView: NSTextView {
    weak var host: TextDiffWindowController?
    private(set) var lineStarts: [Int] = [0]

    var lineCount: Int { lineStarts.count }
    var textLength: Int { textStorage?.length ?? 0 }

    func recomputeLineStarts() {
        var starts = [0]
        var i = 0
        for c in string.utf16 {
            i += 1
            if c == 10 { starts.append(i) }
        }
        lineStarts = starts
    }

    func lineIndex(forChar idx: Int) -> Int {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= idx { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func charStart(ofLine l: Int) -> Int {
        l < lineStarts.count ? min(lineStarts[l], textLength) : textLength
    }

    /// 指定行の上端・下端（テキストビュー座標）
    func lineRect(_ line: Int) -> (top: CGFloat, bottom: CGFloat) {
        guard let lm = layoutManager, let tc = textContainer else { return (0, 0) }
        let oy = textContainerOrigin.y
        let len = textLength
        let l = min(max(line, 0), lineStarts.count - 1)
        let ci = lineStarts[l]
        if ci >= len {
            lm.ensureLayout(for: tc)
            let extra = lm.extraLineFragmentRect
            if extra.height > 0 { return (extra.minY + oy, extra.maxY + oy) }
            if len == 0 {
                let h = lm.defaultLineHeight(for: font ?? .systemFont(ofSize: 12))
                return (oy, oy + h)
            }
            let r = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: len - 1), effectiveRange: nil)
            return (r.maxY + oy, r.maxY + oy + r.height)
        }
        let r = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: ci), effectiveRange: nil)
        return (r.minY + oy, r.maxY + oy)
    }

    /// 行の上端。line == lineCount なら最終行の下端。
    func lineTop(_ line: Int) -> CGFloat {
        if line >= lineStarts.count { return lineRect(lineStarts.count - 1).bottom }
        return lineRect(line).top
    }

    func lineIndex(atY y: CGFloat) -> Int {
        guard let lm = layoutManager, let tc = textContainer, textLength > 0 else { return 0 }
        let g = lm.glyphIndex(for: NSPoint(x: 0, y: y - textContainerOrigin.y), in: tc)
        let ci = lm.characterIndexForGlyph(at: g)
        var line = lineIndex(forChar: ci)
        if line + 1 < lineStarts.count && y >= lineTop(line + 1) { line += 1 }
        return line
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        host?.drawHighlights(in: self, rect: rect)
    }

    // ESC で閉じる（日本語入力の変換中は通常動作）
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender); return }
        window?.performClose(nil)
    }

    override func complete(_ sender: Any?) {
        if hasMarkedText() { super.complete(sender); return }
        window?.performClose(nil)
    }
}

final class LineNumberRuler: NSRulerView {
    private weak var tv: DiffTextView?

    init(textView: DiffTextView, scrollView: NSScrollView) {
        tv = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        ruleThickness = 40
        clipsToBounds = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func updateThickness() {
        guard let tv else { return }
        let digits = max(3, String(tv.lineCount).count)
        let w = CGFloat(digits) * 7 + 14
        if abs(w - ruleThickness) > 0.5 { ruleThickness = w }
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv else { return }
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()

        let vis = tv.visibleRect
        let first = tv.lineIndex(atY: vis.minY)
        let last = min(tv.lineIndex(atY: vis.maxY) + 1, tv.lineCount - 1)
        guard first <= last else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        for line in first...last {
            let r = tv.lineRect(line)
            let y0 = convert(NSPoint(x: 0, y: r.top), from: tv).y
            let y1 = convert(NSPoint(x: 0, y: r.bottom), from: tv).y
            let s = "\(line + 1)" as NSString
            let size = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: bounds.width - size.width - 6, y: y0 + ((y1 - y0) - size.height) / 2), withAttributes: attrs)
        }
    }
}

/// 左右ペインの間。対応する差分ブロックを帯で結び、矢印クリックで反映する。
final class GutterView: NSView {
    weak var host: TextDiffWindowController?
    var hits: [(rect: NSRect, hunk: Int, leftToRight: Bool)] = []

    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { true } set {} }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        host?.drawGutter(self)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for h in hits.reversed() where h.rect.contains(p) {
            host?.copyHunk(h.hunk, leftToRight: h.leftToRight)
            return
        }
    }

    override func scrollWheel(with event: NSEvent) {
        host?.leftScroll.scrollWheel(with: event)
    }
}
