import SwiftUI
import AppKit
import PulseCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    static func probeDuration(_ arguments:[String])->Double {
        guard let index=arguments.firstIndex(of:"--probe-seconds"),arguments.count>index+1,
              let seconds=Double(arguments[index+1]),seconds.isFinite,(1...300).contains(seconds) else { return 10 }
        return seconds
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Explicit test mode only; regular launches have no sampling task.
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--probe-idle"), args.count > index + 1 else { return }
        let output = URL(fileURLWithPath: args[index + 1])
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if let stateIndex = args.firstIndex(of: "--probe-window-state"), args.count > stateIndex + 1,
               let window = NSApp.windows.first(where: { $0.isVisible }) {
                let state = ["pid": Int(ProcessInfo.processInfo.processIdentifier), "window_id": window.windowNumber]
                try? JSONEncoder().encode(state).write(to: URL(fileURLWithPath: args[stateIndex + 1]), options: .atomic)
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
            if args.contains("--probe-menu-idle") {
                for window in NSApp.windows where window.isVisible { window.close() }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            let value = await IdleMeasurement.measure(seconds: Self.probeDuration(args))
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(value).write(to: output, options: .atomic)
            NSApp.terminate(nil)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !UserDefaults.standard.bool(forKey: "keepMenu") && !CommandLine.arguments.contains("--probe-menu-idle") }
}
@main struct PulseCareApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = CareModel()
    @AppStorage("keepMenu") private var keepMenu = false
    @Environment(\.openWindow) private var openWindow
    var body: some Scene {
        WindowGroup("PulseCare", id: "main") { CareView(model: model).frame(minWidth: 1000, minHeight: 700) }
        .defaultSize(width: 1160, height: 790)
        .commands { CommandGroup(after: .newItem) {
            Button("Choose Scan Folder…") { model.chooseFolder() }.keyboardShortcut("o")
            Button("Recovery…") { model.loadRecovery() }.keyboardShortcut("r", modifiers: [.command, .shift])
            Toggle("Keep Menu Bar Icon After Closing", isOn: $keepMenu)
        } }
        MenuBarExtra("PulseCare", systemImage: "leaf", isInserted: Binding(get: { keepMenu || CommandLine.arguments.contains("--probe-menu-idle") }, set: { keepMenu = $0 })) {
            Text("Quiet mode • no automatic scans")
            Button("Open PulseCare") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
            Button("System Snapshot") { openWindow(id: "main"); model.navigate(.dashboard); model.refreshHealth(); NSApp.activate(ignoringOtherApps: true) }
            Divider()
            Button("Quit PulseCare") { NSApp.terminate(nil) }
        }
    }
}
