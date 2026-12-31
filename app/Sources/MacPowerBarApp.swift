import AppKit
import SwiftUI

@main
struct MacPowerBarEntry {
    static func main() {
        // Quick CLI self-test flag: --smoke validates DB reading without opening GUI
        if CommandLine.arguments.contains("--smoke") {
            let db = PowerDatabase()
            let s = db.loadSummary(appRange: .today)
            print("MacPowerBar smoke OK: model=\(s.machine.model), alive=\(s.machine.daemonAlive), realtime=\(String(format: "%.2f", s.realtime.systemW))W, today=\(String(format: "%.2f", s.today.totalWh))Wh, apps=\(s.apps.count)")
            exit(0)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var detachedWindow: NSWindow?
    private let db = PowerDatabase()
    private let daemon = DaemonManager()
    private var vm: PowerViewModel!

    func applicationDidFinishLaunching(_ notification: Notification) {
        vm = PowerViewModel(db: db, daemon: daemon)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Mac 能耗监控")
            btn.imagePosition = .imageLeading
            btn.title = " --W"
            btn.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            btn.target = self
            btn.action = #selector(handleStatusClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        vm.onStatusBarUpdate = { [weak self] title in
            self?.statusItem.button?.title = title
        }
        vm.refresh()

        popover = NSPopover()
        popover.contentSize = NSSize(width: 700, height: 600)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: DashboardView(
                vm: vm,
                hover: vm.chartHover,
                isDetachedWindow: false,
                onDetachWindow: { [weak self] in self?.openDetachedWindow() },
                onQuit: { [weak self] in self?.quitApp() }
            )
        )
    }

    @objc private func handleStatusClick(_ sender: AnyObject?) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let btn = statusItem.button {
            vm.refresh()
            popover.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "打开独立窗口", action: #selector(menuOpenWindow), keyEquivalent: "")
        menu.addItem(withTitle: vm.metricMode == .system ? "切换至墙插估算" : "切换至整机功耗", action: #selector(menuToggleMetric), keyEquivalent: "")
        let loginItem = NSMenuItem(title: "开机登录自启", action: #selector(menuToggleLogin), keyEquivalent: "")
        loginItem.state = vm.loginItemEnabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "退出 Mac 能耗监控", action: #selector(menuQuit), keyEquivalent: "q")
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuOpenWindow() { openDetachedWindow() }
    @objc private func menuToggleMetric() { vm.setMetricMode(vm.metricMode == .system ? .wall : .system) }
    @objc private func menuToggleLogin() { vm.toggleLoginItem() }
    @objc private func menuQuit() { quitApp() }

    private func openDetachedWindow() {
        popover.performClose(nil)
        if let win = detachedWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Mac 能耗监控"
        win.center()
        win.isReleasedWhenClosed = false
        win.contentViewController = NSHostingController(
            rootView: DashboardView(
                vm: vm,
                hover: vm.chartHover,
                isDetachedWindow: true,
                onQuit: { [weak self] in self?.quitApp() }
            )
        )
        detachedWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func quitApp() {
        daemon.stopManagedCollector()
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        daemon.stopManagedCollector()
    }
}
