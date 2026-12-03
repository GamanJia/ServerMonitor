import AppKit
import Combine
import ServerMonitorCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    let store = MonitorStore()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var dashboardWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupStatusItem()
        setupDashboardWindow()
        bindStatusBarTitle()
        store.start()
        showDashboard()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Stay silently in the Menu Bar with low-power background mode when main window is closed
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.shutdown()
    }

    // MARK: - Window & Menu Bar Setup

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "ServerMonitor")
        appMenu.addItem(withTitle: "打开主面板", action: #selector(openDashboardAction), keyEquivalent: "1")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "立即刷新", action: #selector(refreshNowAction), keyEquivalent: "r")
        appMenu.addItem(withTitle: "从 ~/.ssh/config 导入服务器", action: #selector(importSSHConfigAction), keyEquivalent: "i")
        appMenu.addItem(withTitle: "放大字体", action: #selector(increaseFontAction), keyEquivalent: "+")
        appMenu.addItem(withTitle: "缩小字体", action: #selector(decreaseFontAction), keyEquivalent: "-")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 ServerMonitor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "隐藏到菜单栏", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "ServerMonitor")
            button.imagePosition = .imageLeading
            button.title = " ..."
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        self.statusItem = item

        let pop = NSPopover()
        pop.behavior = .transient
        pop.delegate = self
        pop.contentViewController = NSHostingController(
            rootView: MenuBarView(
                store: store,
                onOpenDashboard: { [weak self] in
                    self?.popover?.performClose(nil)
                    self?.showDashboard()
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        )
        self.popover = pop
    }

    private func bindStatusBarTitle() {
        store.$servers
            .combineLatest(store.$isPaused)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                guard let self, let button = self.statusItem?.button else { return }
                button.title = self.store.menuBarSummaryText
            }
            .store(in: &cancellables)
    }

    private func setupDashboardWindow() {
        let rootView = DashboardView(store: store)
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1260, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ServerMonitor — 远程内网服务器资源监控"
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("ServerMonitorMainWindow")
        self.dashboardWindow = window
    }

    @objc private func openDashboardAction() {
        showDashboard()
    }

    @objc private func refreshNowAction() {
        store.refreshNow()
    }

    @objc private func importSSHConfigAction() {
        _ = store.importFromSSHConfig()
    }

    @objc private func increaseFontAction() {
        let next = min(UIFontScale.large.rawValue, store.fontScale.rawValue + 1)
        if let scale = UIFontScale(rawValue: next) {
            store.fontScale = scale
        }
    }

    @objc private func decreaseFontAction() {
        let prev = max(UIFontScale.compact.rawValue, store.fontScale.rawValue - 1)
        if let scale = UIFontScale(rawValue: prev) {
            store.fontScale = scale
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button, let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            store.setPopoverVisible(true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func showDashboard() {
        NSApp.setActivationPolicy(.regular)
        if let win = dashboardWindow {
            win.makeKeyAndOrderFront(nil)
            store.setDashboardVisible(true)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        store.setDashboardVisible(false)
        // Drop Dock icon so app sits cleanly in Menu Bar with minimum overhead
        NSApp.setActivationPolicy(.accessory)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        store.setDashboardVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        store.setDashboardVisible(true)
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        store.setPopoverVisible(false)
    }
}
