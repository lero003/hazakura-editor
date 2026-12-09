import AppKit
import HazakuraNextCore
import SwiftUI

/// AppKit owns the single window and both exit paths; SwiftUI owns its contents.
@MainActor
final class ScratchApplicationDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    private static let tabComparisonMenuTag = 0x485A

    private struct TabComparisonTarget {
        let beforeID: UUID
        let afterID: UUID
    }
    typealias SaveBeforeClose = @MainActor () -> Void
    typealias PresentExit = @MainActor (NSWindow, WindowExitGate.Ticket, SaveBeforeClose?, @escaping @MainActor (Bool) -> Void) -> Void
    typealias ReplyToQuit = @MainActor (NSApplication, Bool) -> Void

    let source: String
    private(set) var window: NSWindow?
    private(set) var session: WorkspaceSession?
    private var helpWindow: NSWindow?
    private var updateWindow: NSWindow?
    private let showsDevelopmentMenu: Bool
    private let isDirectRelease: Bool
    private var exitGate = WindowExitGate()
    private var presentedExit: WindowExitGate.Ticket?
    private var isSavingBeforeExit = false
    private var startupDocuments: SystemDocumentSelection? = SystemDocumentSelection()
    private(set) var exitCleanupTask: Task<Void, Never>?
    private let recovery: RecoveryCheckpointQueue?
    private let recoveryUnavailable: Bool
    private let bookCompositionStore: BookCompositionStore?
    private let appearanceStore: AppearancePreferenceStore?
    private let recentWorkspaceStore: RecentWorkspaceStore?
    let savedVersionHistoryStore: SavedVersionHistoryStore?
    private let assistSystemCoordinator: AssistGenerationCoordinator?
    private let coreAIManagementAccess: CoreAIModelManagement.Access?
    private var supportsCoreAIManagement: Bool {
        supportsSystemAssist && assistSystemCoordinator?.hasCoreAI == true && coreAIManagementAccess != nil
    }
    private var workspaceAssist: WorkspaceAssistController?
    private var supportsSystemAssist: Bool { assistSystemCoordinator != nil && recovery != nil && !recoveryUnavailable }
    private let windowTitle: String
    private let applicationName: String
    private let presentExit: PresentExit
    private let replyToQuit: ReplyToQuit

    init(
        source: String,
        recovery: RecoveryCheckpointQueue? = nil,
        recoveryUnavailable: Bool = false,
        bookCompositionStore: BookCompositionStore? = nil,
        appearanceStore: AppearancePreferenceStore? = nil,
        recentWorkspaceStore: RecentWorkspaceStore? = nil,
        savedVersionHistoryStore: SavedVersionHistoryStore? = nil,
        assistSystemCoordinator: AssistGenerationCoordinator? = nil,
        coreAIManagementAccess: CoreAIModelManagement.Access? = nil,
        windowTitle: String = "Hazakura Editor Next — 開発用",
        applicationName: String = "Hazakura Editor Next",
        showsDevelopmentMenu: Bool = true,
        isDirectRelease: Bool = false,
        presentExit: PresentExit? = nil,
        replyToQuit: @escaping ReplyToQuit = { $0.reply(toApplicationShouldTerminate: $1) }
    ) {
        self.showsDevelopmentMenu = showsDevelopmentMenu
        self.isDirectRelease = isDirectRelease
        self.source = source
        self.recovery = recovery
        self.recoveryUnavailable = recoveryUnavailable
        self.bookCompositionStore = bookCompositionStore
        self.appearanceStore = appearanceStore
        self.recentWorkspaceStore = recentWorkspaceStore
        if recovery == nil || recoveryUnavailable {
            self.savedVersionHistoryStore = nil
        } else if let savedVersionHistoryStore {
            // Candidates inject a store from their validated sandbox home.
            self.savedVersionHistoryStore = savedVersionHistoryStore
        } else {
            self.savedVersionHistoryStore = Self.developmentHistoryStore()
        }
        self.assistSystemCoordinator = isDirectRelease ? nil : assistSystemCoordinator
        self.coreAIManagementAccess = isDirectRelease ? nil : coreAIManagementAccess
        self.windowTitle = windowTitle
        self.applicationName = applicationName
        let includesRecovery = recovery != nil
        self.presentExit = presentExit ?? { window, ticket, save, completion in
            Self.presentNativeExit(window, ticket, includesRecovery: includesRecovery,
                                   language: appearanceStore?.loadMenuLanguage() ?? .japanese, save: save, completion)
        }
        self.replyToQuit = replyToQuit
    }

    private static func developmentHistoryStore() -> SavedVersionHistoryStore? {
        #if HAZAKURA_DIRECT_RELEASE
        return nil
        #else
        guard Bundle.main.bundleIdentifier == AssistCoreAIXPCServiceListener.hostID,
              let directory = try? SavedVersionHistoryStore.defaultDirectory() else { return nil }
        return SavedVersionHistoryStore(directory: directory)
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let store = appearanceStore, store.needsInitialLanguageChoice {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "表示言語 / App Language"
            alert.informativeText = "あとから設定で変更できます。You can change this in Settings."
            if isDirectRelease {
                alert.informativeText += "\n\nこのGitHub版は別アプリです。設定・保存版履歴・復旧は引き継ぎません。必要な下書きは旧版でファイルに保存してから開いてください。\n\nThis GitHub edition installs separately. Settings, version history and recovery do not carry over. Save any drafts as files in the older app before opening them here."
            }
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 28), pullsDown: false)
            let languages = WorkspaceMenuLanguage.allCases
            picker.addItems(withTitles: languages.map(\.optionTitle))
            let preferred = Bundle.preferredLocalizations(from: ["ja", "en"]).first
            picker.selectItem(at: languages.firstIndex(of: preferred == "en" ? .english : .japanese) ?? 0)
            alert.accessoryView = picker
            alert.addButton(withTitle: "続ける / Continue")
            if alert.runModal() == .alertFirstButtonReturn, languages.indices.contains(picker.indexOfSelectedItem) {
                store.finishInitialLanguageChoice(languages[picker.indexOfSelectedItem])
            }
        } else if let store = appearanceStore {
            // An existing explicit language is a completed choice, including after a later change to Japanese.
            store.finishInitialLanguageChoice(store.loadMenuLanguage())
        }
        installMenus()
        showWindow()
        finishStartupDocumentDelivery()
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if startupDocuments != nil {
            startupDocuments?.append(urls)
            return
        }
        guard !urls.isEmpty else { return }
        if presentedExit != nil {
            session?.noticeBlockedSystemDocumentOpen()
            return
        }
        var selection = SystemDocumentSelection()
        selection.append(urls)
        if application.isHidden { application.unhide(nil) }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow()
        session?.requestSystemDocumentOpen(selection)
    }

    func finishStartupDocumentDelivery() {
        guard let session, let selection = startupDocuments else { return }
        startupDocuments = nil
        if selection.isEmpty {
            session.restoreWorkspaceOnLaunch()
        } else {
            session.requestSystemDocumentOpen(selection)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, presentedExit == nil {
            let needsRestore = window == nil
            showWindow()
            if needsRestore { session?.restoreWorkspaceOnLaunch() }
        }
        return true
    }

    private func showWindow() {
        prepareWindow().makeKeyAndOrderFront(nil)
    }

    func prepareWindow(makeWindow: (() -> NSWindow)? = nil) -> NSWindow {
        if let window { return window }
        let session = WorkspaceSession(source: source, recovery: recovery, recoveryUnavailable: recoveryUnavailable,
                                       bookCompositionStore: bookCompositionStore, appearanceStore: appearanceStore,
                                       recentWorkspaceStore: recentWorkspaceStore,
                                       assistSystemCoordinator: assistSystemCoordinator,
                                       coreAIManagementAccess: supportsCoreAIManagement ? coreAIManagementAccess : nil,
                                       savedVersionHistoryStore: savedVersionHistoryStore,
                                       isDirectRelease: isDirectRelease,
                                       onMenuLanguageChange: { [weak self] in self?.installMenus() })
        let window = makeWindow?() ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        self.window = window
        self.session = session
        session.window = window
        if supportsSystemAssist {
            workspaceAssist = WorkspaceAssistController(session: session)
            session.localAssistController = workspaceAssist
        }
        session.restoreAppearance()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.title = windowTitle
        // The SwiftUI workspace owns the visible title row; the native title bar is
        // only the traffic-light lane. Keep the standard close/zoom behavior intact.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.contentViewController = NSHostingController(rootView: ScratchWorkspaceView(session: session))
        window.setContentSize(NSSize(width: 1_280, height: 820))
        window.center()
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window, let session, presentedExit == nil else { return false }
        if let notice = session.assistCloseNotice {
            session.exitNotice = notice
            return false
        }
        switch exitGate.request(.window, tabs: session.tabs,
                                busy: session.isBusy || session.hasNativeMarkedText || sender.attachedSheet != nil) {
        case .allow:
            // Keep the in-process workspace available for Dock reopen. Quit and
            // a confirmed discard still take their original teardown paths.
            hideWorkspaceWindow(sender)
            return false
        case .blocked:
            break
        case .confirm(let ticket):
            confirm(ticket, in: sender) { [weak sender] discard in
                // Native close bypasses windowShouldClose only for this revalidated decision.
                if discard { sender?.close() }
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        workspaceAssist?.abandon()
        workspaceAssist = nil
        session?.invalidateTabDiscard()
        session?.rememberWorkspaceTabsOnExit()
        session?.clearFolderCatalog()
        if let id = session?.bookPreviewRequest?.id { session?.dismissBookPreview(id) }
        if let id = session?.appearanceSettingsRequest?.id { session?.dismissAppearanceSettings(id) }
        if let id = session?.savedHistoryPanel?.id { session?.dismissSavedHistory(id) }
        session?.window = nil
        window = nil
        session = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // AppKit expects a single reply for the active deferred termination request.
        if let presentedExit {
            return presentedExit.destination == .application ? .terminateLater : .terminateCancel
        }
        guard let window, let session else { return .terminateNow }
        if let notice = session.assistCloseNotice {
            session.exitNotice = notice
            return .terminateCancel
        }
        switch exitGate.request(.application, tabs: session.tabs,
                                busy: session.isBusyForApplicationQuit || session.hasNativeMarkedText || window.attachedSheet != nil) {
        case .allow:
            if let id = session.systemDocumentRequestID { session.cancelSystemDocumentOpen(id) }
            return .terminateNow
        case .blocked:
            return .terminateCancel
        case .confirm(let ticket):
            confirm(ticket, in: window) { [replyToQuit] discard in replyToQuit(sender, discard) }
            return .terminateLater
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        session?.rememberWorkspaceTabsOnExit()
    }

    private func hideWorkspaceWindow(_ window: NSWindow) {
        workspaceAssist?.stop()
        window.orderOut(nil)
    }

    private func confirm(_ ticket: WindowExitGate.Ticket, in window: NSWindow, finish: @escaping (Bool) -> Void) {
        presentedExit = ticket
        let save: SaveBeforeClose?
        if let targets = session?.exitSaveTargets, targets.count == ticket.count, !targets.isEmpty {
            save = { [weak self, weak window] in
                guard let self, self.presentedExit == ticket, self.exitCleanupTask == nil, !self.isSavingBeforeExit else { return }
                guard let window, window === self.window, let session = self.session else {
                    self.presentedExit = nil
                    self.exitGate = WindowExitGate()
                    finish(false)
                    return
                }
                let stillSaveable = session.exitSaveTargets == targets && window.attachedSheet == nil
                guard self.exitGate.approveSaveBeforeExit(ticket, tabs: session.tabs, busy: !stillSaveable) else {
                    self.presentedExit = nil
                    let language = session.savedMenuLanguage
                    session.exitNotice = language.title("状態が変わったため、保存せずにウィンドウを残しました。",
                        "The state changed. Nothing was saved, and the window is still open.",
                        "じょうたいがかわったため、ほぞんせずにうぃんどうをのこしました。")
                    finish(false)
                    return
                }
                // Keep the deferred quit reserved while the writer or save panel owns the request.
                self.isSavingBeforeExit = true
                session.saveDraftsBeforeExit(targets) { [weak self, weak window, weak session] ready in
                    guard let self, self.presentedExit == ticket, self.isSavingBeforeExit else { return }
                    self.isSavingBeforeExit = false
                    self.presentedExit = nil
                    let ownsWindow = window != nil && session != nil && self.window === window && self.session === session
                    if ticket.destination == .application {
                        finish(ready && ownsWindow)
                    } else if ready, ownsWindow, let window {
                        self.hideWorkspaceWindow(window)
                    }
                }
            }
        } else {
            save = nil
        }
        presentExit(window, ticket, save) { [weak self, weak window] discard in
            guard let self, presentedExit == ticket, exitCleanupTask == nil, !isSavingBeforeExit else { return }
            guard let window, window === self.window, let session else {
                presentedExit = nil
                exitGate = WindowExitGate()
                finish(false)
                return
            }
            let accepted = exitGate.resolve(ticket, discard: discard, tabs: session.tabs,
                                            busy: session.isBusy || session.hasNativeMarkedText || session.hasUnconfirmedAssistEdit)
            guard accepted, recovery != nil else {
                presentedExit = nil
                if discard && !accepted {
                    session.exitNotice = session.assistCloseNotice ?? "原稿の状態が変わったため、閉じませんでした。操作をやり直してください。"
                }
                finish(accepted)
                return
            }

            guard let confirmed = session.reserveExitDiscard() else {
                presentedExit = nil
                finish(false)
                return
            }
            exitCleanupTask = Task {
                await session.finishExitDiscard(confirmed) { ready in
                    finish(ready && self.session === session)
                    self.exitCleanupTask = nil
                    self.presentedExit = nil
                }
            }
        }
    }

    private static func presentNativeExit(
        _ window: NSWindow,
        _ ticket: WindowExitGate.Ticket,
        includesRecovery: Bool,
        language: WorkspaceMenuLanguage,
        save: SaveBeforeClose?,
        _ completion: @escaping @MainActor (Bool) -> Void
    ) {
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        let scope: DraftDiscardAlert.Scope = ticket.destination == .application
            ? .application(count: ticket.count) : .window(count: ticket.count)
        let alert = DraftDiscardAlert.make(scope: scope, language: language, includesRecovery: includesRecovery,
                                           offersSaveAndClose: save != nil)
        let sheet = alert.window
        alert.beginSheetModal(for: window) { [weak window] result in
            guard let save, result == .alertThirdButtonReturn else {
                completion(result == .alertSecondButtonReturn)
                return
            }
            Task { @MainActor [weak window] in
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(2)
                while let window, window.attachedSheet === sheet || sheet.sheetParent != nil {
                    guard window.isVisible, clock.now < deadline else { break }
                    do { try await clock.sleep(for: .milliseconds(20)) } catch { break }
                }
                guard !Task.isCancelled, let window, window.isVisible,
                      window.attachedSheet == nil, sheet.sheetParent == nil else {
                    completion(false)
                    return
                }
                save()
            }
        }
    }

    // Keep standard text actions on the responder chain; app-specific actions share the window's session.
    private func installMenus() {
        let menu = makeMainMenu()
        NSApp.mainMenu = menu
        NSApp.helpMenu = menu.items.last?.submenu
    }

    func makeMainMenu() -> NSMenu {
        let language = appearanceStore?.loadMenuLanguage() ?? .japanese
        let bar = NSMenu()
        let app = addMenu(applicationName, to: bar)
        let about = app.addItem(withTitle: EditorHelpTopic.about.title(language), action: #selector(openHelp(_:)), keyEquivalent: "")
        about.representedObject = EditorHelpTopic.about.rawValue
        about.target = self
        if isDirectRelease || showsDevelopmentMenu {
            addCommand(language.title("アップデートを確認…", "Check for Updates…", "あっぷでーとをかくにん…"), #selector(checkForUpdates(_:)), "", to: app)
        }
        app.addItem(.separator())
        if appearanceStore != nil {
            addCommand(language.title("設定…", "Settings…", "せってい…"), #selector(openAppearanceSettings(_:)), ",", to: app)
            app.addItem(.separator())
        }
        app.addItem(withTitle: language.title("\(applicationName) を隠す", "Hide \(applicationName)", "\(applicationName) をかくす"),
                    action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: language.title("\(applicationName) を終了", "Quit \(applicationName)", "\(applicationName) をおわる"),
                    action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = addMenu(language.fileMenu, to: bar)
        file.delegate = self
        let supportsEditableOriginals = session?.supportsEditableOriginals ?? (recovery != nil && !recoveryUnavailable)
        addCommand(language.title("新規タブ", "New Tab", "あたらしいたぶ"), #selector(newTab(_:)), "t", to: file)
        if supportsEditableOriginals {
            addCommand(language.title("開く…", "Open…", "ひらく…"), #selector(openForEditing(_:)), "o", to: file)
        }
        addCommand(language.title("ワークスペースフォルダを開く…", "Open Workspace Folder…", "わーくすぺーすふぉるだをひらく…"), #selector(openWorkspaceFolder(_:)), "O", to: file)
        if recentWorkspaceStore != nil {
            addCommand(language.recentWorkspaceTitle(name: nil), #selector(openRecentWorkspace(_:)), "", to: file)
        }
        addCommand(language.quickOpenTitle, #selector(quickOpen(_:)), "p", to: file)
        addCommand(language.openFile, #selector(openFile(_:)), supportsEditableOriginals ? "" : "o", to: file)
        addCommand(language.title("画像を開く…", "Open Image…", "がぞうをひらく…"), #selector(openImagePreview(_:)), "", to: file)
        file.addItem(.separator())
        if supportsEditableOriginals {
            addCommand(language.title("保存", "Save", "ほぞん"), #selector(saveDocument(_:)), "s", to: file)
            addCommand(language.saveAsTitle, #selector(saveAs(_:)), "s", to: file, modifiers: [.command, .shift])
        }
        addCommand(language.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…"), #selector(saveCopy(_:)), "", to: file)
        let exportMenu = addMenu(language.title("書き出す", "Export", "かきだす"), to: file)
        addCommand(language.title("HTMLを書き出す…", "Export HTML…", "HTMLにかきだす…"), #selector(exportHTML(_:)), "", to: exportMenu)
        addCommand(language.title("PDFを書き出す…", "Export PDF…", "PDFにかきだす…"), #selector(exportPDF(_:)), "", to: exportMenu)
        addCommand(language.title("EPUBを書き出す…", "Export EPUB…", "EPUBにかきだす…"), #selector(exportEPUB(_:)), "", to: exportMenu)
        file.addItem(.separator())
        addCommand(language.compareOriginal, #selector(compareOriginal(_:)), "", to: file)
        let compareTabs = NSMenuItem(title: language.compareWithTab, action: nil, keyEquivalent: "")
        compareTabs.tag = Self.tabComparisonMenuTag
        compareTabs.submenu = NSMenu(title: language.compareWithTab)
        compareTabs.isEnabled = false
        file.addItem(compareTabs)
        if savedVersionHistoryStore != nil {
            addCommand(language.title("保存版履歴…", "Saved Version History…", "ほぞんばんの りれき…"),
                       #selector(showSavedHistory(_:)), "", to: file)
        }
        if recovery != nil {
            addCommand(language.restoreDraftsTitle, #selector(restoreDrafts(_:)), "", to: file, help: language.restoreDraftsHelp)
        }
        file.addItem(.separator())
        let openEncodings = addMenu(language.openWithEncoding, to: file)
        if supportsEditableOriginals {
            addCommand(language.title("Shift-JISで編集用に開く…", "Open as Shift-JIS for Editing…", "Shift-JISでへんしゅうようにひらく…"), #selector(editShiftJIS(_:)), "", to: openEncodings)
            addCommand(language.title("EUC-JPで編集用に開く…", "Open as EUC-JP for Editing…", "EUC-JPでへんしゅうようにひらく…"), #selector(editEUCJP(_:)), "", to: openEncodings)
            openEncodings.addItem(.separator())
        }
        addCommand(language.title("Shift-JISで開く（読み取り専用）…", "Open as Shift-JIS (Read-Only)…", "Shift-JISでひらく（よみとりせんよう）…"), #selector(openShiftJIS(_:)), "", to: openEncodings)
        addCommand(language.title("EUC-JPで開く（読み取り専用）…", "Open as EUC-JP (Read-Only)…", "EUC-JPでひらく（よみとりせんよう）…"), #selector(openEUCJP(_:)), "", to: openEncodings)
        let copyEncodings = addMenu(language.title("文字コードを指定してコピーを保存", "Save a Copy with Encoding", "もじこーどをえらんでこぴーをほぞん"), to: file)
        for (index, encoding) in Self.copyEncodings.enumerated() {
            let name = encoding.displayName(in: language)
            let title = language.title("コピーを\(name)で保存…", "Save a Copy as \(name)…", "こぴーを\(name)でほぞん…")
            let item = copyEncodings.addItem(withTitle: title, action: #selector(saveEncodedCopy(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
        }
        let moreFile = addMenu(language.title("その他", "More", "そのた"), to: file)
        let reopenEncodings = addMenu(language.title("選択中の原稿を文字コード指定で読み直す", "Reopen Current Manuscript with Encoding", "えらんだげんこうをもじこーどをえらんでよみなおす"), to: moreFile)
        addCommand(language.title("UTF-8／BOM付きUTF-16で読み直す…", "Reopen as UTF-8 or UTF-16 with BOM…", "UTF-8／BOMつきUTF-16でよみなおす…"), #selector(reopenUnicode(_:)), "", to: reopenEncodings)
        addCommand(language.title("Shift-JISで読み直す…", "Reopen as Shift-JIS…", "Shift-JISでよみなおす…"), #selector(reopenShiftJIS(_:)), "", to: reopenEncodings)
        addCommand(language.title("EUC-JPで読み直す…", "Reopen as EUC-JP…", "EUC-JPでよみなおす…"), #selector(reopenEUCJP(_:)), "", to: reopenEncodings)
        addCommand(language.title("フォルダのファイル一覧…", "List Files in Folder…", "ふぉるだのふぁいるいちらん…"), #selector(showFolderCatalog(_:)), "", to: moreFile)
        addCommand(language.checkOriginalDisk, #selector(checkOriginalDisk(_:)), "", to: moreFile)
        addCommand(language.title("編集用コピーを開く", "Open Editable Copy", "へんしゅうようのこぴーをひらく"), #selector(makeEditableCopy(_:)), "", to: moreFile)
        let okf = addMenu("OKF v0.2", to: moreFile)
        for (index, action) in OKFAction.allCases.enumerated() {
            let item = okf.addItem(withTitle: action.title(language), action: #selector(openOKF(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
        }
        file.addItem(.separator())
        addCommand(language.title("選択中のタブを閉じる", "Close Current Tab", "えらんだたぶをとじる"), #selector(closeTab(_:)), "w", to: file)
        let closeWindow = file.addItem(withTitle: language.title("ウィンドウを閉じる", "Close Window", "うぃんどうをとじる"),
                                       action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        closeWindow.keyEquivalentModifierMask = [.command, .shift]

        let edit = addMenu(language.title("編集", "Edit", "へんしゅう"), to: bar)
        addCommand(language.title("取り消す", "Undo", "とりけす"), #selector(undo(_:)), "z", to: edit)
        addCommand(language.title("やり直す", "Redo", "やりなおす"), #selector(redo(_:)), "Z", to: edit)
        edit.addItem(.separator())
        edit.addItem(withTitle: language.title("カット", "Cut", "きりとる"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: language.title("コピー", "Copy", "こぴー"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: language.title("ペースト", "Paste", "はりつける"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: language.title("すべてを選択", "Select All", "すべてえらぶ"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        addCommand(language.title("選択範囲を太字にする（Markdown）", "Bold Selection (Markdown)", "えらんだぶんをふとじにする（Markdown）"),
                   #selector(boldSelectedMarkdown(_:)), "b", to: edit)
        addCommand(language.title("選択範囲を斜体にする（Markdown）", "Italicize Selection (Markdown)", "えらんだぶんをしゃたいにする（Markdown）"),
                   #selector(italicizeSelectedMarkdown(_:)), "i", to: edit)
        addCommand(language.title("選択範囲をインラインコードにする（Markdown）", "Make Selection Inline Code (Markdown)",
                                  "えらんだぶんをいんらいんこーどにする（Markdown）"),
                   #selector(makeSelectedMarkdownInlineCode(_:)), "", to: edit)
        addCommand(language.title("リストを続ける（Markdown）", "Continue Markdown List", "りすとをつづける（Markdown）"),
                   #selector(continueMarkdownList(_:)), "", to: edit)
        addCommand(language.title("リストの字下げを増やす（Markdown）", "Increase Markdown List Indent", "りすとのじさげをふやす（Markdown）"),
                   #selector(increaseMarkdownListIndentation(_:)), "", to: edit)
        addCommand(language.title("リストの字下げを減らす（Markdown）", "Decrease Markdown List Indent", "りすとのじさげをへらす（Markdown）"),
                   #selector(decreaseMarkdownListIndentation(_:)), "", to: edit)
        addCommand(language.title("画像参照を挿入…", "Insert Image Reference…", "がぞうさんしょうをいれる…"),
                   #selector(insertImageReference(_:)), "", to: edit)
        edit.addItem(.separator())
        addCommand(language.title("原文を検索…", "Find in Source…", "げんぶんをさがす…"), #selector(searchSource(_:)), "f", to: edit)
        addCommand(language.title("次の一致へ", "Find Next", "つぎのいっちへ"), #selector(findNextSourceMatch(_:)), "g", to: edit)
        addCommand(language.title("前の一致へ", "Find Previous", "まえのいっちへ"), #selector(findPreviousSourceMatch(_:)), "g", to: edit, modifiers: [.command, .shift])
        addCommand(language.workspaceSourceSearchTitle, #selector(searchWorkspaceSource(_:)), "f", to: edit, modifiers: [.command, .shift])
        if supportsSystemAssist {
            edit.addItem(.separator())
            let hasCoreAI = assistSystemCoordinator?.hasCoreAI == true
            let systemTitle = hasCoreAI
                ? language.title("選択範囲を System で整える", "Refine Selection with System", "えらんだぶんを System でととのえる")
                : language.title("選択範囲を自然な文に整える（オンデバイス）", "Refine Selection (On Device)", "えらんだぶんをしぜんにととのえる（おんでばいす）")
            addCommand(systemTitle, #selector(requestSystemAssist(_:)), "", to: edit)
            let conciseSystemTitle = hasCoreAI
                ? language.title("選択範囲を System で短く整える", "Shorten Selection with System", "えらんだぶんを System でみじかくととのえる")
                : language.title("選択範囲を短く整える（オンデバイス）", "Shorten Selection (On Device)", "えらんだぶんをみじかくととのえる（おんでばいす）")
            addCommand(conciseSystemTitle, #selector(requestConciseSystemAssist(_:)), "", to: edit)
            let systemInstructionTitle = hasCoreAI
                ? language.title("選択範囲を System で整える（指示を入力）…", "Refine Selection with Custom Instructions (System)…",
                                 "えらんだぶんを System でととのえる（しじをいれる）…")
                : language.title("選択範囲を指示に沿って整える（オンデバイス）…", "Refine Selection with Custom Instructions (On Device)…",
                                 "えらんだぶんをしじにそってととのえる（おんでばいす）…")
            addCommand(systemInstructionTitle, #selector(requestSystemInstruction(_:)), "", to: edit)
            if hasCoreAI {
                addCommand(language.title("選択範囲を Core AI で整える（Gemma 4 E4B v2）",
                                          "Refine Selection with Core AI (Gemma 4 E4B v2)",
                                          "えらんだぶんを Core AI でととのえる（Gemma 4 E4B v2）"),
                           #selector(requestCoreAIAssist(_:)), "", to: edit)
                addCommand(language.title("選択範囲を Core AI で整える（指示を入力）…",
                                          "Refine Selection with Custom Instructions (Core AI)…",
                                          "えらんだぶんを Core AI でととのえる（しじをいれる）…"),
                           #selector(requestCoreAIInstruction(_:)), "", to: edit)
            }
            addCommand(language.title("候補の生成を中止", "Stop Generating Suggestion", "こうほをつくるのをやめる"), #selector(stopSystemAssist(_:)), "", to: edit)
            addCommand(language.title("直近の採用差分…", "Last Applied Diff…", "さいごにさいようしたさぶん…"), #selector(showAppliedAssistReview(_:)), "", to: edit)
        }
        if supportsCoreAIManagement {
            addCommand(language.title("Core AIモデルを管理…", "Manage Core AI Model…", "Core AIもでるをかんり…"),
                       #selector(openCoreAIManagement(_:)), "", to: edit)
        }
        let view = addMenu(language.title("表示", "View", "ひょうじ"), to: bar)
        addCommand(language.title("コマンドを検索…", "Find a Command…", "こまんどをさがす…"), #selector(openCommandPalette(_:)), "p", to: view, modifiers: [.command, .shift])
        addCommand(language.title("原文の行へ移動…", "Go to Source Line…", "げんぶんのぎょうへいどう…"), #selector(jumpToSourceLine(_:)), "l", to: view)
        addCommand(language.title("原文の見出しへ移動…", "Go to Source Heading…", "げんぶんのみだしへいどう…"), #selector(jumpToSourceHeading(_:)), "", to: view)
        view.addItem(.separator())
        addCommand(language.title("Markdownプレビュー…", "Markdown Preview…", "Markdownぷれびゅー…"), #selector(previewMarkdown(_:)), "", to: view)
        addCommand(language.title("開いている原稿を続けて読む…", "Read Open Manuscripts Together…", "ひらいているげんこうをつづけてよむ…"), #selector(previewBook(_:)), "", to: view)
        addCommand(language.title("表示中のフォルダの原稿を続けて読む…", "Read Manuscripts in Current Folder…",
                                  "ひょうじちゅうのふぉるだのげんこうをつづけてよむ…"), #selector(previewWorkspaceBook(_:)), "", to: view)
        view.addItem(.separator())
        addCommand(language.title("えるモード", "L Mode", "えるもーど"), #selector(toggleLMode(_:)), "l", to: view, modifiers: [.command, .shift])
        addCommand(language.title("集中表示", "Focus View", "しゅうちゅうひょうじ"), #selector(toggleZenMode(_:)), "j", to: view, modifiers: [.command, .shift])
        view.addItem(.separator())
        let sidebarItem = view.addItem(withTitle: WorkspaceSession.SidePane.documents.menuTitle(in: language),
                                       action: #selector(toggleSidePane(_:)), keyEquivalent: "")
        sidebarItem.target = self
        sidebarItem.tag = WorkspaceSession.SidePane.documents.rawValue
        let appearanceMenu = addMenu(language.title("外観", "Appearance", "がいかん"), to: view)
        for choice in WorkspaceSession.Appearance.allCases {
            let item = appearanceMenu.addItem(withTitle: choice.menuTitle(in: language), action: #selector(chooseAppearance(_:)), keyEquivalent: "")
            item.target = self
            item.tag = choice.rawValue
        }
        view.addItem(.separator())
        // AppKit delivers Shift-Tab as NSBackTabCharacter, not a plain Tab with Shift.
        addCommand(language.title("前のタブ", "Previous Tab", "まえのたぶ"), #selector(selectPreviousTab(_:)), "\u{19}", to: view, modifiers: [.control, .shift])
        addCommand(language.title("次のタブ", "Next Tab", "つぎのたぶ"), #selector(selectNextTab(_:)), "\t", to: view, modifiers: .control)
        addCommand(language.title("選択中のタブを左へ移動", "Move Selected Tab Left", "えらんだたぶをひだりへいどう"),
                   #selector(moveSelectedTabLeft(_:)), "", to: view)
        addCommand(language.title("選択中のタブを右へ移動", "Move Selected Tab Right", "えらんだたぶをみぎへいどう"),
                   #selector(moveSelectedTabRight(_:)), "", to: view)
        if showsDevelopmentMenu {
            let development = addMenu(language.title("開発用", "Development", "かいはつよう"), to: bar)
            addCommand(language.title("提案差分の表示サンプル…", "Suggestion Diff Sample…", "ていあんさぶんのひょうじさんぷる…"), #selector(showAssistReviewSample(_:)), "", to: development)
        }
        let help = addMenu(language.title("ヘルプ", "Help", "へるぷ"), to: bar)
        for topic in EditorHelpTopic.allCases {
            let item = help.addItem(withTitle: topic.title(language), action: #selector(openHelp(_:)), keyEquivalent: topic == .guide ? "?" : "")
            item.representedObject = topic.rawValue
            item.target = self
        }
        return bar
    }

    private func addMenu(_ title: String, to bar: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        bar.addItem(item)
        return menu
    }

    private func addCommand(_ title: String, _ action: Selector, _ key: String, to menu: NSMenu,
                            modifiers: NSEvent.ModifierFlags? = nil, help: String? = nil) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.toolTip = help
        if let modifiers { item.keyEquivalentModifierMask = modifiers }
        item.target = self
    }

    private var menuSession: WorkspaceSession? {
        guard presentedExit == nil, let window, window.isKeyWindow, window.isVisible,
              window.attachedSheet == nil else { return nil }
        return session
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let item = menu.item(withTag: Self.tabComparisonMenuTag), let submenu = item.submenu else { return }
        submenu.removeAllItems()
        item.isEnabled = false
        guard let session = menuSession, session.canCompareTabs, let beforeID = session.tabs.selectedID else { return }
        for tab in session.tabs.tabs where tab.id != beforeID {
            let title = session.tabDisplayTitle(for: tab, in: session.savedMenuLanguage)
            let choice = submenu.addItem(withTitle: title, action: #selector(compareWithTab(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = TabComparisonTarget(beforeID: beforeID, afterID: tab.id)
        }
        item.isEnabled = submenu.numberOfItems > 0
    }

    private func tabComparisonSelection(_ item: NSMenuItem) -> (WorkspaceSession, UUID)? {
        guard let selection = item.representedObject as? TabComparisonTarget, let session = menuSession,
              session.canCompareTabs, session.tabs.selectedID == selection.beforeID,
              session.tabs.tabs.contains(where: { $0.id == selection.afterID }) else { return nil }
        return (session, selection.afterID)
    }

    @objc private func compareWithTab(_ sender: NSMenuItem) {
        guard let (session, otherID) = tabComparisonSelection(sender) else { return }
        session.requestTabComparison(with: otherID)
    }

    private var activeUndoManager: UndoManager? {
        guard let session = menuSession, !session.isBusy, !session.tabs.isComposing else { return nil }
        return window?.firstResponder?.undoManager
    }

    @objc private func newTab(_ sender: Any?) { menuSession?.newTab() }
    @objc private func openCommandPalette(_ sender: Any?) {
        guard let session = menuSession, session.canStartPresentationAction, let window, let menu = NSApp.mainMenu else { return }
        let commands = EditorCommand.collect(from: menu, target: self, excluding: #selector(openCommandPalette(_:)))
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let language = session.savedMenuLanguage
        panel.title = language.title("コマンドを検索", "Find a Command", "こまんどをさがす")
        var selected: NSMenuItem?
        weak var responder = window.firstResponder
        panel.contentView = NSHostingView(
            rootView: EditorCommandPalette(commands: commands, language: language) { [weak window, weak panel] item in
                guard let window, let panel, window.attachedSheet === panel else { return }
                selected = item
                window.endSheet(panel)
            }
            .hazakuraSheet(choice: session.paletteChoice)
        )
        let documentID = session.tabs.selectedID
        window.beginSheet(panel) { [weak self, weak window] _ in
            guard let self, let window, let selected, let action = selected.action else { return }
            Task { @MainActor in
                // The completion may run before AppKit detaches the sheet and restores its parent.
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(2))
                while window.attachedSheet === panel || panel.sheetParent != nil {
                    guard clock.now < deadline else { return }
                    try await clock.sleep(for: .milliseconds(20))
                }
                guard self.window === window, self.session === session, session.tabs.selectedID == documentID,
                      window.isVisible, window.attachedSheet == nil else { return }
                window.makeKeyAndOrderFront(nil)
                if let responder { window.makeFirstResponder(responder) }
                guard self.menuSession === session, selected.target === self, self.validateMenuItem(selected) else { return }
                NSApp.sendAction(action, to: self, from: selected)
            }
        }
    }

    @objc private func openHelp(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let topic = EditorHelpTopic(rawValue: name) else { return }
        let language = appearanceStore?.loadMenuLanguage() ?? .japanese
        let panel = helpWindow ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 470),
                                           styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        panel.title = language.title("Hazakura Editor ヘルプ", "Hazakura Editor Help", "Hazakura Editor へるぷ")
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: EditorHelpBrowser(topic: topic, language: language, session: session))
        panel.contentMinSize = NSSize(width: 555, height: 330)
        if helpWindow == nil { panel.center() }
        helpWindow = panel
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        guard isDirectRelease || showsDevelopmentMenu else { return }
        let language = appearanceStore?.loadMenuLanguage() ?? .japanese
        let panel = updateWindow ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = language.title("アップデートを確認", "Check for Updates", "あっぷでーとをかくにん")
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: UpdateCheckSheet(language: language) { [weak panel] in
            panel?.close()
        })
        if updateWindow == nil { panel.center() }
        updateWindow = panel
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func closeTab(_ sender: Any?) {
        if let helpWindow, helpWindow.isKeyWindow { helpWindow.performClose(sender) }
        else if let updateWindow, updateWindow.isKeyWindow { updateWindow.performClose(sender) }
        else { menuSession?.requestTabClose() }
    }
    @objc private func selectPreviousTab(_ sender: Any?) { menuSession?.cycleTab(.previous) }
    @objc private func selectNextTab(_ sender: Any?) { menuSession?.cycleTab(.next) }
    @objc private func moveSelectedTabLeft(_ sender: Any?) { menuSession?.moveSelectedTab(.previous) }
    @objc private func moveSelectedTabRight(_ sender: Any?) { menuSession?.moveSelectedTab(.next) }
    @objc private func openForEditing(_ sender: Any?) { menuSession?.requestOpenForEditing() }
    @objc private func editShiftJIS(_ sender: Any?) { menuSession?.requestOpenForEditing(legacyEncoding: .shiftJIS) }
    @objc private func editEUCJP(_ sender: Any?) { menuSession?.requestOpenForEditing(legacyEncoding: .eucJP) }
    @objc private func openFile(_ sender: Any?) { menuSession?.requestOpen() }
    @objc private func openImagePreview(_ sender: Any?) { menuSession?.requestImagePreview() }
    @objc private func boldSelectedMarkdown(_ sender: Any?) { menuSession?.decorateSelectedMarkdown(.bold) }
    @objc private func italicizeSelectedMarkdown(_ sender: Any?) { menuSession?.decorateSelectedMarkdown(.italic) }
    @objc private func makeSelectedMarkdownInlineCode(_ sender: Any?) { menuSession?.decorateSelectedMarkdown(.inlineCode) }
    @objc private func continueMarkdownList(_ sender: Any?) { menuSession?.continueMarkdownList() }
    @objc private func increaseMarkdownListIndentation(_ sender: Any?) { menuSession?.adjustMarkdownListIndentation(.increase) }
    @objc private func decreaseMarkdownListIndentation(_ sender: Any?) { menuSession?.adjustMarkdownListIndentation(.decrease) }
    @objc private func insertImageReference(_ sender: Any?) { menuSession?.requestImageInsertion() }
    @objc private func openShiftJIS(_ sender: Any?) { menuSession?.requestOpen(legacyEncoding: .shiftJIS) }
    @objc private func openEUCJP(_ sender: Any?) { menuSession?.requestOpen(legacyEncoding: .eucJP) }
    @objc private func reopenUnicode(_ sender: Any?) { menuSession?.requestReopenSelectedFile(legacyEncoding: nil) }
    @objc private func reopenShiftJIS(_ sender: Any?) { menuSession?.requestReopenSelectedFile(legacyEncoding: .shiftJIS) }
    @objc private func reopenEUCJP(_ sender: Any?) { menuSession?.requestReopenSelectedFile(legacyEncoding: .eucJP) }
    @objc private func showFolderCatalog(_ sender: Any?) { menuSession?.requestFolderCatalog() }
    @objc private func openWorkspaceFolder(_ sender: Any?) { menuSession?.requestFolderCatalog(in: .sidebar) }
    @objc private func openRecentWorkspace(_ sender: Any?) { menuSession?.requestRecentWorkspace() }
    @objc private func quickOpen(_ sender: Any?) { menuSession?.requestQuickOpen() }
    @objc private func makeEditableCopy(_ sender: Any?) { menuSession?.makeEditableCopy() }
    @objc private func checkOriginalDisk(_ sender: Any?) { menuSession?.requestOriginalDiskCheck() }
    @objc private func compareOriginal(_ sender: Any?) { menuSession?.requestOriginalComparison() }
    @objc private func saveDocument(_ sender: Any?) { menuSession?.requestDocumentSave() }
    @objc private func saveAs(_ sender: Any?) { menuSession?.requestSaveAs() }
    @objc private func restoreDrafts(_ sender: Any?) { menuSession?.requestRecovery() }
    @objc private func showSavedHistory(_ sender: Any?) { menuSession?.requestSavedHistory() }
    @objc private func saveCopy(_ sender: Any?) { menuSession?.requestSaveCopy() }

    private static let copyEncodings: [SelectedTextFile.Encoding] = [
        .utf8, .utf8BOM, .utf16LE, .utf16BE, .legacyJapanese(.shiftJIS), .legacyJapanese(.eucJP),
    ]

    @objc private func saveEncodedCopy(_ sender: NSMenuItem) {
        guard Self.copyEncodings.indices.contains(sender.tag) else { return }
        menuSession?.requestSaveCopy(encoding: Self.copyEncodings[sender.tag])
    }
    @objc private func exportHTML(_ sender: Any?) { menuSession?.requestExport(.html) }
    @objc private func exportPDF(_ sender: Any?) { menuSession?.requestExport(.pdf) }
    @objc private func exportEPUB(_ sender: Any?) { menuSession?.requestExport(.epub) }
    @objc private func searchSource(_ sender: Any?) { menuSession?.requestSourceSearch() }
    @objc private func findNextSourceMatch(_ sender: Any?) { menuSession?.repeatSourceSearch(.next) }
    @objc private func findPreviousSourceMatch(_ sender: Any?) { menuSession?.repeatSourceSearch(.previous) }
    @objc private func searchWorkspaceSource(_ sender: Any?) { menuSession?.requestWorkspaceSourceSearch() }
    @objc private func jumpToSourceLine(_ sender: Any?) { menuSession?.requestLineJump() }
    @objc private func jumpToSourceHeading(_ sender: Any?) { menuSession?.requestHeadingJump() }
    @objc private func previewMarkdown(_ sender: Any?) { menuSession?.requestMarkdownPreview() }
    @objc private func previewBook(_ sender: Any?) { menuSession?.requestBookPreview() }
    @objc private func previewWorkspaceBook(_ sender: Any?) { menuSession?.requestWorkspaceBook() }
    @objc private func toggleLMode(_ sender: Any?) { menuSession?.toggleLMode() }
    @objc private func toggleZenMode(_ sender: Any?) { menuSession?.toggleZenMode() }
    @objc private func toggleSidePane(_ sender: NSMenuItem) {
        guard let pane = WorkspaceSession.SidePane(rawValue: sender.tag) else { return }
        menuSession?.toggleSidePane(pane)
    }

    @objc private func chooseAppearance(_ sender: NSMenuItem) {
        guard let choice = WorkspaceSession.Appearance(rawValue: sender.tag),
              let session = menuSession, session.window === window else { return }
        session.setAppearance(choice)
    }
    @objc private func openCoreAIManagement(_ sender: Any?) { menuSession?.requestCoreAIManagement() }
    @objc private func openAppearanceSettings(_ sender: Any?) { menuSession?.requestAppearanceSettings() }
    @objc private func showAssistReviewSample(_ sender: Any?) { menuSession?.requestAssistReviewSample() }
    @objc private func requestSystemAssist(_ sender: Any?) {
        guard menuSession != nil else { return }
        workspaceAssist?.request()
    }
    @objc private func requestConciseSystemAssist(_ sender: Any?) {
        guard menuSession != nil else { return }
        workspaceAssist?.requestConciseSystemRewrite()
    }
    @objc private func requestSystemInstruction(_ sender: Any?) {
        guard menuSession != nil, let workspaceAssist, workspaceAssist.canRequest else { return }
        workspaceAssist.requestInstruction()
    }
    @objc private func requestCoreAIAssist(_ sender: Any?) {
        guard menuSession != nil else { return }
        workspaceAssist?.request(backend: .coreAI(.gemma4E4BProviderV2))
    }
    @objc private func requestCoreAIInstruction(_ sender: Any?) {
        guard menuSession != nil else { return }
        workspaceAssist?.requestInstruction(backend: .coreAI(.gemma4E4BProviderV2))
    }
    @objc private func showAppliedAssistReview(_ sender: Any?) {
        guard workspaceAssist?.canPresentAppliedReview == true else { return }
        menuSession?.requestAppliedAssistReview()
    }
    @objc private func stopSystemAssist(_ sender: Any?) {
        guard menuSession != nil else { return }
        workspaceAssist?.stop()
    }
    @objc private func undo(_ sender: Any?) { activeUndoManager?.undo() }
    @objc private func redo(_ sender: Any?) { activeUndoManager?.redo() }

    @objc private func openOKF(_ sender: NSMenuItem) {
        guard OKFAction.allCases.indices.contains(sender.tag) else { return }
        menuSession?.requestOKF(OKFAction.allCases[sender.tag])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(openOKF(_:)) { return menuSession?.canRequestOKF == true }
        if item.action == #selector(toggleLMode(_:)) {
            item.state = session?.isLMode == true ? .on : .off
            return menuSession?.canToggleLMode == true
        }
        if item.action == #selector(toggleZenMode(_:)) {
            item.state = session?.isZenMode == true ? .on : .off
            return menuSession?.canToggleZenMode == true
        }
        if item.action == #selector(toggleSidePane(_:)) {
            guard let pane = WorkspaceSession.SidePane(rawValue: item.tag), let session else {
                item.state = .off
                return false
            }
            item.state = session.showsSidePane(pane) ? .on : .off
            return menuSession === session && session.canToggleSidePane
        }
        if item.action == #selector(chooseAppearance(_:)) {
            guard let choice = WorkspaceSession.Appearance(rawValue: item.tag),
                  let session, session.window === window else {
                item.state = .off
                return false
            }
            item.state = session.appearance == choice ? .on : .off
            return menuSession === session && session.canSetAppearance
        }
        if item.action == #selector(openRecentWorkspace(_:)), let session {
            item.title = session.savedMenuLanguage.recentWorkspaceTitle(name: session.recentWorkspace?.name)
            return menuSession === session && session.canRequestRecentWorkspace
        }
        return switch item.action {
        case #selector(openCommandPalette(_:)): menuSession?.canStartPresentationAction == true
        case #selector(openCoreAIManagement(_:)): menuSession?.canRequestCoreAIManagement == true
        case #selector(openAppearanceSettings(_:)): menuSession?.canRequestAppearanceSettings == true
        case #selector(openImagePreview(_:)): menuSession?.canOpenImagePreview == true
        case #selector(boldSelectedMarkdown(_:)), #selector(italicizeSelectedMarkdown(_:)), #selector(makeSelectedMarkdownInlineCode(_:)):
            menuSession?.canDecorateSelectedMarkdown == true
        case #selector(continueMarkdownList(_:)), #selector(increaseMarkdownListIndentation(_:)),
             #selector(decreaseMarkdownListIndentation(_:)):
            menuSession?.canContinueMarkdownList == true
        case #selector(insertImageReference(_:)): menuSession?.canRequestImageInsertion == true
        case #selector(newTab(_:)), #selector(openFile(_:)), #selector(openShiftJIS(_:)), #selector(openEUCJP(_:)):
            menuSession?.canAddTab == true
        case #selector(openForEditing(_:)), #selector(editShiftJIS(_:)), #selector(editEUCJP(_:)):
            menuSession?.canOpenForEditing == true
        case #selector(reopenUnicode(_:)), #selector(reopenShiftJIS(_:)), #selector(reopenEUCJP(_:)):
            menuSession?.canReopenSelectedFile == true
        case #selector(closeTab(_:)):
            helpWindow?.isKeyWindow == true || updateWindow?.isKeyWindow == true || menuSession?.canRequestTabClose == true
        case #selector(selectPreviousTab(_:)), #selector(selectNextTab(_:)): menuSession?.canCycleTabs == true
        case #selector(moveSelectedTabLeft(_:)): menuSession?.canMoveSelectedTab(.previous) == true
        case #selector(moveSelectedTabRight(_:)): menuSession?.canMoveSelectedTab(.next) == true
        case #selector(showFolderCatalog(_:)), #selector(openWorkspaceFolder(_:)):
            menuSession?.canRequestFolderCatalog == true
        case #selector(quickOpen(_:)), #selector(searchWorkspaceSource(_:)): menuSession?.canRequestQuickOpen == true
        case #selector(makeEditableCopy(_:)): menuSession?.canMakeEditableCopy == true
        case #selector(checkOriginalDisk(_:)): menuSession?.canCheckOriginalDisk == true
        case #selector(compareOriginal(_:)): menuSession?.canCompareOriginal == true
        case #selector(compareWithTab(_:)): tabComparisonSelection(item) != nil
        case #selector(saveDocument(_:)): menuSession?.canSaveDocument == true
        case #selector(saveAs(_:)): menuSession?.canSaveAs == true
        case #selector(restoreDrafts(_:)): menuSession?.canRequestRecovery == true
        case #selector(showSavedHistory(_:)): menuSession?.canRequestSavedHistory == true
        case #selector(saveCopy(_:)): menuSession?.canSaveCopy == true
        case #selector(saveEncodedCopy(_:)):
            Self.copyEncodings.indices.contains(item.tag) && menuSession?.canSaveCopy == true
        case #selector(exportHTML(_:)), #selector(exportPDF(_:)), #selector(exportEPUB(_:)): menuSession?.canExport == true
        case #selector(searchSource(_:)): menuSession?.canRequestSourceSearch == true
        case #selector(findNextSourceMatch(_:)): menuSession?.canRepeatSourceSearch(.next) == true
        case #selector(findPreviousSourceMatch(_:)): menuSession?.canRepeatSourceSearch(.previous) == true
        case #selector(jumpToSourceLine(_:)): menuSession?.canRequestLineJump == true
        case #selector(jumpToSourceHeading(_:)): menuSession?.canRequestHeadingJump == true
        case #selector(previewMarkdown(_:)): menuSession?.canPreviewMarkdown == true
        case #selector(previewBook(_:)): menuSession?.canPreviewBook == true
        case #selector(previewWorkspaceBook(_:)): menuSession?.canPreviewWorkspaceBook == true
        case #selector(showAssistReviewSample(_:)): menuSession?.canOpenAssistReviewSample == true
        case #selector(requestSystemAssist(_:)), #selector(requestConciseSystemAssist(_:)), #selector(requestSystemInstruction(_:)):
            menuSession != nil && workspaceAssist?.canRequest == true
        case #selector(requestCoreAIAssist(_:)), #selector(requestCoreAIInstruction(_:)):
            menuSession != nil && workspaceAssist?.canRequest(backend: .coreAI(.gemma4E4BProviderV2)) == true
        case #selector(stopSystemAssist(_:)): menuSession != nil && workspaceAssist?.canStop == true
        case #selector(showAppliedAssistReview(_:)): workspaceAssist?.canPresentAppliedReview == true && menuSession?.canShowAppliedAssistReview == true
        case #selector(undo(_:)): activeUndoManager?.canUndo == true
        case #selector(redo(_:)): activeUndoManager?.canRedo == true
        default: true
        }
    }
}
