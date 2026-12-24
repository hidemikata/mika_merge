import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate!

    private var launcher: LauncherWindowController?
    private var controllers: [NSWindowController] = []
    private var closeObservers: [ObjectIdentifier: NSObjectProtocol] = [:]
    private var openedByEvent = false
    /// アプリアイコンに1つだけドロップされたパス（次のドロップと組にする）
    private var pendingDropPath: String?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        // コマンドライン: MikaMerge <左> <右>
        let args = CommandLine.arguments.dropFirst().filter {
            !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: PathUtil.normalize($0))
        }
        if args.count == 2 {
            openedByEvent = true
            if !openComparison(left: args[0], right: args[1]) { showLauncher(left: args[0], right: args[1]) }
        }
        DispatchQueue.main.async {
            if !self.openedByEvent { self.showLauncher() }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showLauncher() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for c in controllers.compactMap({ $0 as? TextDiffWindowController }) where c.isModified {
            c.window?.makeKeyAndOrderFront(nil)
            if !c.confirmClose() { return .terminateCancel }
            c.forceClose = true
        }
        return .terminateNow
    }

    // アプリアイコン（Dock / Finder）へのドラッグ＆ドロップ
    func application(_ application: NSApplication, open urls: [URL]) {
        openedByEvent = true
        let paths = urls.map(\.path)
        if paths.count >= 2 {
            pendingDropPath = nil
            if paths.count > 2 { showError("ドロップできるのは2つまでです。最初の2つを比較します。") }
            if !openComparison(left: paths[0], right: paths[1]) { showLauncher(left: paths[0], right: paths[1]) }
        } else if let p = paths.first {
            if let pending = pendingDropPath, pending != p {
                pendingDropPath = nil
                if !openComparison(left: pending, right: p) { showLauncher(left: pending, right: p) }
            } else {
                pendingDropPath = p
                showLauncher(left: p, right: "")
            }
        }
    }

    // MARK: - ウインドウ

    func showLauncher(left: String? = nil, right: String? = nil) {
        if launcher == nil { launcher = LauncherWindowController() }
        launcher?.setPaths(left: left, right: right)
        launcher?.showWindow(nil)
        launcher?.window?.makeKeyAndOrderFront(nil)
    }

    func present(_ wc: NSWindowController) {
        controllers.append(wc)
        if let w = wc.window {
            closeObservers[ObjectIdentifier(wc)] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: w, queue: .main
            ) { [weak self, weak wc] _ in
                guard let self, let wc else { return }
                if let token = self.closeObservers.removeValue(forKey: ObjectIdentifier(wc)) {
                    NotificationCenter.default.removeObserver(token)
                }
                self.controllers.removeAll { $0 === wc }
                DispatchQueue.main.async { self.showLauncherIfNoWindows() }
            }
        }
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        (wc as? TextDiffWindowController)?.showFirstDiff()
    }

    private func showLauncherIfNoWindows() {
        let visible = NSApp.windows.contains { $0.isVisible && !($0 is NSPanel) }
        if !visible { showLauncher() }
    }

    /// 左右のパスを検証し、ファイルならテキスト差分、ディレクトリならディレクトリ差分を開く
    @discardableResult
    func openComparison(left: String, right: String, ignoreText: String? = nil) -> Bool {
        let l = PathUtil.normalize(left), r = PathUtil.normalize(right)
        if l.isEmpty || r.isEmpty {
            showError("左右両方のパスを指定してください。")
            return false
        }
        guard let lk = PathUtil.kind(l) else { showError("左のパスが存在しません。\n\(l)"); return false }
        guard let rk = PathUtil.kind(r) else { showError("右のパスが存在しません。\n\(r)"); return false }
        if lk != rk {
            showError("左右の種類が一致しません。\n左: \(lk.label)\n右: \(rk.label)\n\nファイル同士、またはディレクトリ同士を指定してください。")
            return false
        }
        switch lk {
        case .file:
            if BinaryCompare.handleIfBinary(left: URL(fileURLWithPath: l), right: URL(fileURLWithPath: r), window: nil) {
                pendingDropPath = nil
                return false
            }
            do {
                let c = try TextDiffWindowController(leftURL: URL(fileURLWithPath: l), rightURL: URL(fileURLWithPath: r),
                                                     maximized: false)
                present(c)
            } catch {
                showError(error.localizedDescription)
                return false
            }
        case .directory:
            let ignore = PathUtil.parseExtensions(ignoreText ?? Prefs.ignoreText)
            present(DirDiffWindowController(leftRoot: URL(fileURLWithPath: l, isDirectory: true),
                                            rightRoot: URL(fileURLWithPath: r, isDirectory: true), ignore: ignore))
        }
        pendingDropPath = nil
        launcher?.window?.orderOut(nil)
        return true
    }

    func showError(_ message: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "エラー"
        a.informativeText = message
        a.runModal()
    }

    @objc func newComparison(_ sender: Any?) { showLauncher() }

    @objc func newTextDiff(_ sender: Any?) {
        present(TextDiffWindowController(untitled: ()))
        launcher?.window?.orderOut(nil)
    }

    @objc func showAbout(_ sender: Any?) {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let credits = NSAttributedString(string: "テキスト／ディレクトリ差分ツール\nMIT License",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11),
                                                      .foregroundColor: NSColor.secondaryLabelColor,
                                                      .paragraphStyle: para])
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "Copyright © 2026 mikata",
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - メニュー

    private func buildMainMenu() {
        let main = NSMenu()

        func item(_ title: String, _ action: Selector?, _ key: String = "",
                  _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            i.tag = tag
            return i
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = m
            main.addItem(holder)
            return m
        }
        func key(_ fn: Int) -> String { String(Character(UnicodeScalar(UInt16(fn))!)) }

        _ = submenu("MikaMerge", [
            item("MikaMerge について", #selector(showAbout(_:)), target: self),
            .separator(),
            item("MikaMerge を隠す", #selector(NSApplication.hide(_:)), "h"),
            item("ほかを隠す", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("すべてを表示", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("MikaMerge を終了", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("ファイル", [
            item("新規比較…", #selector(newComparison(_:)), "n", target: self),
            item("新規テキスト差分", #selector(newTextDiff(_:)), "n", [.command, .shift], target: self),
            .separator(),
            item("保存", #selector(TextDiffWindowController.saveDocument(_:)), "s"),
            item("名前を付けて保存…", #selector(TextDiffWindowController.saveDocumentAs(_:)), "s", [.command, .shift]),
            .separator(),
            item("閉じる", #selector(NSWindow.performClose(_:)), "w"),
        ])
        let find = NSMenu(title: "検索")
        find.addItem(item("検索…", #selector(NSTextView.performTextFinderAction(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue))
        find.addItem(item("置換…", #selector(NSTextView.performTextFinderAction(_:)), "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue))
        find.addItem(item("次を検索", #selector(NSTextView.performTextFinderAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue))
        find.addItem(item("前を検索", #selector(NSTextView.performTextFinderAction(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue))
        let findItem = NSMenuItem(title: "検索", action: nil, keyEquivalent: "")
        findItem.submenu = find
        _ = submenu("編集", [
            item("取り消す", Selector(("undo:")), "z"),
            item("やり直す", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("カット", #selector(NSText.cut(_:)), "x"),
            item("コピー", #selector(NSText.copy(_:)), "c"),
            item("ペースト", #selector(NSText.paste(_:)), "v"),
            item("すべてを選択", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            findItem,
        ])
        _ = submenu("差分", [
            item("前の差分", #selector(TextDiffWindowController.prevDiff(_:)), key(NSUpArrowFunctionKey), [.command, .option]),
            item("次の差分", #selector(TextDiffWindowController.nextDiff(_:)), key(NSDownArrowFunctionKey), [.command, .option]),
            .separator(),
            item("左 → 右 へ反映", #selector(TextDiffWindowController.copyLeftToRight(_:)), key(NSRightArrowFunctionKey), [.command, .option]),
            item("右 → 左 へ反映", #selector(TextDiffWindowController.copyRightToLeft(_:)), key(NSLeftArrowFunctionKey), [.command, .option]),
            .separator(),
            item("すべて 左 → 右 へ反映", #selector(TextDiffWindowController.copyAllLeftToRight(_:))),
            item("すべて 右 → 左 へ反映", #selector(TextDiffWindowController.copyAllRightToLeft(_:))),
        ])
        let windowMenu = submenu("ウインドウ", [
            item("しまう", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("拡大／縮小", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("すべてを手前に移動", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}
