import AppKit
import Copy
import Foundation
import MacSupport
import Settings

/// The app's entry point. `main.swift` in the LazySpace executable only calls `run()`, so the app's code is a library the tests can import.
public enum AppMain {
    public static func run() {
        // CLI: sends commands to the running app through the same operation path. Without the app, nothing moves.
        // Called as `lazyspace` (the symlink) without arguments, it prints usage.
        var argv = Array(CommandLine.arguments.dropFirst())
        // The executable is LazySpace; called as lowercase lazyspace (the symlink), it acts as the CLI.
        let invokedAsCLI = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent == "lazyspace"

        if !invokedAsCLI && argv == [AccessRecheck.argument] {
            exit(AccessRecheck.exitCode(for: AXTrust.scope()))
        }

        if !invokedAsCLI && argv == ["--relaunch"] {
            argv = []
            // The old instance releases its lock at termination. Never bypass the normal single-instance check.
            let deadline = Date().addingTimeInterval(8)
            while ControlCredential.instanceLockIsHeld(root: StateStore.defaultRoot), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }

        func write(_ text: String, to handle: FileHandle = .standardOutput) {
            handle.write((text.hasSuffix("\n") ? text : text + "\n").data(using: .utf8)!)
        }

        // CLI output follows the configuration's language, or the macOS setting when unreadable.
        if invokedAsCLI || !argv.isEmpty,
           let text = try? String(contentsOf: Coordinator.defaultConfigURL, encoding: .utf8),
           let config = try? Config.load(toml: text) {
            Copy.apply(setting: config.language)
        }

        let notRunningMessage = L(.appMainCouldNotCommunicateWithLazySpace)

        func fail(_ message: String, code: ResultCode, operationID: String? = nil, exitCode: Int32 = 1) -> Never {
            if argv.contains("--json") {
                write(CLI.render(ControlPort.Response(ok: false, message: message, operationID: operationID, code: code),
                                 invocation: CLI.Invocation(cmd: "error", json: true)))
            } else { write(message, to: .standardError) }
            exit(exitCode)
        }

        if let parsed = CLI.parse(argv) ?? (invokedAsCLI && argv.isEmpty ? .help : nil) {
            switch parsed {
            case .help:
                write(CLI.usage)
                exit(0)
            case .version:
                write("LazySpace \(CLI.executableVersion())")
                exit(0)
            case .error(let message):
                fail(message, code: .usage)
            case .invocation(let invocation):
                let instanceLockHeld = ControlCredential.instanceLockIsHeld(root: StateStore.defaultRoot)
                let unavailable = instanceLockHeld
                    ? L(.appMainTheLazyspaceCommandCantConnect)
                    : notRunningMessage
                let output = CLI.execute(invocation,
                                         send: { request, timeout in ControlPort.send(request, timeout: timeout) },
                                         unavailable: unavailable,
                                         unavailableCode: instanceLockHeld ? .controlUnavailable : .connectionUnavailable)
                if output.stderr == nil || !output.stdout.isEmpty { write(output.stdout) }
                if let error = output.stderr { write(error, to: .standardError) }
                exit(output.exitCode)
            }
        }

        // One LazySpace per user, so a second copy never starts automatic arrangement or saves state.
        // Take the state folder lock before creating Coordinator. If taken, show the running copy's window list (without waiting for a reply) and quit.
        try? FileManager.default.createDirectory(at: StateStore.defaultRoot, withIntermediateDirectories: true)
        // The descriptor stays open for the life of the process, which holds the lock.
        let instanceLock = open(StateStore.defaultRoot.appendingPathComponent("instance.lock").path, O_CREAT | O_RDONLY, 0o600)
        // If the lock file cannot be opened, quit when a running copy answers (otherwise run without the lock).
        if instanceLock >= 0 ? flock(instanceLock, LOCK_EX | LOCK_NB) != 0 : ControlPort.send("status", timeout: 0.5) != nil {
            _ = ControlPort.send("show", timeout: 0.5)
            exit(0)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // NSApplication holds its delegate weakly; this local keeps it alive while `app.run()` runs.
        let delegate = AppDelegate(showReadyAtLaunch: argv.contains("--ready"))
        delegate.makeUpdates = { SparkleUpdates.makeIfAllowed(bundle: .main) }
        delegate.makeNotifier = { MacNotifier.makeIfAvailable(bundle: .main) }
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
