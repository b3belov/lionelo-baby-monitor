import AppKit
import Foundation

@MainActor
final class ConnectSheetController: NSObject {
    private let sheetWindow: NSWindow
    private let contentRoot = NSView()
    private let emailField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let plainPasswordField = NSTextField()
    private let showPasswordBtn = NSButton(title: "Show", target: nil, action: nil)
    private let regionPopup = NSPopUpButton()
    private let deviceIdField = NSTextField()
    private let statusIcon = NSImageView()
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
            contentRect: NSRect(x: 0, y: 0, width: 452, height: 290),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        self.sheetWindow.title = "Tuya Smart Account"
        super.init()
        buildUI()
    }

    func present(on parent: NSWindow) {
        hostWindow = parent
        errorLabel.stringValue = ""
        errorLabel.isHidden = true

        let connectedCam = manager.state.cameras.first
        signOutBtn.isHidden = (connectedCam == nil)
        if let cam = connectedCam {
            statusIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
            statusIcon.contentTintColor = .systemGreen
            lanHintLabel.stringValue = "Connected: \(cam.name) (\(cam.region))"
            if deviceIdField.stringValue.isEmpty {
                deviceIdField.stringValue = cam.deviceId
            }
        } else {
            statusIcon.image = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)
            statusIcon.contentTintColor = .secondaryLabelColor
            lanHintLabel.stringValue = "Scanning local Wi-Fi for camera…"
        }

        setBusy(false)
        resizeSheetToFit()

        parent.beginSheet(sheetWindow) { _ in }
        sheetWindow.makeFirstResponder(emailField)

        if connectedCam == nil {
            Task { [weak self] in
                let devices = await Go2RtcManager.discoverLanDevices(timeoutSeconds: 3.5)
                guard let self else { return }
                if let first = devices.first {
                    self.statusIcon.image = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)
                    self.statusIcon.contentTintColor = .systemGreen
                    self.lanHintLabel.stringValue = "Camera detected on Wi-Fi: \(first.ip) (Tuya v\(first.version.isEmpty ? "3.4" : first.version))"
                    if self.deviceIdField.stringValue.isEmpty {
                        self.deviceIdField.stringValue = first.deviceId
                    }
                } else {
                    self.statusIcon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
                    self.statusIcon.contentTintColor = .secondaryLabelColor
                    self.lanHintLabel.stringValue = "Credentials are stored locally only (chmod 600)."
                }
            }
        }
    }

    private func resizeSheetToFit() {
        contentRoot.layoutSubtreeIfNeeded()
        let fit = contentRoot.fittingSize
        let targetWidth = max(452, fit.width)
        let targetHeight = max(250, fit.height)
        sheetWindow.setContentSize(NSSize(width: targetWidth, height: targetHeight))
    }

    private func buildUI() {
        contentRoot.translatesAutoresizingMaskIntoConstraints = false
        sheetWindow.contentView = contentRoot

        let titleLabel = NSTextField(labelWithString: "Connect Tuya Smart Account")
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.setContentHuggingPriority(.required, for: .vertical)

        let subtitle = NSTextField(wrappingLabelWithString: "Use your Tuya Smart email and password (not Smart Life or Lionelo Smart).")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.setContentHuggingPriority(.required, for: .vertical)

        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusIcon.widthAnchor.constraint(equalToConstant: 14),
            statusIcon.heightAnchor.constraint(equalToConstant: 14)
        ])

        lanHintLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        lanHintLabel.textColor = .secondaryLabelColor
        lanHintLabel.lineBreakMode = .byTruncatingTail

        let statusRow = NSStackView(views: [statusIcon, lanHintLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6
        statusRow.setContentHuggingPriority(.required, for: .vertical)

        // Form inputs with locked single-line heights so Auto Layout never stretches a row
        for field in [emailField, passwordField, plainPasswordField, deviceIdField] {
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
            field.bezelStyle = .roundedBezel
            field.setContentHuggingPriority(.required, for: .vertical)
            field.setContentCompressionResistancePriority(.required, for: .vertical)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }

        emailField.placeholderString = "you@example.com"
        passwordField.placeholderString = "Tuya Smart password"
        plainPasswordField.placeholderString = "Tuya Smart password"
        plainPasswordField.isHidden = true
        deviceIdField.placeholderString = "Optional — auto-discovered"

        showPasswordBtn.bezelStyle = .rounded
        showPasswordBtn.controlSize = .regular
        showPasswordBtn.target = self
        showPasswordBtn.action = #selector(toggleShowPassword)
        showPasswordBtn.setContentHuggingPriority(.required, for: .horizontal)
        showPasswordBtn.setContentHuggingPriority(.required, for: .vertical)

        regionPopup.addItem(withTitle: "Auto-detect (recommended)")
        regionPopup.lastItem?.representedObject = "auto"
        for region in allTuyaRegions {
            regionPopup.addItem(withTitle: region.label)
            regionPopup.lastItem?.representedObject = region.host
        }
        regionPopup.setContentHuggingPriority(.required, for: .vertical)

        // Password field container (stacks secure + plain inputs cleanly at exact height)
        let pwBox = NSView()
        pwBox.translatesAutoresizingMaskIntoConstraints = false
        pwBox.addSubview(passwordField)
        pwBox.addSubview(plainPasswordField)
        NSLayoutConstraint.activate([
            pwBox.heightAnchor.constraint(equalToConstant: 24),
            passwordField.leadingAnchor.constraint(equalTo: pwBox.leadingAnchor),
            passwordField.trailingAnchor.constraint(equalTo: pwBox.trailingAnchor),
            passwordField.centerYAnchor.constraint(equalTo: pwBox.centerYAnchor),
            plainPasswordField.leadingAnchor.constraint(equalTo: pwBox.leadingAnchor),
            plainPasswordField.trailingAnchor.constraint(equalTo: pwBox.trailingAnchor),
            plainPasswordField.centerYAnchor.constraint(equalTo: pwBox.centerYAnchor)
        ])

        let pwRow = NSStackView(views: [pwBox, showPasswordBtn])
        pwRow.orientation = .horizontal
        pwRow.alignment = .centerY
        pwRow.spacing = 8
        pwRow.setContentHuggingPriority(.required, for: .vertical)

        let grid = NSGridView(views: [
            [makeFormLabel("Email:"), emailField],
            [makeFormLabel("Password:"), pwRow],
            [makeFormLabel("Region:"), regionPopup],
            [makeFormLabel("Device ID:"), deviceIdField]
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.yPlacement = .center
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        grid.setContentHuggingPriority(.required, for: .vertical)

        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        errorLabel.setContentHuggingPriority(.required, for: .vertical)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true

        signOutBtn.bezelStyle = .rounded
        signOutBtn.attributedTitle = NSAttributedString(
            string: "Sign Out",
            attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.systemFont(ofSize: 13, weight: .regular)
            ]
        )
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

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footerRow = NSStackView(views: [signOutBtn, spinner, spacer, cancelBtn, connectBtn])
        footerRow.orientation = .horizontal
        footerRow.spacing = 8
        footerRow.alignment = .centerY
        footerRow.setContentHuggingPriority(.required, for: .vertical)

        let headerStack = NSStackView(views: [titleLabel, subtitle, statusRow])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 5

        let stack = NSStackView(views: [headerStack, grid, errorLabel, divider, footerRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentRoot.addSubview(stack)

        NSLayoutConstraint.activate([
            contentRoot.widthAnchor.constraint(equalToConstant: 452),
            stack.topAnchor.constraint(equalTo: contentRoot.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: contentRoot.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: contentRoot.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(equalTo: contentRoot.bottomAnchor, constant: -18),
            headerStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            subtitle.widthAnchor.constraint(equalTo: stack.widthAnchor),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        resizeSheetToFit()
    }

    private func makeFormLabel(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = .systemFont(ofSize: 12.5, weight: .medium)
        lbl.alignment = .right
        lbl.setContentHuggingPriority(.required, for: .horizontal)
        lbl.setContentHuggingPriority(.required, for: .vertical)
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
            resizeSheetToFit()
            return
        }
        let regionHost = (regionPopup.selectedItem?.representedObject as? String) ?? "auto"
        let manualId = deviceIdField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        errorLabel.isHidden = true
        resizeSheetToFit()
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
                self.resizeSheetToFit()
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
                self.resizeSheetToFit()
            }
        }
    }
}
