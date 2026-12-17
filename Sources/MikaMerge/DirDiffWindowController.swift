import AppKit

final class DirTableView: NSTableView {
    var onEnter: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onEnter?() } else { super.keyDown(with: event) }
    }
}

final class DirDiffWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum SortMode: Int { case name = 0, status = 1 }

    let leftRoot: URL
    let rightRoot: URL
    let ignore: Set<String>

    private var entries: [DirEntry] = []
    private var shown: [DirEntry] = []
    private var sortMode: SortMode = .name
    private var ascending = true
    private var openDiffs: [String: TextDiffWindowController] = [:]
    private var scanGeneration = 0

    private let table = DirTableView()
    private let sortControl = NSSegmentedControl(labels: ["ファイル名", "差分有る無し"], trackingMode: .selectOne,
                                                 target: nil, action: nil)
    private let diffOnlyCheck = NSButton(checkboxWithTitle: "差分のみ表示", target: nil, action: nil)
    private let rescanButton = NSButton(title: "再比較", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let summaryLabel = NSTextField(labelWithString: "")

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return f
    }()
    private static let sizeFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    init(leftRoot: URL, rightRoot: URL, ignore: Set<String>) {
        self.leftRoot = leftRoot
        self.rightRoot = rightRoot
        self.ignore = ignore
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1150, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 700, height: 360)
        w.title = "\(leftRoot.lastPathComponent) ⇔ \(rightRoot.lastPathComponent)（ディレクトリ比較）"
        super.init(window: w)
        w.delegate = self
        buildUI()
        w.center()
        rescan()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - UI

    private func label(_ s: String, secondary: Bool = false) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.lineBreakMode = .byTruncatingHead
        t.isSelectable = true
        if secondary { t.textColor = .secondaryLabelColor }
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return t
    }

    private func legend(_ status: DirStatus) -> NSTextField {
        let t = NSTextField(labelWithString: "■ " + status.label)
        t.textColor = status.color
        t.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        return t
    }

    private func buildUI() {
        guard let root = window?.contentView else { return }

        let leftLabel = label("左: " + leftRoot.path)
        let rightLabel = label("右: " + rightRoot.path)
        let ignoreText = ignore.isEmpty ? "なし" : ignore.sorted().map { "." + $0 }.joined(separator: ", ")
        let ignoreLabel = label("無視する拡張子: " + ignoreText, secondary: true)

        sortControl.target = self
        sortControl.action = #selector(sortChanged(_:))
        sortControl.selectedSegment = 0
        diffOnlyCheck.target = self
        diffOnlyCheck.action = #selector(diffOnlyChanged(_:))
        rescanButton.target = self
        rescanButton.action = #selector(rescanClicked(_:))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        summaryLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)

        let controls = NSStackView()
        controls.orientation = .horizontal
        controls.spacing = 10
        for v in [NSTextField(labelWithString: "並び替え:"), sortControl, diffOnlyCheck, rescanButton, spinner, summaryLabel] {
            controls.addView(v, in: .leading)
        }
        for s in [DirStatus.different, .leftOnly, .rightOnly] { controls.addView(legend(s), in: .trailing) }
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [leftLabel, rightLabel, ignoreLabel, controls])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false
        controls.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true

        addColumn("path", "ファイル", 420, sortKey: "path")
        addColumn("status", "状態", 80, sortKey: "status")
        addColumn("lsize", "左 サイズ", 90, sortKey: nil)
        addColumn("ldate", "左 更新日時", 150, sortKey: nil)
        addColumn("rsize", "右 サイズ", 90, sortKey: nil)
        addColumn("rdate", "右 更新日時", 150, sortKey: nil)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = false
        table.rowHeight = 20
        table.style = .fullWidth
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected(_:))
        table.onEnter = { [weak self] in self?.openSelected(nil) }
        table.sortDescriptors = [NSSortDescriptor(key: "path", ascending: true)]

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let hint = NSTextField(labelWithString: "ダブルクリック（または Return）でテキスト差分を開きます")
        hint.textColor = .secondaryLabelColor
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(header)
        root.addSubview(scroll)
        root.addSubview(hint)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            hint.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            hint.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
    }

    private func addColumn(_ id: String, _ title: String, _ width: CGFloat, sortKey: String?) {
        let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        c.title = title
        c.width = width
        c.minWidth = 50
        if let sortKey { c.sortDescriptorPrototype = NSSortDescriptor(key: sortKey, ascending: true) }
        table.addTableColumn(c)
    }

    // MARK: - 比較

    private func rescan() {
        scanGeneration += 1
        let gen = scanGeneration
        spinner.startAnimation(nil)
        rescanButton.isEnabled = false
        summaryLabel.stringValue = "比較中…"
        summaryLabel.textColor = .secondaryLabelColor
        let l = leftRoot, r = rightRoot, ig = ignore
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = DirComparer.compare(leftRoot: l, rightRoot: r, ignore: ig) { done, total in
                DispatchQueue.main.async {
                    guard let self, gen == self.scanGeneration else { return }
                    self.summaryLabel.stringValue = "比較中… \(done) / \(total)"
                }
            }
            DispatchQueue.main.async {
                guard let self, gen == self.scanGeneration else { return }
                self.entries = result
                self.spinner.stopAnimation(nil)
                self.rescanButton.isEnabled = true
                self.applySortFilter()
            }
        }
    }

    /// 1ファイルだけ比較し直して一覧を更新する
    private func refreshEntry(_ rel: String) {
        let fm = FileManager.default
        let lu = leftRoot.appendingPathComponent(rel), ru = rightRoot.appendingPathComponent(rel)
        let le = fm.fileExists(atPath: lu.path), re = fm.fileExists(atPath: ru.path)
        entries.removeAll { $0.relPath == rel }
        if le || re {
            entries.append(DirComparer.makeEntry(rel: rel, left: le ? lu : nil, right: re ? ru : nil))
        }
        applySortFilter()
    }

    private func applySortFilter() {
        let selected = table.selectedRow >= 0 && table.selectedRow < shown.count ? shown[table.selectedRow].relPath : nil
        var list = diffOnlyCheck.state == .on ? entries.filter { $0.status.hasDiff } : entries
        let asc = ascending
        switch sortMode {
        case .name:
            list.sort {
                let r = $0.relPath.localizedStandardCompare($1.relPath)
                return asc ? r == .orderedAscending : r == .orderedDescending
            }
        case .status:
            list.sort {
                if $0.status != $1.status {
                    return asc ? $0.status.rawValue < $1.status.rawValue : $0.status.rawValue > $1.status.rawValue
                }
                return $0.relPath.localizedStandardCompare($1.relPath) == .orderedAscending
            }
        }
        shown = list
        table.reloadData()
        if let selected, let idx = shown.firstIndex(where: { $0.relPath == selected }) {
            table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        }
        updateSummary()
    }

    private func updateSummary() {
        let diff = entries.filter { $0.status == .different }.count
        let lo = entries.filter { $0.status == .leftOnly }.count
        let ro = entries.filter { $0.status == .rightOnly }.count
        let err = entries.filter { $0.status == .error }.count
        let total = diff + lo + ro + err
        var s = "全 \(entries.count) 件 ／ 差分あり \(total) 件（内容違い \(diff)・左のみ \(lo)・右のみ \(ro)"
        if err > 0 { s += "・エラー \(err)" }
        s += "）"
        summaryLabel.stringValue = s
        summaryLabel.textColor = total == 0 ? .systemGreen : .labelColor
    }

    @objc private func sortChanged(_ sender: NSSegmentedControl) {
        let key = sender.selectedSegment == 0 ? "path" : "status"
        table.sortDescriptors = [NSSortDescriptor(key: key, ascending: true)]
    }

    @objc private func diffOnlyChanged(_ sender: Any?) { applySortFilter() }
    @objc private func rescanClicked(_ sender: Any?) { rescan() }

    // MARK: - テーブル

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = tableView.sortDescriptors.first else { return }
        sortMode = d.key == "status" ? .status : .name
        ascending = d.ascending
        sortControl.selectedSegment = sortMode.rawValue
        applySortFilter()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, row < shown.count else { return nil }
        let e = shown[row]
        let id = col.identifier
        let cell: NSTableCellView
        if let c = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = c
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingMiddle
            cell.addSubview(tf)
            cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        guard let tf = cell.textField else { return cell }
        let isNumber = id.rawValue == "lsize" || id.rawValue == "rsize"
        tf.alignment = isNumber ? .right : .left
        switch id.rawValue {
        case "path": tf.stringValue = e.relPath
        case "status": tf.stringValue = e.status.label
        case "lsize": tf.stringValue = formatSize(e.leftSize)
        case "rsize": tf.stringValue = formatSize(e.rightSize)
        case "ldate": tf.stringValue = formatDate(e.leftDate)
        case "rdate": tf.stringValue = formatDate(e.rightDate)
        default: tf.stringValue = ""
        }
        tf.textColor = e.status == .same ? .labelColor : e.status.color
        let bold = e.status.hasDiff && (id.rawValue == "path" || id.rawValue == "status")
        tf.font = bold ? NSFont.systemFont(ofSize: 13, weight: .semibold) : NSFont.systemFont(ofSize: 13)
        tf.toolTip = id.rawValue == "path" ? e.relPath : nil
        return cell
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        guard row < shown.count else { return }
        rowView.backgroundColor = shown[row].status.rowColor ?? .clear
    }

    private func formatSize(_ v: Int64?) -> String {
        guard let v else { return "—" }
        return DirDiffWindowController.sizeFormatter.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    private func formatDate(_ d: Date?) -> String {
        guard let d else { return "—" }
        return DirDiffWindowController.dateFormatter.string(from: d)
    }

    // MARK: - テキスト差分を開く

    @objc private func openSelected(_ sender: Any?) {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard row >= 0, row < shown.count else { return }
        let rel = shown[row].relPath
        if let existing = openDiffs[rel], let w = existing.window, w.isVisible {
            w.makeKeyAndOrderFront(nil)
            return
        }
        let lu = leftRoot.appendingPathComponent(rel), ru = rightRoot.appendingPathComponent(rel)
        if BinaryCompare.handleIfBinary(left: lu, right: ru, window: window) {
            refreshEntry(rel)
            return
        }
        do {
            let c = try TextDiffWindowController(leftURL: lu, rightURL: ru, maximized: true)
            c.onSaved = { [weak self] _ in self?.refreshEntry(rel) }
            c.onClosed = { [weak self] _ in
                self?.openDiffs[rel] = nil
                self?.refreshEntry(rel)
            }
            openDiffs[rel] = c
            AppDelegate.shared.present(c)
        } catch {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = "このファイルは開けません"
            a.informativeText = error.localizedDescription
            if let w = window { a.beginSheetModal(for: w) } else { a.runModal() }
        }
    }
}
