import AppKit
import Darwin
import Dispatch
import Foundation
import ServiceManagement

@MainActor
final class MenuBarApp: NSObject, NSApplicationDelegate {
    private enum State: Sendable {
        case ready
        case switching
        case active(String)
        case restoreNeeded
    }

    private let bridge = AudioBridge()
    private let audioQueue = DispatchQueue(label: "com.seba970423.shazam-playback-bridge.audio")
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let loginItem = SMAppService.mainApp
    private var state = State.ready
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(click(_:))
        _ = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        refreshButton()
        if bridge.hasSavedRoute {
            changeRoute { bridge in
                try bridge.disable()
                return .ready
            }
        }
    }

    @objc private func click(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showMenu(at: sender)
        } else {
            toggle()
        }
    }

    @objc private func toggle() {
        guard !quitting else { return }
        switch state {
        case .ready:
            let queue = audioQueue
            changeRoute { [weak self] bridge in
                let output = try bridge.enable(on: queue) { [weak self] result in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, case .active = self.state else { return }
                        self.finishRoute(result.map { .ready })
                    }
                }
                return .active(output)
            }
        case .active, .restoreNeeded:
            changeRoute { bridge in
                try bridge.disable()
                return .ready
            }
        case .switching:
            break
        }
    }

    private func changeRoute(_ change: @escaping @Sendable (AudioBridge) throws -> State) {
        state = .switching
        refreshButton()
        let bridge = self.bridge
        audioQueue.async {
            let result = Result { try change(bridge) }
            DispatchQueue.main.async { self.finishRoute(result) }
        }
    }

    private func finishRoute(_ result: Result<State, Error>) {
        guard !quitting else { return }
        switch result {
        case .success(let state):
            self.state = state
            refreshButton()
        case .failure(let error):
            routeFailed(error)
        }
    }

    private func refreshButton() {
        let symbol: String
        let label: String
        switch state {
        case .ready:
            symbol = "waveform.circle"
            label = "Route playback to Shazam"
        case .switching:
            symbol = "hourglass"
            label = "Switching audio devices"
        case .active(let output):
            symbol = "waveform.circle.fill"
            label = "Routing playback from \(output). Click to restore audio."
        case .restoreNeeded:
            symbol = "exclamationmark.triangle"
            label = "Restore audio"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.title = image == nil ? "Audio" : ""
        item.button?.toolTip = label
        item.button?.setAccessibilityLabel(label)
    }

    private func showMenu(at button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let action: String
        switch state {
        case .ready: action = "Route Playback to Shazam"
        case .switching: action = "Switching Audio Devices…"
        case .active(let output):
            let status = NSMenuItem(title: "Output · \(output)", action: nil, keyEquivalent: "")
            status.isEnabled = false
            menu.addItem(status)
            action = "Restore Audio"
        case .restoreNeeded: action = "Restore Audio"
        }
        let toggleItem = menu.addItem(withTitle: action, action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        if case .switching = state { toggleItem.isEnabled = false }
        menu.addItem(withTitle: "Open Shazam", action: #selector(openShazam), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let launchAtLogin = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLogin.target = self
        switch loginItem.status {
        case .enabled:
            launchAtLogin.state = .on
        case .requiresApproval:
            launchAtLogin.state = .mixed
            menu.addItem(withTitle: "Open Login Items Settings…", action: #selector(openLoginItemsSettings), keyEquivalent: "").target = self
        default:
            launchAtLogin.state = .off
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Bridge", action: #selector(quit), keyEquivalent: "q").target = self
        _ = menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.minY), in: button)
    }

    @objc private func openShazam() {
        guard let shazam = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.shazam.mac.Shazam"),
              NSWorkspace.shared.open(shazam) else {
            showMessage("Open Shazam from Applications or install it from the Mac App Store.")
            return
        }
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            switch loginItem.status {
            case .enabled, .requiresApproval:
                try loginItem.unregister()
            case .notRegistered, .notFound:
                try loginItem.register()
                if loginItem.status == .requiresApproval {
                    openLoginItemsSettings()
                }
            @unknown default:
                openLoginItemsSettings()
            }
        } catch {
            showMessage("Could not change Launch at Login.\n\n\(error.localizedDescription)")
        }
    }

    @objc private func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    @objc private func quit() {
        NSApp.terminate(self)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        if case .ready = state, !bridge.hasSavedRoute { return .terminateNow }
        quitting = true
        state = .switching
        refreshButton()
        let bridge = self.bridge
        audioQueue.async {
            let result = Result { try bridge.disable(onQuit: true) }
            DispatchQueue.main.async {
                switch result {
                case .success:
                    sender.reply(toApplicationShouldTerminate: true)
                case .failure(let error):
                    self.quitting = false
                    sender.reply(toApplicationShouldTerminate: false)
                    self.routeFailed(error)
                }
            }
        }
        return .terminateLater
    }

    private func routeFailed(_ error: Error) {
        state = bridge.hasSavedRoute ? .restoreNeeded : .ready
        refreshButton()
        showMessage(error.localizedDescription)
    }

    private func showMessage(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Shazam Playback Bridge"
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

if CommandLine.arguments.dropFirst().first == "--version" {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    print(version)
} else if CommandLine.arguments.dropFirst().first == "--restore" {
    do {
        try AudioBridge().disable()
        print("Audio devices restored.")
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(EXIT_FAILURE)
    }
} else {
    // The executable starts on the main thread, which owns AppKit's event loop.
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = MenuBarApp()
        _ = app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
