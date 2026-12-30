import AppKit
import Foundation

@MainActor
final class ConnectSheetController: NSObject {
    private let sheetWindow: NSWindow
    private let emailField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let plainPasswordField = NSTextField()
    private let showPasswordBtn = NSButton(title: "Show", target: nil, action: nil)
    private let regionPopup = NSPopUpButton()
    private let deviceIdField = NSTextField()
    private let lanHintLabel = NSTextField(labelWithString: "Scanning local Wi-Fi for camera…")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let signOutBtn = NSButton(title: "Sign Out", target: nil, action: nil)
    private let cancelBtn = NSButton(title: "Cancel", target: nil, action: nil)
    private let connectBtn = NSButton(title: "Connect Camera", target: nil, action: nil)

    private var showingPassword = false
    private weak var hostWindow: NSWindow?
    private let manager: Go2RtcManager
    private let onConnected: (LocalCamerasState) -> Void
    private let onDisconnected: () -> Void

    init(
        manager: Go2RtcManager,
        onConnected: @escaping (LocalCamerasState) -> Void,
        onDisconnected: @escaping () -> Void
    ) {
        self.manager = manager
        self.onConnected = onConnected
        self.onDisconnected = onDisconnected

        self.sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 344),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        self.sheetWindow.title = "Connect Tuya Smart"
        super.init()
        buildUI()
    }

    func present(on parent: NSWindow) {
        hostWindow = parent
        errorLabel.stringValue = ""
        errorLabel.isHidden = true
        signOutBtn.isHidden = manager.state.cameras.isEmpty
        setBusy(false)

        parent.beginSheet(sheetWindow) { _ in }
        sheetWindow.makeFirstResponder(emailField)

        Task { [weak self] in
            let devices = await Go2RtcManager.discoverLanDevices(timeoutSeconds: 3.5)
            guard let self else { return }
            if let first = devices.first {
                self.lanHintLabel.stringValue = "Camera found on Wi-Fi: \(first.ip) (Tuya v\(first.version.isEmpty ? "3.4" : first.version))"
                if self.deviceIdField.stringValue.isEmpty {
                    self.deviceIdField.stringValue = first.deviceId
                }
            } else {
                self.lanHintLabel.stringValue = "Credentials are stored locally in Application Support (chmod 600)."
            }
        }
    }

    private func buildUI() {
        let root = NSView(frame: sheetWindow.contentRect(forFrameRect: sheetWindow.frame))
        root.translatesAutoresizingMaskIntoConstraints = false
        sheetWindow.contentView = root

        let titleLabel = NSTextField(labelWithString: "Connect Tuya Smart Account")
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)

        let subtitle = NSTextField(wrappingLabelWithString: "Use your Tuya Smart email and password (not Smart Life or Lionelo Smart).")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor

        lanHintLabel.font = .systemFont(ofSize: 11.5)
        lanHintLabel.textColor = .controlAccentColor

        emailField.placeholderString = "you@example.com"
        emailField.usesSingleLineMode = true
        emailField.lineBreakMode = .byTruncatingTail

        passwordField.placeholderString = "Tuya Smart password"
        plainPasswordField.placeholderString = "Tuya Smart password"
        plainPasswordField.isHidden = true

        showPasswordBtn.bezelStyle = .rounded
        showPasswordBtn.controlSize = .regular
        showPasswordBtn.target = self
        showPasswordBtn.action = #selector(toggleShowPassword)

        regionPopup.addItem(withTitle: "Auto-detect (recommended)")
        regionPopup.lastItem?.representedObject = "auto"
        for region in allTuyaRegions {
            regionPopup.addItem(withTitle: region.label)
            regionPopup.lastItem?.representedObject = region.host
        }

        deviceIdField.placeholderString = "Optional — auto-discovered"

        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true

        signOutBtn.bezelStyle = .rounded
        signOutBtn.contentTintColor = .systemRed
        signOutBtn.target = self
        signOutBtn.action = #selector(handleSignOut)

        cancelBtn.bezelStyle = .rounded
        cancelBtn.keyEquivalent = "\u{1b}"
        cancelBtn.target = self
        cancelBtn.action = #selector(handleCancel)

        connectBtn.bezelStyle = .rounded
        connectBtn.keyEquivalent = "\r"
        connectBtn.target = self
        connectBtn.action = #selector(handleConnect)

        // Password container
        let pwInputBox = NSView()
        pwInputBox.translatesAutoresizingMaskIntoConstraints = false
        passwordField.translatesAutoresizingMaskIntoConstraints = false
        plainPasswordField.translatesAutoresizingMaskIntoConstraints = false
        pwInputBox.addSubview(passwordField)
        pwInputBox.addSubview(plainPasswordField)
        NSLayoutConstraint.activate([
            passwordField.leadingAnchor.constraint(equalTo: pwInputBox.leadingAnchor),
            passwordField.trailingAnchor.constraint(equalTo: pwInputBox.trailingAnchor),
            passwordField.topAnchor.constraint(equalTo: pwInputBox.topAnchor),
            passwordField.bottomAnchor.constraint(equalTo: pwInputBox.bottomAnchor),
            plainPasswordField.leadingAnchor.constraint(equalTo: pwInputBox.leadingAnchor),
            plainPasswordField.trailingAnchor.constraint(equalTo: pwInputBox.trailingAnchor),
            plainPasswordField.topAnchor.constraint(equalTo: pwInputBox.topAnchor),
            plainPasswordField.bottomAnchor.constraint(equalTo: pwInputBox.bottomAnchor)
        ])

        let pwRow = NSStackView(views: [pwInputBox, showPasswordBtn])
        pwRow.orientation = .horizontal
        pwRow.spacing = 8
        showPasswordBtn.setContentHuggingPriority(.required, for: .horizontal)

        let grid = NSGridView(views: [
            [makeFormLabel("Email:"), emailField],
            [makeFormLabel("Password:"), pwRow],
            [makeFormLabel("Region:"), regionPopup],
            [makeFormLabel("Device ID:"), deviceIdField]
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footerRow = NSStackView(views: [signOutBtn, spinner, spacer, cancelBtn, connectBtn])
        footerRow.orientation = .horizontal
        footerRow.spacing = 8
        footerRow.alignment = .centerY

        let stack = NSStackView(views: [titleLabel, subtitle, lanHintLabel, grid, errorLabel, footerRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            subtitle.widthAnchor.constraint(equalTo: stack.widthAnchor),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func makeFormLabel(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = .systemFont(ofSize: 12.5, weight: .medium)
        lbl.alignment = .right
        lbl.setContentHuggingPriority(.required, for: .horizontal)
        return lbl
    }

    private func currentPassword() -> String {
        showingPassword ? plainPasswordField.stringValue : passwordField.stringValue
    }

    private func setBusy(_ busy: Bool) {
        emailField.isEnabled = !busy
        passwordField.isEnabled = !busy
        plainPasswordField.isEnabled = !busy
        showPasswordBtn.isEnabled = !busy
        regionPopup.isEnabled = !busy
        deviceIdField.isEnabled = !busy
        signOutBtn.isEnabled = !busy
        cancelBtn.isEnabled = !busy
        connectBtn.isEnabled = !busy
        connectBtn.title = busy ? "Connecting…" : "Connect Camera"
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    @objc private func toggleShowPassword() {
        showingPassword.toggle()
        if showingPassword {
            plainPasswordField.stringValue = passwordField.stringValue
            passwordField.isHidden = true
            plainPasswordField.isHidden = false
            showPasswordBtn.title = "Hide"
            sheetWindow.makeFirstResponder(plainPasswordField)
        } else {
            passwordField.stringValue = plainPasswordField.stringValue
            plainPasswordField.isHidden = true
            passwordField.isHidden = false
            showPasswordBtn.title = "Show"
            sheetWindow.makeFirstResponder(passwordField)
        }
    }

    @objc private func handleCancel() {
        hostWindow?.endSheet(sheetWindow, returnCode: .cancel)
    }

    @objc private func handleConnect() {
        let email = emailField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = currentPassword()
        guard !email.isEmpty, !password.isEmpty else {
            errorLabel.stringValue = "Enter your Tuya Smart email and password."
            errorLabel.isHidden = false
            return
        }
        let regionHost = (regionPopup.selectedItem?.representedObject as? String) ?? "auto"
        let manualId = deviceIdField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        errorLabel.isHidden = true
        setBusy(true)

        Task { [weak self] in
            guard let self else { return }
            do {
                let newState = try await self.manager.connectTuya(
                    email: email,
                    password: password,
                    requestedRegion: regionHost,
                    manualDeviceId: manualId
                )
                self.passwordField.stringValue = ""
                self.plainPasswordField.stringValue = ""
                self.setBusy(false)
                self.hostWindow?.endSheet(self.sheetWindow, returnCode: .OK)
                self.onConnected(newState)
            } catch {
                self.setBusy(false)
                self.errorLabel.stringValue = error.localizedDescription
                self.errorLabel.isHidden = false
            }
        }
    }

    @objc private func handleSignOut() {
        setBusy(true)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.manager.disconnectTuya()
                self.setBusy(false)
                self.hostWindow?.endSheet(self.sheetWindow, returnCode: .OK)
                self.onDisconnected()
            } catch {
                self.setBusy(false)
                self.errorLabel.stringValue = error.localizedDescription
                self.errorLabel.isHidden = false
            }
        }
    }
}
