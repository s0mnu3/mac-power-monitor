import Foundation

/// Manages the bundled mac-power-daemon collector and optional macOS Login LaunchAgent.
/// If another daemon instance (e.g. a LaunchAgent) is already actively updating power.db,
/// this manager avoids spawning a duplicate collector.
final class DaemonManager {
    private var childProcess: Process?
    private let launchAgentLabel = "com.mac-power-monitor.menubar"
    private var launchAgentPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/LaunchAgents/\(launchAgentLabel).plist"
    }

    var bundledDaemonPath: String? {
        guard let execDir = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let candidate = execDir.appendingPathComponent("mac-power-daemon").path
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }

    var isLoginItemEnabled: Bool {
        FileManager.default.fileExists(atPath: launchAgentPath)
    }

    func ensureCollectorRunning(db: PowerDatabase) {
        // Check if an external daemon is already writing fresh samples
        let summary = db.loadSummary(appRange: .today, appLimit: 1)
        if !summary.dbMissing && summary.machine.daemonAlive {
            return
        }
        if let proc = childProcess, proc.isRunning {
            return
        }
        guard let daemonPath = bundledDaemonPath else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: daemonPath)
        proc.arguments = ["--interval", "5", "--db", db.dbPath]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            self.childProcess = proc
        } catch {
            // Non-fatal: UI will show collector paused state
        }
    }

    func stopManagedCollector() {
        if let proc = childProcess, proc.isRunning {
            proc.terminate()
        }
        childProcess = nil
    }

    func setLoginItem(enabled: Bool) -> Bool {
        let fm = FileManager.default
        let uid = getuid()
        if enabled {
            guard let appBundlePath = Bundle.main.bundlePath as String?,
                  let execPath = Bundle.main.executableURL?.path else { return false }
            let dir = (launchAgentPath as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key>
                <string>\(launchAgentLabel)</string>
                <key>ProgramArguments</key>
                <array>
                    <string>\(execPath)</string>
                </array>
                <key>RunAtLoad</key>
                <true/>
                <key>KeepAlive</key>
                <false/>
                <key>ProcessType</key>
                <string>Interactive</string>
            </dict>
            </plist>
            """
            _ = appBundlePath
            do {
                try plist.write(toFile: launchAgentPath, atomically: true, encoding: .utf8)
                runLaunchctl(["bootstrap", "gui/\(uid)", launchAgentPath])
                return true
            } catch {
                return false
            }
        } else {
            runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
            try? fm.removeItem(atPath: launchAgentPath)
            return true
        }
    }

    private func runLaunchctl(_ args: [String]) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }
}
