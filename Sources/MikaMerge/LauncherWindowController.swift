import AppKit

private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
    (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                         options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
}

final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { droppedURLs(sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedURLs(sender)
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}

final class PathField: NSTextField {
    var onDrop: (([URL]) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { droppedURLs(sender).isEmpty ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedURLs(sender)
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}

final class LauncherWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    let leftField = PathField()
    let rightField = PathField()
    let ignoreField = NSTextField()

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 250),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "MikaMerge — 比較するファイル／ディレクトリ"
        super.init(window: w)
        w.delegate = self

        let content = DropView(frame: NSRect(x: 0, y: 0, width: 720, height: 250))
        content.onDrop = { [weak self] urls in self?.acceptDropped(urls, into: nil) }
        w.contentView = content

        leftField.placeholderString = "左ペイン：ファイルまたはディレクトリのパス"
        rightField.placeholderString = "右ペイン：ファイルまたはディレクトリのパス"
        ignoreField.placeholderString = "例: o, class, log, tmp（カンマ・空白区切り）"
        leftField.onDrop = { [weak self] urls in self?.acceptDropped(urls, into: self?.leftField) }
        rightField.onDrop = { [weak self] urls in self?.acceptDropped(urls, into: self?.rightField) }
        leftField.stringValue = Prefs.leftPath
        rightField.stringValue = Prefs.rightPath
        ignoreField.stringValue = Prefs.ignoreText
        ignoreField.delegate = self
        for f in [leftField, rightField, ignoreField] {
            f.lineBreakMode = .byTruncatingHead
            f.usesSingleLineMode = true
            f.cell?.isScrollable = true
            f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }

        let browseL = NSButton(title: "参照…", target: self, action: #selector(browse(_:)))
        browseL.tag = 0
        let browseR = NSButton(title: "参照…", target: self, action: #selector(browse(_:)))
        browseR.tag = 1

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "左:"), leftField, browseL],
            [NSTextField(labelWithString: "右:"), rightField, browseR],
            [NSTextField(labelWithString: "無視する拡張子:"), ignoreField, NSGridCell.emptyContentView],
        ])
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.columnSpacing = 8
        grid.rowSpacing = 10

        let hint = NSTextField(wrappingLabelWithString:
            "ファイル同士ならテキスト差分、ディレクトリ同士ならディレクトリ差分で開きます。\nこのウインドウやアプリアイコンにファイル／フォルダをドラッグ＆ドロップすることもできます。無視する拡張子はディレクトリ比較で使います。")
        hint.textColor = .secondaryLabelColor
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.translatesAutoresizingMaskIntoConstraints = false

        let swap = NSButton(title: "左右を入れ替え", target: self, action: #selector(swapPaths(_:)))
        let compare = NSButton(title: "比較", target: self, action: #selector(compare(_:)))
        compare.keyEquivalent = "\r"
        compare.bezelColor = .controlAccentColor
        let buttons = NSStackView(views: [swap, compare])
        buttons.translatesAutoresizingMaskIntoConstraints = false
        let newText = NSButton(title: "新規テキスト差分", target: AppDelegate.shared,
                               action: #selector(AppDelegate.newTextDiff(_:)))
        newText.toolTip = "左右が空の差分ウインドウを開き、テキストを貼り付けて比較します（⇧⌘N）"
        newText.translatesAutoresizingMaskIntoConstraints = false

        for v in [grid, hint, buttons, newText] as [NSView] { content.addSubview(v) }
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            leftField.widthAnchor.constraint(greaterThanOrEqualToConstant: 440),
            hint.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 12),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            buttons.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 14),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            newText.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            newText.centerYAnchor.constraint(equalTo: buttons.centerYAnchor),
            newText.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -12),
        ])
        w.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setPaths(left: String?, right: String?) {
        if let left { leftField.stringValue = left }
        if let right { rightField.stringValue = right }
    }

    private func acceptDropped(_ urls: [URL], into field: PathField?) {
        let paths = urls.map(\.path)
        if paths.count >= 2 {
            leftField.stringValue = paths[0]
            rightField.stringValue = paths[1]
        } else if let p = paths.first {
            if let field {
                field.stringValue = p
            } else if leftField.stringValue.isEmpty {
                leftField.stringValue = p
            } else {
                rightField.stringValue = p
            }
        }
    }

    @objc private func browse(_ sender: NSButton) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = sender.tag == 0 ? "左ペインのファイル／ディレクトリを選択" : "右ペインのファイル／ディレクトリを選択"
        let field = sender.tag == 0 ? leftField : rightField
        let current = PathUtil.normalize(field.stringValue)
        if !current.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        guard let w = window else { return }
        panel.beginSheetModal(for: w) { resp in
            if resp == .OK, let url = panel.url { field.stringValue = url.path }
        }
    }

    @objc private func swapPaths(_ sender: Any?) {
        let t = leftField.stringValue
        leftField.stringValue = rightField.stringValue
        rightField.stringValue = t
    }

    @objc private func compare(_ sender: Any?) {
        Prefs.leftPath = leftField.stringValue
        Prefs.rightPath = rightField.stringValue
        Prefs.ignoreText = ignoreField.stringValue
        AppDelegate.shared.openComparison(left: leftField.stringValue, right: rightField.stringValue,
                                          ignoreText: ignoreField.stringValue)
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === ignoreField { Prefs.ignoreText = ignoreField.stringValue }
    }
}
