import AppKit
import Darwin
import PetNotiCore
import SwiftUI

private let reopenSettingsNotificationName = Notification.Name("com.toby.petnoti.reopenSettings")

/// Process-wide single-instance advisory lock so two PetNoti copies (e.g. build dir + /Applications)
/// can never run simultaneously and race over group.com.apple.usernoted.plist or UserDefaults.
private enum SingleInstanceLock {
    private nonisolated(unsafe) static var lockFD: Int32 = -1

    static func acquireOrNotifyExisting() -> Bool {
        let cachesDir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Caches")
        try? FileManager.default.createDirectory(atPath: cachesDir, withIntermediateDirectories: true)
        let lockPath = (cachesDir as NSString).appendingPathComponent("com.toby.petnoti.instance.lock")

        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            lockFD = fd
            return true
        }
        close(fd)

        // Another instance holds the lock: ask it to open Settings and bring it to front
        DistributedNotificationCenter.default().postNotificationName(
            reopenSettingsNotificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        let myPID = ProcessInfo.processInfo.processIdentifier
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: "com.toby.petnoti")
            where running.processIdentifier != myPID {
            running.activate(options: [.activateAllWindows])
        }
        return false
    }
}

@MainActor
final class PetNotiAppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private var floatingController: FloatingPetWindowController?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var didBecomeActiveObserver: NSObjectProtocol?
    private var reopenObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep app sleek in Menu Bar + Floating Pet without cluttering the Dock
        NSApp.setActivationPolicy(.accessory)

        setupMainMenu()
        setupMenuBarItem()
        setupFloatingPet()
        setupAppLifecycleObservers()

        state.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }
        state.onAnchorOrLayoutChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.floatingController?.repositionPanel(animated: true)
            }
        }
        state.onMenuBarBadgeChanged = { [weak self] count, pet in
            self?.updateStatusItemTitle(unreadCount: count, pet: pet)
        }

        // If FDA is not yet granted, open Settings immediately on first run to guide one-click setup
        if state.fdaStatus != .authorized {
            openSettingsWindow()
        }
    }

    /// Re-launching PetNoti from Spotlight or Finder while already running opens Settings cleanly.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(obs)
            didBecomeActiveObserver = nil
        }
        if let obs = reopenObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            reopenObserver = nil
        }
        floatingController?.teardown()
        state.shutdown()
    }

    private func setupAppLifecycleObservers() {
        // Refresh notification health immediately when user returns from macOS System Settings
        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.state.refreshNcPrefsHealth()
            }
        }

        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: reopenSettingsNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.openSettingsWindow()
            }
        }
    }

    /// Standard macOS menu bar so ⌘C / ⌘V / ⌘A / ⌘W / ⌘, / ⌘Q work natively inside Settings TextFields.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "PetNoti")
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 PetNoti", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let winMenuItem = NSMenuItem()
        let winMenu = NSMenu(title: "窗口")
        winMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenuItem.submenu = winMenu
        mainMenu.addItem(winMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupFloatingPet() {
        floatingController = FloatingPetWindowController(state: state)
        floatingController?.show()
    }

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        updateStatusItemTitle(unreadCount: state.queue.count, pet: state.config.pet)

        if let button = item.button {
            button.target = self
            button.action = #selector(handleMenuBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    private func updateStatusItemTitle(unreadCount: Int, pet: PetKind) {
        guard let button = statusItem?.button else { return }
        let symbol = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "PetNoti")
        symbol?.isTemplate = true
        button.image = symbol
        button.imagePosition = .imageLeading
        button.title = unreadCount > 0 ? " \(unreadCount)" : ""
        button.toolTip = "\(pet.displayName) · 桌面小宠物通知接管"
    }

    @objc private func handleMenuBarClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            let menu = NSMenu()
            let openItem = NSMenuItem(title: "打开接管规则设置… (⌘,)", action: #selector(menuOpenSettings), keyEquivalent: ",")
            openItem.target = self
            menu.addItem(openItem)
            let testItem = NSMenuItem(title: "发一条测试消息", action: #selector(menuSendTest), keyEquivalent: "")
            testItem.target = self
            menu.addItem(testItem)
            let pullItem = NSMenuItem(title: "拉取最近 3 条真实通知", action: #selector(menuPullRecent), keyEquivalent: "")
            pullItem.target = self
            menu.addItem(pullItem)
            menu.addItem(.separator())
            let quitItem = NSMenuItem(title: "退出 PetNoti", action: #selector(menuQuit), keyEquivalent: "q")
            quitItem.target = self
            menu.addItem(quitItem)
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            state.quickPopoverOpen.toggle()
            if state.quickPopoverOpen {
                state.refreshNcPrefsHealth()
            }
            DispatchQueue.main.async { [weak self] in
                self?.floatingController?.repositionPanel(animated: true)
            }
        }
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow()
    }

    @objc private func menuSendTest() {
        state.sendTestNotification()
    }

    @objc private func menuPullRecent() {
        state.pullLatestRealNotificationsForPreview()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    func openSettingsWindow() {
        if state.quickPopoverOpen {
            state.quickPopoverOpen = false
            DispatchQueue.main.async { [weak self] in
                self?.floatingController?.repositionPanel(animated: false)
            }
        }
        state.refreshNcPrefsHealth()
        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: SettingsWindowView(state: state))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "PetNoti · 桌面小宠物通知接管设置"
        win.contentViewController = hosting
        win.center()
        win.isReleasedWhenClosed = false
        settingsWindow = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}

@main
struct PetNotiMain {
    static func main() {
        guard SingleInstanceLock.acquireOrNotifyExisting() else {
            return
        }
        let app = NSApplication.shared
        let delegate = PetNotiAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
