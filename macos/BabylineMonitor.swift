import AppKit
import Darwin
import Foundation
import UserNotifications
import WebKit

private extension NSToolbarItem.Identifier {
    static let cameraPicker = NSToolbarItem.Identifier("cameraPicker")
    static let qualitySegment = NSToolbarItem.Identifier("qualitySegment")
    static let miniMode = NSToolbarItem.Identifier("miniMode")
    static let floatOnTop = NSToolbarItem.Identifier("floatOnTop")
    static let account = NSToolbarItem.Identifier("account")
}

private final class HoverTrackingView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

/// Combined live level meter + draggable threshold slider on a single native-styled macOS track.
private final class ThresholdMeterSlider: NSControl {
    var minValue: Double = 10
    var maxValue: Double = 90
    var threshold: Double = 45 {
        didSet {
            threshold = min(maxValue, max(minValue, threshold))
            needsDisplay = true
        }
    }
    var liveLevel: Double = 0 {
        didSet {
            let clamped = min(100, max(0, liveLevel))
            if clamped != oldValue {
                liveLevel = clamped
                needsDisplay = true
            }
        }
    }
    var isAlertEnabled: Bool = false {
        didSet { needsDisplay = true }
    }
    var onThresholdChanged: ((Double) -> Void)?

    private var isDragging = false

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 22)
    }

    override var isFlipped: Bool { true }

    private var trackRect: NSRect {
        let knobRadius: CGFloat = 7.5
        let h: CGFloat = 7
        return NSRect(
            x: knobRadius,
            y: (bounds.height - h) / 2,
            width: max(1, bounds.width - knobRadius * 2),
            height: h
        )
    }

    private func xForPercent(_ pct: Double) -> CGFloat {
        let tr = trackRect
        let clamped = min(100, max(0, pct)) / 100.0
        return tr.minX + tr.width * CGFloat(clamped)
    }

    private func percentForX(_ x: CGFloat) -> Double {
        let tr = trackRect
        let ratio = (x - tr.minX) / max(1, tr.width)
        return min(maxValue, max(minValue, Double(ratio) * 100.0))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let tr = trackRect
        let radius = tr.height / 2

        // 1. Track well background
        let wellPath = NSBezierPath(roundedRect: tr, xRadius: radius, yRadius: radius)
        NSColor.quaternaryLabelColor.setFill()
        wellPath.fill()

        // 2. Subtle trigger-zone tint to the right of threshold when enabled
        let threshX = xForPercent(threshold)
        if isAlertEnabled {
            NSGraphicsContext.saveGraphicsState()
            wellPath.addClip()
            let zoneRect = NSRect(x: threshX, y: tr.minY, width: tr.maxX - threshX, height: tr.height)
            NSColor.systemOrange.withAlphaComponent(0.16).setFill()
            zoneRect.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 3. Live activity bar clipped cleanly inside track pill
        if liveLevel > 0.5 {
            NSGraphicsContext.saveGraphicsState()
            wellPath.addClip()
            let levelW = max(radius * 2, xForPercent(liveLevel) - tr.minX)
            let levelRect = NSRect(x: tr.minX, y: tr.minY, width: levelW, height: tr.height)
            let isHot = isAlertEnabled && liveLevel >= threshold
            let barColor = isHot ? NSColor.systemOrange : NSColor.systemGreen
            barColor.withAlphaComponent(isAlertEnabled ? 0.92 : 0.65).setFill()
            NSBezierPath(roundedRect: levelRect, xRadius: radius, yRadius: radius).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 4. Crisp native macOS draggable threshold thumb knob
        let knobSize: CGFloat = 15
        let knobRect = NSRect(
            x: threshX - knobSize / 2,
            y: tr.midY - knobSize / 2,
            width: knobSize,
            height: knobSize
        )
        let knobPath = NSBezierPath(ovalIn: knobRect)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowColor = NSColor.black.withAlphaComponent(isAlertEnabled ? 0.35 : 0.18)
        shadow.set()

        let fillColor: NSColor
        if !isAlertEnabled {
            fillColor = NSColor.white.withAlphaComponent(0.55)
        } else if isDragging {
            fillColor = NSColor(calibratedWhite: 0.93, alpha: 1)
        } else {
            fillColor = NSColor.white
        }
        fillColor.setFill()
        knobPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.black.withAlphaComponent(isAlertEnabled ? 0.22 : 0.12).setStroke()
        knobPath.lineWidth = 0.75
        knobPath.stroke()

        // Tiny center accent dot inside thumb when active so it reads unmistakably as the trigger point
        if isAlertEnabled {
            let dotSize: CGFloat = 4
            let dotRect = NSRect(
                x: knobRect.midX - dotSize / 2,
                y: knobRect.midY - dotSize / 2,
                width: dotSize,
                height: dotSize
            )
            let dotColor = liveLevel >= threshold ? NSColor.systemOrange : NSColor.controlAccentColor
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isAlertEnabled else { return }
        isDragging = true
        updateFromEvent(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isAlertEnabled, isDragging else { return }
        updateFromEvent(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        needsDisplay = true
    }

    private func updateFromEvent(_ event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let next = percentForX(pt.x).rounded()
        if next != threshold {
            threshold = next
            onThresholdChanged?(threshold)
        }
    }
}

/// Combined speaker volume slider + live nursery audio activity meter on a single macOS track.
private final class VolumeMeterSlider: NSControl {
    var volume: Double = 85 {
        didSet {
            volume = min(100, max(0, volume))
            needsDisplay = true
        }
    }
    var liveLevel: Double = 0 {
        didSet {
            let clamped = min(100, max(0, liveLevel))
            if clamped != oldValue {
                liveLevel = clamped
                needsDisplay = true
            }
        }
    }
    var alertThreshold: Double = 45 {
        didSet { needsDisplay = true }
    }
    var isAlertEnabled: Bool = false {
        didSet { needsDisplay = true }
    }
    var isMuted: Bool = false {
        didSet { needsDisplay = true }
    }
    var onVolumeChanged: ((Double) -> Void)?

    private var isDragging = false

    override var intrinsicContentSize: NSSize {
        NSSize(width: 128, height: 22)
    }

    override var isFlipped: Bool { true }

    private var trackRect: NSRect {
        let knobRadius: CGFloat = 7.5
        let h: CGFloat = 7
        return NSRect(
            x: knobRadius,
            y: (bounds.height - h) / 2,
            width: max(1, bounds.width - knobRadius * 2),
            height: h
        )
    }

    private func xForPercent(_ pct: Double) -> CGFloat {
        let tr = trackRect
        let clamped = min(100, max(0, pct)) / 100.0
        return tr.minX + tr.width * CGFloat(clamped)
    }

    private func percentForX(_ x: CGFloat) -> Double {
        let tr = trackRect
        let ratio = (x - tr.minX) / max(1, tr.width)
        return min(100, max(0, Double(ratio) * 100.0))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let tr = trackRect
        let radius = tr.height / 2

        // 1. Track well background
        let wellPath = NSBezierPath(roundedRect: tr, xRadius: radius, yRadius: radius)
        NSColor.quaternaryLabelColor.setFill()
        wellPath.fill()

        // 2. Volume range fill (left -> volume knob)
        let volPct = isMuted ? 0 : volume
        let volX = xForPercent(volPct)
        if volPct > 0.5 {
            NSGraphicsContext.saveGraphicsState()
            wellPath.addClip()
            let volRect = NSRect(x: tr.minX, y: tr.minY, width: max(radius * 2, volX - tr.minX), height: tr.height)
            NSColor.controlAccentColor.withAlphaComponent(isEnabled ? 0.34 : 0.16).setFill()
            NSBezierPath(roundedRect: volRect, xRadius: radius, yRadius: radius).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 3. Live nursery audio activity bar inside the same track
        if liveLevel > 0.5 {
            NSGraphicsContext.saveGraphicsState()
            wellPath.addClip()
            let levelW = max(radius * 2, xForPercent(liveLevel) - tr.minX)
            let levelRect = NSRect(x: tr.minX, y: tr.minY, width: levelW, height: tr.height)
            let isHot = isAlertEnabled && liveLevel >= alertThreshold
            let barColor = isHot ? NSColor.systemOrange : NSColor.systemGreen
            barColor.withAlphaComponent(isMuted ? 0.55 : 0.90).setFill()
            NSBezierPath(roundedRect: levelRect, xRadius: radius, yRadius: radius).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 4. Native macOS circular volume thumb knob
        let knobSize: CGFloat = 15
        let knobRect = NSRect(
            x: volX - knobSize / 2,
            y: tr.midY - knobSize / 2,
            width: knobSize,
            height: knobSize
        )
        let knobPath = NSBezierPath(ovalIn: knobRect)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowColor = NSColor.black.withAlphaComponent(isEnabled ? 0.35 : 0.16)
        shadow.set()

        let fillColor: NSColor
        if !isEnabled {
            fillColor = NSColor.white.withAlphaComponent(0.5)
        } else if isDragging {
            fillColor = NSColor(calibratedWhite: 0.93, alpha: 1)
        } else {
            fillColor = NSColor.white
        }
        fillColor.setFill()
        knobPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.black.withAlphaComponent(isEnabled ? 0.22 : 0.12).setStroke()
        knobPath.lineWidth = 0.75
        knobPath.stroke()

        if isEnabled {
            let dotSize: CGFloat = 4
            let dotRect = NSRect(
                x: knobRect.midX - dotSize / 2,
                y: knobRect.midY - dotSize / 2,
                width: dotSize,
                height: dotSize
            )
            let dotColor = isMuted ? NSColor.systemRed : NSColor.controlAccentColor
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isDragging = true
        updateFromEvent(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isDragging else { return }
        updateFromEvent(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        needsDisplay = true
    }

    private func updateFromEvent(_ event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let next = percentForX(pt.x).rounded()
        volume = next
        if next > 0 { isMuted = false }
        onVolumeChanged?(next)
    }
}

/// Native macOS press-and-hold directional button with guaranteed mouse-up tracking.
private final class PTZHoldButton: NSView {
    let direction: PTZDirection?
    private let symbolName: String
    private let symbolPointSize: CGFloat
    var onPressStart: (() -> Void)?
    var onPressEnd: (() -> Void)?
    var onTap: (() -> Void)?

    var isPressed: Bool = false {
        didSet {
            if isPressed != oldValue { needsDisplay = true }
        }
    }
    var isHovered: Bool = false {
        didSet {
            if isHovered != oldValue { needsDisplay = true }
        }
    }
    var isEnabled: Bool = true {
        didSet { needsDisplay = true }
    }

    private var tracking: NSTrackingArea?

    init(direction: PTZDirection?, symbol: String, pointSize: CGFloat = 15, tooltip: String) {
        self.direction = direction
        self.symbolName = symbol
        self.symbolPointSize = pointSize
        super.init(frame: .zero)
        self.toolTip = tooltip
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let insetRect = bounds.insetBy(dx: 1, dy: 1)
        let circle = NSBezierPath(ovalIn: insetRect)

        let bgColor: NSColor
        if !isEnabled {
            bgColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.35)
        } else if isPressed {
            bgColor = NSColor.controlAccentColor
        } else if isHovered {
            bgColor = NSColor.controlAccentColor.withAlphaComponent(0.18)
        } else if direction == nil {
            bgColor = NSColor.tertiaryLabelColor.withAlphaComponent(0.18)
        } else {
            bgColor = NSColor.controlBackgroundColor.withAlphaComponent(0.9)
        }
        bgColor.setFill()
        circle.fill()

        let strokeColor: NSColor = isPressed
            ? NSColor.controlAccentColor
            : NSColor.separatorColor.withAlphaComponent(0.6)
        strokeColor.setStroke()
        circle.lineWidth = 0.75
        circle.stroke()

        let config = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .semibold)
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(config) {
            let tint: NSColor
            if !isEnabled {
                tint = .tertiaryLabelColor
            } else if isPressed {
                tint = .white
            } else if direction == nil {
                tint = .secondaryLabelColor
            } else {
                tint = .labelColor
            }

            let size = img.size
            let drawRect = NSRect(
                x: (bounds.width - size.width) / 2,
                y: (bounds.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
            let tinted = NSImage(size: size, flipped: false) { rect in
                img.draw(in: rect)
                tint.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: drawRect)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        if direction != nil {
            onPressStart?()
        } else {
            onTap?()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        if direction != nil {
            onPressEnd?()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate, NSToolbarDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UNUserNotificationCenterDelegate {
    private let manager = Go2RtcManager()
    private let ptzController = TuyaPTZController()
    private let backgroundMonitor = BackgroundStreamMonitor()
    private var backgroundActivity: NSObjectProtocol?
    private var connectSheet: ConnectSheetController?

    private var window: NSWindow!
    private var rootView: NSView!
    private var toolbar: NSToolbar!
    private var titleAccessory: NSTitlebarAccessoryViewController!
    private var titleField: NSTextField!
    private var subtitleField: NSTextField!
    private var stageContainer: HoverTrackingView!
    private var webView: WKWebView!
    private var bottomBar: NSVisualEffectView!
    private var bottomDivider: NSBox!
    private var normalLayoutConstraints: [NSLayoutConstraint] = []
    private var miniLayoutConstraints: [NSLayoutConstraint] = []

    // Empty state & native HUD overlays over video
    private var emptyOverlay: NSView!
    private var alertPill: NSVisualEffectView!
    private var alertPillLabel: NSTextField!
    private var miniHud: NSVisualEffectView!
    private var miniMuteBtn: NSButton!

    // Native Toolbar controls
    private var cameraPopup: NSPopUpButton!
    private var qualityControl: NSSegmentedControl!
    private var miniBtn: NSButton!
    private var floatBtn: NSButton!
    private var accountBtn: NSButton!

    // Native Bottom Bar & Alerts Popover controls
    private var muteBtn: NSButton!
    private var volumeMeterSlider: VolumeMeterSlider!
    private var alertsBtn: NSButton!
    private var alertsPopover: NSPopover!
    private var ptzBtn: NSButton!
    private var ptzPopover: NSPopover!
    private var ptzStatusLabel: NSTextField!
    private var ptzInvertSwitch: NSSwitch!
    private var ptzDirButtons: [PTZDirection: PTZHoldButton] = [:]
    private var ptzStopButton: PTZHoldButton!
    private var soundAlertSwitch: NSSwitch!
    private var soundMeterSlider: ThresholdMeterSlider!
    private var soundThresholdValueLabel: NSTextField!
    private var motionAlertSwitch: NSSwitch!
    private var motionMeterSlider: ThresholdMeterSlider!
    private var motionThresholdValueLabel: NSTextField!
    private var chimeSwitch: NSSwitch!
    private var snapshotBtn: NSButton!
    private var fullscreenBtn: NSButton!
    private var reconnectBtn: NSButton!
    private var rtspBtn: NSButton!

    // Menu Bar (NSStatusItem)
    private var statusItem: NSStatusItem!
    private var statusHeaderItem: NSMenuItem!
    private var toggleWindowItem: NSMenuItem!
    private var startInMenuBarItem: NSMenuItem!
    private var floatOnTopItem: NSMenuItem!
    private var miniModeItem: NSMenuItem!
    private var muteItem: NSMenuItem!
    private var soundAlertMenuItem: NSMenuItem!
    private var motionAlertMenuItem: NSMenuItem!
    private var hdItem: NSMenuItem!
    private var sdItem: NSMenuItem!

    // State
    private let normalMinSize = NSSize(width: 680, height: 420)
    private let miniMinSize = NSSize(width: 240, height: 135)
    private let defaultMiniSize = NSSize(width: 320, height: 180)
    private let defaultNormalSize = NSSize(width: 960, height: 600)

    private var activeCameraIndex = 0
    private var quality: String = "hd"
    private var muted = false
    private var alwaysOnTop = false
    private var miniMode = false

    private var soundAlertEnabled = false
    private var soundThreshold: Double = 45
    private var soundAlertActive = false
    private var loudSince: Date?
    private var soundHoldUntil: Date = .distantPast
    private var lastSoundNotificationAt: Date = .distantPast

    private var motionAlertEnabled = false
    private var motionThreshold: Double = 30
    private var motionAlertActive = false
    private var motionHotFrames = 0
    private var motionHoldUntil: Date = .distantPast
    private var lastMotionNotificationAt: Date = .distantPast

    private var alertChimeEnabled = true
    private var startInMenuBarOnly = false
    private var isInTaskbarMode = false
    private var backgroundHandoffWork: DispatchWorkItem?
    private var foregroundHandoffWork: DispatchWorkItem?
    private var ptzInvertControls = false
    private var ptzStatus: PTZStatus = .idle
    private var ptzPressStartedAt: Date?
    private var ptzDelayedStopWork: DispatchWorkItem?
    private var ptzMotionSuppressUntil: Date = .distantPast
    private var activeArrowKeyCode: UInt16?
    private var keyEventMonitor: Any?
    private var sigtermSource: DispatchSourceSignal?

    private var statusKind = "idle"
    private var statusText = "Starting…"
    private var playerLoaded = false
    private var normalWindowFrame: NSRect?
    private var isQuitting = false

    private var anyAlertEnabled: Bool { soundAlertEnabled || motionAlertEnabled }
    private var anyAlertActive: Bool { soundAlertActive || motionAlertActive }

    private var activeCamera: CameraRecord? {
        guard activeCameraIndex >= 0 && activeCameraIndex < manager.state.cameras.count else { return nil }
        return manager.state.cameras[activeCameraIndex]
    }

    private var activeStreamName: String? {
        guard let cam = activeCamera else { return nil }
        return quality == "sd" ? cam.sdStream : cam.hdStream
    }

    private var activeRtspURL: String {
        guard let cam = activeCamera else { return "" }
        return quality == "sd" ? cam.rtspSd : cam.rtspHd
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination("Babyline Monitor stays active in the Menu Bar")
        ProcessInfo.processInfo.disableSuddenTermination()
        UNUserNotificationCenter.current().delegate = self
        loadSavedAlertPreferences()
        let launchHidden = startInMenuBarOnly && !manager.state.cameras.isEmpty
        isInTaskbarMode = launchHidden
        NSApp.setActivationPolicy(launchHidden ? .accessory : .regular)

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )
        signal(SIGTERM, SIG_IGN)
        let sigSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigSrc.setEventHandler { [weak self] in
            self?.quitApp()
        }
        sigSrc.resume()
        sigtermSource = sigSrc

        ptzController.onStatusChange = { [weak self] status in
            self?.handlePtzStatusChange(status)
        }
        configureBackgroundMonitorCallbacks()
        setupMainMenu()
        setupStatusBar()
        setupWindow(showImmediately: !launchHidden)
        installArrowKeyMonitor()
        requestNotificationPermission()

        connectSheet = ConnectSheetController(
            manager: manager,
            onConnected: { [weak self] _ in
                self?.activeCameraIndex = 0
                self?.ptzController.resetCache()
                self?.syncCameraUI(reloadStream: true)
            },
            onDisconnected: { [weak self] in
                self?.activeCameraIndex = 0
                self?.ptzController.resetCache()
                self?.backgroundMonitor.stop()
                self?.syncCameraUI(reloadStream: true)
            }
        )

        Task { [weak self] in
            await self?.bootGo2rtc()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isQuitting || isSystemShutdownEvent() {
            isQuitting = true
            return .terminateNow
        }
        // Pressing ⌘Q or Dock → Quit always closes the main window into Menu Bar mode
        // instead of killing the Menu Bar icon & background notifications.
        // Use "Quit Babyline Monitor" in the Menu Bar icon (or ⌥⌘Q) to exit completely.
        if !isInTaskbarMode || window?.isVisible == true {
            enterTaskbarMode()
        }
        return .terminateCancel
    }

    private func isSystemShutdownEvent() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let reasonDesc = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) else {
            return false
        }
        let reason = reasonDesc.enumCodeValue
        let systemReasons: Set<OSType> = [
            OSType(kAELogOut),
            OSType(kAEReallyLogOut),
            OSType(kAERestart),
            OSType(kAEShutDown)
        ]
        return systemReasons.contains(reason)
    }

    @objc private func systemWillPowerOff() {
        isQuitting = true
    }

    func applicationWillTerminate(_ notification: Notification) {
        isQuitting = true
        sigtermSource?.cancel()
        sigtermSource = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        backgroundHandoffWork?.cancel()
        foregroundHandoffWork?.cancel()
        if let monitor = keyEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyEventMonitor = nil
        }
        backgroundMonitor.stop()
        ptzController.disconnect()
        if let activity = backgroundActivity {
            ProcessInfo.processInfo.endActivity(activity)
            backgroundActivity = nil
        }
        manager.stop()
    }

    func applicationWillResignActive(_ notification: Notification) {
        stopPtzImmediately()
    }

    private func configureBackgroundMonitorCallbacks() {
        backgroundMonitor.onStatus = { [weak self] kind, text in
            guard let self, self.isInTaskbarMode else { return }
            self.setStatus(kind: kind, text: text)
        }
        backgroundMonitor.onAudioLevel = { [weak self] level in
            guard let self, self.isInTaskbarMode else { return }
            self.handleAudioLevel(level)
        }
        backgroundMonitor.onMotionLevel = { [weak self] level in
            guard let self, self.isInTaskbarMode else { return }
            self.handleMotionLevel(level)
        }
        backgroundMonitor.onConnected = { [weak self] in
            guard let self, self.isInTaskbarMode else { return }
            self.completeBackgroundHandoff()
        }
    }

    private func updateBackgroundActivity() {
        let shouldHold = !manager.state.cameras.isEmpty
        if shouldHold && backgroundActivity == nil {
            backgroundActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Live nursery monitoring and background sound/movement notifications"
            )
        } else if !shouldHold, let activity = backgroundActivity {
            ProcessInfo.processInfo.endActivity(activity)
            backgroundActivity = nil
        }
    }

    private func bootGo2rtc() async {
        setStatus(kind: "connecting", text: "Starting streamer…")
        do {
            try await manager.start()
            syncCameraUI(reloadStream: false)
            if manager.state.cameras.isEmpty {
                let url = manager.playerURL(streamName: nil)
                webView.load(URLRequest(url: url))
                setStatus(kind: "idle", text: "Sign in to Tuya Smart")
            } else if isInTaskbarMode, let stream = activeStreamName {
                // Start native background monitoring directly without ever opening the main window
                backgroundMonitor.start(
                    rtspPort: manager.rtspPort,
                    streamName: stream,
                    playAudio: !muted,
                    volumePercent: volumeMeterSlider.volume,
                    detectMotion: motionAlertEnabled
                )
            } else {
                let url = manager.playerURL(streamName: activeStreamName)
                webView.load(URLRequest(url: url))
            }
        } catch {
            setStatus(kind: "error", text: error.localizedDescription)
        }
    }

    // MARK: - Native Window, Toolbar & Bottom Control Bar

    private func setupWindow(showImmediately: Bool) {
        let contentRect = NSRect(origin: .zero, size: defaultNormalSize)
        window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Babyline 8.4"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.minSize = normalMinSize
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        window.center()

        buildTitlebarAccessory()
        window.addTitlebarAccessoryViewController(titleAccessory)

        if let saved = UserDefaults.standard.string(forKey: "BabylineNormalFrame") {
            let rect = NSRectFromString(saved)
            if rect.width >= normalMinSize.width && rect.height >= normalMinSize.height {
                window.setFrame(rect, display: false)
            }
        }

        buildToolbarControls()
        toolbar = NSToolbar(identifier: "BabylineMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        rootView = NSView(frame: contentRect)
        rootView.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = rootView

        // Stage container (video + native overlays)
        stageContainer = HoverTrackingView()
        stageContainer.translatesAutoresizingMaskIntoConstraints = false
        stageContainer.wantsLayer = true
        stageContainer.layer?.backgroundColor = NSColor.black.cgColor
        stageContainer.onHoverChanged = { [weak self] hovering in
            guard let self, self.miniMode else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                self.miniHud.animator().alphaValue = hovering ? 1.0 : 0.0
            }
        }

        let userContent = WKUserContentController()
        userContent.add(self, name: "nativeApp")
        let config = WKWebViewConfiguration()
        config.userContentController = userContent
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.preferences.isElementFullscreenEnabled = true

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        stageContainer.addSubview(webView)

        buildEmptyOverlay()
        buildAlertPill()
        buildMiniHud()

        bottomDivider = NSBox()
        bottomDivider.boxType = .separator
        bottomDivider.translatesAutoresizingMaskIntoConstraints = false

        bottomBar = buildBottomBar()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        rootView.addSubview(stageContainer)
        rootView.addSubview(bottomDivider)
        rootView.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            stageContainer.topAnchor.constraint(equalTo: rootView.topAnchor),
            stageContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            stageContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),

            webView.topAnchor.constraint(equalTo: stageContainer.topAnchor),
            webView.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor)
        ])

        normalLayoutConstraints = [
            stageContainer.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),
            bottomDivider.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
            bottomBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 44)
        ]
        miniLayoutConstraints = [
            stageContainer.bottomAnchor.constraint(equalTo: rootView.bottomAnchor)
        ]
        NSLayoutConstraint.activate(normalLayoutConstraints)

        if showImmediately {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func buildTitlebarAccessory() {
        titleAccessory = NSTitlebarAccessoryViewController()
        titleAccessory.layoutAttribute = .leading

        titleField = NSTextField(labelWithString: "Babyline 8.4")
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail

        subtitleField = NSTextField(labelWithString: "Starting…")
        subtitleField.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [titleField, subtitleField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 36))
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        titleAccessory.view = container
    }

    private func buildToolbarControls() {
        cameraPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        cameraPopup.controlSize = .regular
        cameraPopup.target = self
        cameraPopup.action = #selector(cameraSelectionChanged)

        qualityControl = NSSegmentedControl(labels: ["HD", "SD"], trackingMode: .selectOne, target: self, action: #selector(qualitySegmentChanged))
        qualityControl.segmentStyle = .texturedRounded
        qualityControl.selectedSegment = quality == "sd" ? 1 : 0
        qualityControl.setWidth(40, forSegment: 0)
        qualityControl.setWidth(40, forSegment: 1)

        miniBtn = makeToolbarButton(symbol: "pip.enter", title: "", tooltip: "Mini Mode (⌘⇧M)", action: #selector(toggleMiniMode))
        floatBtn = makeToolbarButton(symbol: "pin", title: "", tooltip: "Float on Top (⌘T)", action: #selector(toggleFloatOnTop))
        accountBtn = makeToolbarButton(symbol: "person.crop.circle", title: "", tooltip: "Tuya Account Settings (⌘,)", action: #selector(openAccountModal))
    }

    private func makeToolbarButton(symbol: String, title: String, tooltip: String, action: Selector) -> NSButton {
        let btn = NSButton(frame: .zero)
        btn.bezelStyle = .texturedRounded
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        btn.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        btn.title = title
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        return btn
    }

    private func buildBottomBar() -> NSVisualEffectView {
        let bar = NSVisualEffectView()
        bar.material = .headerView
        bar.blendingMode = .withinWindow
        bar.state = .followsWindowActiveState

        muteBtn = NSButton(frame: .zero)
        muteBtn.bezelStyle = .rounded
        muteBtn.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Mute")
        muteBtn.imagePosition = .imageLeading
        muteBtn.title = "Mute"
        muteBtn.toolTip = "Mute / Unmute Audio (⌘⇧A)"
        muteBtn.target = self
        muteBtn.action = #selector(toggleMute)

        volumeMeterSlider = VolumeMeterSlider()
        volumeMeterSlider.volume = 85
        volumeMeterSlider.alertThreshold = soundThreshold
        volumeMeterSlider.isAlertEnabled = soundAlertEnabled
        volumeMeterSlider.isMuted = muted
        volumeMeterSlider.toolTip = "Volume & live nursery audio level"
        volumeMeterSlider.translatesAutoresizingMaskIntoConstraints = false
        volumeMeterSlider.widthAnchor.constraint(equalToConstant: 124).isActive = true
        volumeMeterSlider.onVolumeChanged = { [weak self] value in
            self?.applyVolumeChange(Int(value))
        }

        let div1 = makeVerticalSeparator()

        alertsBtn = NSButton(frame: .zero)
        alertsBtn.bezelStyle = .rounded
        alertsBtn.image = NSImage(systemSymbolName: "bell.slash", accessibilityDescription: "Alerts")
        alertsBtn.imagePosition = .imageLeading
        alertsBtn.title = "Alerts"
        alertsBtn.toolTip = "Configure Sound & Movement Alerts"
        alertsBtn.target = self
        alertsBtn.action = #selector(toggleAlertsPopover)

        buildAlertsPopover()

        ptzBtn = NSButton(frame: .zero)
        ptzBtn.bezelStyle = .rounded
        ptzBtn.image = NSImage(systemSymbolName: "dpad.fill", accessibilityDescription: "Pan & Tilt")
            ?? NSImage(systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right", accessibilityDescription: "Pan & Tilt")
        ptzBtn.imagePosition = .imageLeading
        ptzBtn.title = "Move"
        ptzBtn.toolTip = "Pan & Tilt Camera (Arrow Keys)"
        ptzBtn.target = self
        ptzBtn.action = #selector(togglePtzPopover)

        buildPtzPopover()

        let div2 = makeVerticalSeparator()

        snapshotBtn = makeBarIconButton(symbol: "camera", tooltip: "Save Snapshot to Desktop", action: #selector(takeSnapshot))
        fullscreenBtn = makeBarIconButton(symbol: "arrow.up.left.and.arrow.down.right", tooltip: "Toggle Fullscreen", action: #selector(toggleWindowFullscreen))
        reconnectBtn = makeBarIconButton(symbol: "arrow.clockwise", tooltip: "Reconnect Stream (⌘R)", action: #selector(reconnectStream))

        rtspBtn = NSButton(frame: .zero)
        rtspBtn.bezelStyle = .rounded
        rtspBtn.image = NSImage(systemSymbolName: "link", accessibilityDescription: "Copy RTSP URL")
        rtspBtn.imagePosition = .imageLeading
        rtspBtn.title = "RTSP"
        rtspBtn.toolTip = "Copy local RTSP URL for VLC / IINA / OBS"
        rtspBtn.target = self
        rtspBtn.action = #selector(copyRtspURL)

        let flexSpacer = NSView()
        flexSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [
            muteBtn, volumeMeterSlider,
            div1,
            alertsBtn, ptzBtn,
            flexSpacer,
            div2,
            snapshotBtn, fullscreenBtn, reconnectBtn, rtspBtn
        ])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])

        return bar
    }

    private func buildAlertsPopover() {
        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 292, height: 184))
        root.translatesAutoresizingMaskIntoConstraints = false

        let header = NSTextField(labelWithString: "Nursery Alerts")
        header.font = .systemFont(ofSize: 13.5, weight: .semibold)

        // Sound Alert section: switch + single combined live bar & threshold slider
        soundAlertSwitch = NSSwitch()
        soundAlertSwitch.controlSize = .small
        soundAlertSwitch.state = soundAlertEnabled ? .on : .off
        soundAlertSwitch.target = self
        soundAlertSwitch.action = #selector(soundAlertSwitchChanged)

        let soundTitle = NSTextField(labelWithString: "Sound Alert")
        soundTitle.font = .systemFont(ofSize: 12.5, weight: .medium)
        soundThresholdValueLabel = NSTextField(labelWithString: "\(Int(soundThreshold))%")
        soundThresholdValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        soundThresholdValueLabel.textColor = .secondaryLabelColor
        let soundSpacer = NSView()
        soundSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let soundHeaderRow = NSStackView(views: [soundTitle, soundSpacer, soundThresholdValueLabel, soundAlertSwitch])
        soundHeaderRow.orientation = .horizontal
        soundHeaderRow.alignment = .centerY
        soundHeaderRow.spacing = 8

        soundMeterSlider = ThresholdMeterSlider()
        soundMeterSlider.minValue = 10
        soundMeterSlider.maxValue = 90
        soundMeterSlider.threshold = soundThreshold
        soundMeterSlider.isAlertEnabled = soundAlertEnabled
        soundMeterSlider.toolTip = "Drag knob to set Sound Alert trigger threshold"
        soundMeterSlider.onThresholdChanged = { [weak self] value in
            guard let self else { return }
            self.soundThreshold = value
            self.volumeMeterSlider.alertThreshold = value
            self.soundThresholdValueLabel.stringValue = "\(Int(value))%"
            self.saveAlertPreferences()
        }

        let sep1 = NSBox()
        sep1.boxType = .separator

        // Movement Alert section: switch + single combined live bar & threshold slider
        motionAlertSwitch = NSSwitch()
        motionAlertSwitch.controlSize = .small
        motionAlertSwitch.state = motionAlertEnabled ? .on : .off
        motionAlertSwitch.target = self
        motionAlertSwitch.action = #selector(motionAlertSwitchChanged)

        let motionTitle = NSTextField(labelWithString: "Movement Alert")
        motionTitle.font = .systemFont(ofSize: 12.5, weight: .medium)
        motionThresholdValueLabel = NSTextField(labelWithString: "\(Int(motionThreshold))%")
        motionThresholdValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        motionThresholdValueLabel.textColor = .secondaryLabelColor
        let motionSpacer = NSView()
        motionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let motionHeaderRow = NSStackView(views: [motionTitle, motionSpacer, motionThresholdValueLabel, motionAlertSwitch])
        motionHeaderRow.orientation = .horizontal
        motionHeaderRow.alignment = .centerY
        motionHeaderRow.spacing = 8

        motionMeterSlider = ThresholdMeterSlider()
        motionMeterSlider.minValue = 10
        motionMeterSlider.maxValue = 85
        motionMeterSlider.threshold = motionThreshold
        motionMeterSlider.isAlertEnabled = motionAlertEnabled
        motionMeterSlider.toolTip = "Drag knob to set Movement Alert trigger threshold"
        motionMeterSlider.onThresholdChanged = { [weak self] value in
            guard let self else { return }
            self.motionThreshold = value
            self.motionThresholdValueLabel.stringValue = "\(Int(value))%"
            self.saveAlertPreferences()
        }

        let sep2 = NSBox()
        sep2.boxType = .separator

        // Alert Chime toggle
        chimeSwitch = NSSwitch()
        chimeSwitch.controlSize = .small
        chimeSwitch.state = alertChimeEnabled ? .on : .off
        chimeSwitch.target = self
        chimeSwitch.action = #selector(chimeSwitchChanged)

        let chimeTitle = NSTextField(labelWithString: "Play Alert Chime")
        chimeTitle.font = .systemFont(ofSize: 12)
        chimeTitle.textColor = .secondaryLabelColor
        let chimeSpacer = NSView()
        chimeSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let chimeRow = NSStackView(views: [chimeTitle, chimeSpacer, chimeSwitch])
        chimeRow.orientation = .horizontal
        chimeRow.alignment = .centerY

        let stack = NSStackView(views: [
            header,
            soundHeaderRow, soundMeterSlider,
            sep1,
            motionHeaderRow, motionMeterSlider,
            sep2,
            chimeRow
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 292),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            soundHeaderRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            soundMeterSlider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sep1.widthAnchor.constraint(equalTo: stack.widthAnchor),
            motionHeaderRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            motionMeterSlider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sep2.widthAnchor.constraint(equalTo: stack.widthAnchor),
            chimeRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        vc.view = root
        alertsPopover = NSPopover()
        alertsPopover.contentViewController = vc
        alertsPopover.behavior = .transient
    }

    private func buildPtzPopover() {
        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 232, height: 274))
        root.translatesAutoresizingMaskIntoConstraints = false

        let header = NSTextField(labelWithString: "Pan & Tilt")
        header.font = .systemFont(ofSize: 13.5, weight: .semibold)

        // Circular native D-pad well
        let padSize: CGFloat = 148
        let padContainer = NSView()
        padContainer.translatesAutoresizingMaskIntoConstraints = false
        padContainer.wantsLayer = true
        padContainer.layer?.cornerRadius = padSize / 2
        padContainer.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.35).cgColor

        func makeDirButton(_ dir: PTZDirection, symbol: String) -> PTZHoldButton {
            let btn = PTZHoldButton(direction: dir, symbol: symbol, pointSize: 15, tooltip: "Hold to move \(dir.label)")
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.onPressStart = { [weak self] in self?.beginPtzMove(dir) }
            btn.onPressEnd = { [weak self] in self?.endPtzMove() }
            ptzDirButtons[dir] = btn
            return btn
        }

        let upBtn = makeDirButton(.up, symbol: "chevron.up")
        let downBtn = makeDirButton(.down, symbol: "chevron.down")
        let leftBtn = makeDirButton(.left, symbol: "chevron.left")
        let rightBtn = makeDirButton(.right, symbol: "chevron.right")

        ptzStopButton = PTZHoldButton(direction: nil, symbol: "stop.fill", pointSize: 11, tooltip: "Stop movement")
        ptzStopButton.translatesAutoresizingMaskIntoConstraints = false
        ptzStopButton.onTap = { [weak self] in self?.stopPtzImmediately() }

        for view in [upBtn, downBtn, leftBtn, rightBtn, ptzStopButton!] {
            padContainer.addSubview(view)
        }

        let dirSize: CGFloat = 40
        let stopSize: CGFloat = 34
        let edgeInset: CGFloat = 8
        NSLayoutConstraint.activate([
            padContainer.widthAnchor.constraint(equalToConstant: padSize),
            padContainer.heightAnchor.constraint(equalToConstant: padSize),

            upBtn.widthAnchor.constraint(equalToConstant: dirSize),
            upBtn.heightAnchor.constraint(equalToConstant: dirSize),
            upBtn.centerXAnchor.constraint(equalTo: padContainer.centerXAnchor),
            upBtn.topAnchor.constraint(equalTo: padContainer.topAnchor, constant: edgeInset),

            downBtn.widthAnchor.constraint(equalToConstant: dirSize),
            downBtn.heightAnchor.constraint(equalToConstant: dirSize),
            downBtn.centerXAnchor.constraint(equalTo: padContainer.centerXAnchor),
            downBtn.bottomAnchor.constraint(equalTo: padContainer.bottomAnchor, constant: -edgeInset),

            leftBtn.widthAnchor.constraint(equalToConstant: dirSize),
            leftBtn.heightAnchor.constraint(equalToConstant: dirSize),
            leftBtn.centerYAnchor.constraint(equalTo: padContainer.centerYAnchor),
            leftBtn.leadingAnchor.constraint(equalTo: padContainer.leadingAnchor, constant: edgeInset),

            rightBtn.widthAnchor.constraint(equalToConstant: dirSize),
            rightBtn.heightAnchor.constraint(equalToConstant: dirSize),
            rightBtn.centerYAnchor.constraint(equalTo: padContainer.centerYAnchor),
            rightBtn.trailingAnchor.constraint(equalTo: padContainer.trailingAnchor, constant: -edgeInset),

            ptzStopButton.widthAnchor.constraint(equalToConstant: stopSize),
            ptzStopButton.heightAnchor.constraint(equalToConstant: stopSize),
            ptzStopButton.centerXAnchor.constraint(equalTo: padContainer.centerXAnchor),
            ptzStopButton.centerYAnchor.constraint(equalTo: padContainer.centerYAnchor)
        ])

        ptzStatusLabel = NSTextField(labelWithString: "Local Wi-Fi · Ready")
        ptzStatusLabel.font = .systemFont(ofSize: 11, weight: .regular)
        ptzStatusLabel.textColor = .secondaryLabelColor
        ptzStatusLabel.alignment = .center
        ptzStatusLabel.lineBreakMode = .byTruncatingTail

        let sep = NSBox()
        sep.boxType = .separator

        ptzInvertSwitch = NSSwitch()
        ptzInvertSwitch.controlSize = .small
        ptzInvertSwitch.state = ptzInvertControls ? .on : .off
        ptzInvertSwitch.target = self
        ptzInvertSwitch.action = #selector(ptzInvertSwitchChanged)

        let invertTitle = NSTextField(labelWithString: "Invert Controls")
        invertTitle.font = .systemFont(ofSize: 12)
        invertTitle.textColor = .secondaryLabelColor
        let invertSpacer = NSView()
        invertSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let invertRow = NSStackView(views: [invertTitle, invertSpacer, ptzInvertSwitch])
        invertRow.orientation = .horizontal
        invertRow.alignment = .centerY

        let hint = NSTextField(labelWithString: "Hold buttons or use Arrow keys")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.alignment = .center

        let stack = NSStackView(views: [header, padContainer, ptzStatusLabel, sep, invertRow, hint])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 232),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            header.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            ptzStatusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sep.widthAnchor.constraint(equalTo: stack.widthAnchor),
            invertRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        vc.view = root
        ptzPopover = NSPopover()
        ptzPopover.contentViewController = vc
        ptzPopover.behavior = .transient
        ptzPopover.delegate = self
    }

    private func makeBarIconButton(symbol: String, tooltip: String, action: Selector) -> NSButton {
        let btn = NSButton(frame: .zero)
        btn.bezelStyle = .rounded
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        btn.imagePosition = .imageOnly
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        return btn
    }

    private func makeVerticalSeparator() -> NSBox {
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sep.widthAnchor.constraint(equalToConstant: 1),
            sep.heightAnchor.constraint(equalToConstant: 18)
        ])
        return sep
    }

    private func buildEmptyOverlay() {
        emptyOverlay = NSView()
        emptyOverlay.translatesAutoresizingMaskIntoConstraints = false
        emptyOverlay.wantsLayer = true
        emptyOverlay.layer?.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.12, alpha: 1).cgColor

        let iconView = NSImageView()
        if let sym = NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil) {
            iconView.image = sym.withSymbolConfiguration(.init(pointSize: 36, weight: .regular))
        }
        iconView.contentTintColor = .controlAccentColor

        let heading = NSTextField(labelWithString: "Connect your Tuya Smart account")
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        heading.textColor = .white

        let body = NSTextField(wrappingLabelWithString: "Sign in locally to stream your Babyline 8.4 directly in this app.\nCredentials stay on disk in Application Support (chmod 600).")
        body.alignment = .center
        body.font = .systemFont(ofSize: 13)
        body.textColor = NSColor.white.withAlphaComponent(0.72)

        let btn = NSButton(title: "Connect Tuya Smart…", target: self, action: #selector(openAccountModal))
        btn.bezelStyle = .rounded
        btn.controlSize = .large
        btn.keyEquivalent = "\r"

        let stack = NSStackView(views: [iconView, heading, body, btn])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyOverlay.addSubview(stack)
        stageContainer.addSubview(emptyOverlay)

        NSLayoutConstraint.activate([
            emptyOverlay.topAnchor.constraint(equalTo: stageContainer.topAnchor),
            emptyOverlay.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor),
            emptyOverlay.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor),
            emptyOverlay.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: emptyOverlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyOverlay.centerYAnchor),
            body.widthAnchor.constraint(lessThanOrEqualToConstant: 380)
        ])
    }

    private func buildAlertPill() {
        alertPill = NSVisualEffectView()
        alertPill.material = .hudWindow
        alertPill.blendingMode = .withinWindow
        alertPill.state = .active
        alertPill.wantsLayer = true
        alertPill.layer?.cornerRadius = 15
        alertPill.layer?.masksToBounds = true
        alertPill.layer?.borderWidth = 1
        alertPill.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.6).cgColor
        alertPill.translatesAutoresizingMaskIntoConstraints = false
        alertPill.isHidden = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: nil)
        icon.contentTintColor = .systemOrange

        alertPillLabel = NSTextField(labelWithString: "Sound detected in nursery")
        alertPillLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        alertPillLabel.textColor = .white

        let stack = NSStackView(views: [icon, alertPillLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        alertPill.addSubview(stack)
        stageContainer.addSubview(alertPill)

        NSLayoutConstraint.activate([
            alertPill.topAnchor.constraint(equalTo: stageContainer.topAnchor, constant: 12),
            alertPill.centerXAnchor.constraint(equalTo: stageContainer.centerXAnchor),
            stack.topAnchor.constraint(equalTo: alertPill.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: alertPill.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: alertPill.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: alertPill.trailingAnchor, constant: -12)
        ])
    }

    private func buildMiniHud() {
        miniHud = NSVisualEffectView()
        miniHud.material = .hudWindow
        miniHud.blendingMode = .withinWindow
        miniHud.state = .active
        miniHud.wantsLayer = true
        miniHud.layer?.cornerRadius = 16
        miniHud.layer?.masksToBounds = true
        miniHud.translatesAutoresizingMaskIntoConstraints = false
        miniHud.isHidden = true
        miniHud.alphaValue = 0

        miniMuteBtn = NSButton(frame: .zero)
        miniMuteBtn.bezelStyle = .rounded
        miniMuteBtn.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Mute")
        miniMuteBtn.imagePosition = .imageOnly
        miniMuteBtn.target = self
        miniMuteBtn.action = #selector(toggleMute)

        let expandBtn = NSButton(frame: .zero)
        expandBtn.bezelStyle = .rounded
        expandBtn.image = NSImage(systemSymbolName: "pip.exit", accessibilityDescription: "Exit Mini Mode")
        expandBtn.imagePosition = .imageLeading
        expandBtn.title = "Expand"
        expandBtn.target = self
        expandBtn.action = #selector(exitMiniMode)

        let stack = NSStackView(views: [miniMuteBtn, expandBtn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        miniHud.addSubview(stack)
        stageContainer.addSubview(miniHud)

        NSLayoutConstraint.activate([
            miniHud.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor, constant: 10 * -1),
            miniHud.centerXAnchor.constraint(equalTo: stageContainer.centerXAnchor),
            stack.topAnchor.constraint(equalTo: miniHud.topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: miniHud.bottomAnchor, constant: -5),
            stack.leadingAnchor.constraint(equalTo: miniHud.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: miniHud.trailingAnchor, constant: -8)
        ])
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var ids: [NSToolbarItem.Identifier] = [.flexibleSpace]
        if manager.state.cameras.count > 1 {
            ids.append(.cameraPicker)
        }
        ids.append(contentsOf: [.qualitySegment, .miniMode, .floatOnTop, .account])
        return ids
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .cameraPicker, .qualitySegment, .miniMode, .floatOnTop, .account]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case .cameraPicker:
            item.view = cameraPopup
            item.label = "Camera"
        case .qualitySegment:
            item.view = qualityControl
            item.label = "Quality"
        case .miniMode:
            item.view = miniBtn
            item.label = "Mini"
        case .floatOnTop:
            item.view = floatBtn
            item.label = "Float"
        case .account:
            item.view = accountBtn
            item.label = "Account"
        default:
            return nil
        }
        return item
    }

    // MARK: - Menu Bar (NSStatusItem) & Main Menu

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.isVisible = true
        let menu = NSMenu()
        menu.autoenablesItems = false

        statusHeaderItem = NSMenuItem(title: "Babyline 8.4 — Starting…", action: nil, keyEquivalent: "")
        statusHeaderItem.isEnabled = false
        menu.addItem(statusHeaderItem)
        menu.addItem(.separator())

        toggleWindowItem = NSMenuItem(title: "Hide Monitor", action: #selector(toggleWindowVisibility), keyEquivalent: "0")
        toggleWindowItem.target = self
        menu.addItem(toggleWindowItem)

        floatOnTopItem = NSMenuItem(title: "Float on Top", action: #selector(toggleFloatOnTop), keyEquivalent: "t")
        floatOnTopItem.target = self
        menu.addItem(floatOnTopItem)

        miniModeItem = NSMenuItem(title: "Mini Mode", action: #selector(toggleMiniMode), keyEquivalent: "m")
        miniModeItem.keyEquivalentModifierMask = [.command, .shift]
        miniModeItem.target = self
        menu.addItem(miniModeItem)
        menu.addItem(.separator())

        muteItem = NSMenuItem(title: "Mute Audio", action: #selector(toggleMute), keyEquivalent: "a")
        muteItem.keyEquivalentModifierMask = [.command, .shift]
        muteItem.target = self
        menu.addItem(muteItem)

        soundAlertMenuItem = NSMenuItem(title: "Sound Alert", action: #selector(toggleSoundAlertFromMenu), keyEquivalent: "")
        soundAlertMenuItem.target = self
        menu.addItem(soundAlertMenuItem)

        motionAlertMenuItem = NSMenuItem(title: "Movement Alert", action: #selector(toggleMotionAlertFromMenu), keyEquivalent: "")
        motionAlertMenuItem.target = self
        menu.addItem(motionAlertMenuItem)
        menu.addItem(.separator())

        hdItem = NSMenuItem(title: "Quality: HD (1080p)", action: #selector(selectHD), keyEquivalent: "")
        hdItem.target = self
        menu.addItem(hdItem)

        sdItem = NSMenuItem(title: "Quality: SD", action: #selector(selectSD), keyEquivalent: "")
        sdItem.target = self
        menu.addItem(sdItem)

        let reconnectItem = NSMenuItem(title: "Reconnect Stream", action: #selector(reconnectStream), keyEquivalent: "r")
        reconnectItem.target = self
        menu.addItem(reconnectItem)
        menu.addItem(.separator())

        let accountItem = NSMenuItem(title: "Tuya Account…", action: #selector(openAccountModal), keyEquivalent: ",")
        accountItem.target = self
        menu.addItem(accountItem)

        startInMenuBarItem = NSMenuItem(title: "Start in Menu Bar Only", action: #selector(toggleStartInMenuBarOnly), keyEquivalent: "")
        startInMenuBarItem.target = self
        menu.addItem(startInMenuBarItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Babyline Monitor", action: #selector(quitApp), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateMenuBarUI()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let accountMenu = appMenu.addItem(withTitle: "Tuya Account…", action: #selector(openAccountModal), keyEquivalent: ",")
        accountMenu.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Babyline Monitor", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let closeToBar = appMenu.addItem(withTitle: "Close to Menu Bar", action: #selector(closeToMenuBar), keyEquivalent: "q")
        closeToBar.target = self
        let quit = appMenu.addItem(withTitle: "Quit Completely", action: #selector(quitApp), keyEquivalent: "q")
        quit.keyEquivalentModifierMask = [.command, .option]
        quit.target = self
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let winMenuItem = NSMenuItem()
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Close Window (Keep in Menu Bar)", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(.separator())
        let floatMenu = winMenu.addItem(withTitle: "Float on Top", action: #selector(toggleFloatOnTop), keyEquivalent: "t")
        floatMenu.target = self
        let miniMenu = winMenu.addItem(withTitle: "Mini Mode", action: #selector(toggleMiniMode), keyEquivalent: "M")
        miniMenu.target = self
        let muteMenu = winMenu.addItem(withTitle: "Mute / Unmute", action: #selector(toggleMute), keyEquivalent: "A")
        muteMenu.target = self
        let reconnectMenu = winMenu.addItem(withTitle: "Reconnect Stream", action: #selector(reconnectStream), keyEquivalent: "r")
        reconnectMenu.target = self
        winMenuItem.submenu = winMenu
        mainMenu.addItem(winMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - UI Synchronization

    private func syncCameraUI(reloadStream: Bool) {
        let cameras = manager.state.cameras
        let configured = !cameras.isEmpty

        cameraPopup.removeAllItems()
        for cam in cameras {
            cameraPopup.addItem(withTitle: cam.name)
        }
        if configured {
            cameraPopup.selectItem(at: min(activeCameraIndex, cameras.count - 1))
        }

        let name = activeCamera?.name ?? "Babyline 8.4"
        window.title = name
        titleField.stringValue = name

        emptyOverlay.isHidden = configured
        qualityControl.isEnabled = configured
        miniBtn.isEnabled = configured
        muteBtn.isEnabled = configured
        volumeMeterSlider.isEnabled = configured
        ptzBtn.isEnabled = configured
        snapshotBtn.isEnabled = configured
        fullscreenBtn.isEnabled = configured
        reconnectBtn.isEnabled = configured
        rtspBtn.isEnabled = configured

        updateBackgroundActivity()

        if reloadStream {
            if isInTaskbarMode {
                if let stream = activeStreamName {
                    backgroundMonitor.start(
                        rtspPort: manager.rtspPort,
                        streamName: stream,
                        playAudio: !muted,
                        volumePercent: volumeMeterSlider.volume,
                        detectMotion: motionAlertEnabled
                    )
                } else {
                    backgroundMonitor.stop()
                    setStatus(kind: "idle", text: "Sign in to Tuya Smart")
                }
            } else if playerLoaded {
                let src = activeStreamName ?? ""
                let escaped = src.replacingOccurrences(of: "'", with: "\\'")
                webView.evaluateJavaScript("window.playerApi?.loadStream('\(escaped)')", completionHandler: nil)
            } else {
                webView.load(URLRequest(url: manager.playerURL(streamName: activeStreamName)))
            }
        }
        updateControlsAppearance()
        updateMenuBarUI()
    }

    private func setStatus(kind: String, text: String) {
        statusKind = kind
        statusText = kind == "live" ? "\(text) · \(quality.uppercased())" : text

        let sub = NSMutableAttributedString()
        let baseFont = NSFont.systemFont(ofSize: 11, weight: .regular)
        let boldFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

        switch kind {
        case "live":
            let dotAttr: [NSAttributedString.Key: Any] = [
                .foregroundColor: NSColor.systemGreen,
                .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                .baselineOffset: 0.7
            ]
            sub.append(NSAttributedString(string: "● ", attributes: dotAttr))
            let suffix = statusText.hasPrefix("Live") ? String(statusText.dropFirst("Live".count)) : " · \(statusText)"
            sub.append(NSAttributedString(string: "Live", attributes: [.foregroundColor: NSColor.systemGreen, .font: boldFont]))
            sub.append(NSAttributedString(string: suffix, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: baseFont]))
        case "connecting":
            sub.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemOrange, .font: NSFont.systemFont(ofSize: 9), .baselineOffset: 0.7]))
            sub.append(NSAttributedString(string: statusText, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: baseFont]))
        case "error":
            sub.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 9), .baselineOffset: 0.7]))
            sub.append(NSAttributedString(string: statusText, attributes: [.foregroundColor: NSColor.systemRed, .font: baseFont]))
        default:
            sub.append(NSAttributedString(string: statusText, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: baseFont]))
        }

        subtitleField.attributedStringValue = sub
        updateMenuBarUI()
    }

    private func updateControlsAppearance() {
        qualityControl.selectedSegment = quality == "sd" ? 1 : 0

        floatBtn.image = NSImage(systemSymbolName: alwaysOnTop ? "pin.fill" : "pin", accessibilityDescription: "Float on Top")
        floatBtn.toolTip = alwaysOnTop ? "Unpin from Top (⌘T)" : "Float on Top (⌘T)"
        floatBtn.contentTintColor = alwaysOnTop ? .controlAccentColor : nil

        miniBtn.contentTintColor = miniMode ? .controlAccentColor : nil

        let muteSymbol = muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        muteBtn.image = NSImage(systemSymbolName: muteSymbol, accessibilityDescription: muted ? "Unmute" : "Mute")
        muteBtn.title = muted ? "Muted" : "Mute"
        muteBtn.contentTintColor = muted ? .systemRed : nil

        miniMuteBtn.image = NSImage(systemSymbolName: muteSymbol, accessibilityDescription: muted ? "Unmute" : "Mute")
        miniMuteBtn.contentTintColor = muted ? .systemRed : nil

        volumeMeterSlider.isMuted = muted
        volumeMeterSlider.isAlertEnabled = soundAlertEnabled
        volumeMeterSlider.alertThreshold = soundThreshold

        if anyAlertActive {
            alertsBtn.image = NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: "Alert active")
            alertsBtn.contentTintColor = .systemOrange
        } else if anyAlertEnabled {
            alertsBtn.image = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: "Alerts enabled")
            alertsBtn.contentTintColor = .controlAccentColor
        } else {
            alertsBtn.image = NSImage(systemSymbolName: "bell.slash", accessibilityDescription: "Alerts off")
            alertsBtn.contentTintColor = nil
        }

        var activeList: [String] = []
        if soundAlertEnabled { activeList.append("Sound") }
        if motionAlertEnabled { activeList.append("Movement") }
        alertsBtn.title = activeList.isEmpty ? "Alerts" : activeList.joined(separator: " + ")
        alertsBtn.toolTip = activeList.isEmpty
            ? "Configure Sound & Movement Alerts"
            : "Active: \(activeList.joined(separator: ", "))"
    }

    private func updateMenuBarUI() {
        let configured = !manager.state.cameras.isEmpty
        statusItem?.isVisible = true
        if let button = statusItem?.button {
            let disconnected = !configured || statusKind == "error"
            let symbol = disconnected ? "video.slash.fill" : "video.fill"
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Babyline Monitor") {
                let styled = img.withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) ?? img
                styled.isTemplate = true
                button.contentTintColor = nil
                button.image = styled
            }
            let muteSuffix = (muted && configured) ? " (Muted)" : ""
            button.toolTip = "\(activeCamera?.name ?? "Babyline 8.4") — \(statusText)\(muteSuffix)"
        }

        statusHeaderItem?.title = "\(activeCamera?.name ?? "Babyline 8.4") — \(statusText)"
        toggleWindowItem?.title = (window?.isVisible == true && !isInTaskbarMode) ? "Hide to Menu Bar" : "Show Monitor"
        startInMenuBarItem?.state = startInMenuBarOnly ? .on : .off
        floatOnTopItem?.state = alwaysOnTop ? .on : .off
        miniModeItem?.state = miniMode ? .on : .off
        muteItem?.title = muted ? "Unmute Audio" : "Mute Audio"
        muteItem?.isEnabled = configured
        soundAlertMenuItem?.state = soundAlertEnabled ? .on : .off
        motionAlertMenuItem?.state = motionAlertEnabled ? .on : .off
        hdItem?.state = quality == "hd" ? .on : .off
        sdItem?.state = quality == "sd" ? .on : .off
        hdItem?.isEnabled = configured
        sdItem?.isEnabled = configured
    }

    // MARK: - Window Delegate & Sizing

    func windowDidResize(_ notification: Notification) {
        saveNormalFrameIfAppropriate()
    }

    func windowDidMove(_ notification: Notification) {
        saveNormalFrameIfAppropriate()
    }

    private func saveNormalFrameIfAppropriate() {
        guard !miniMode, let window else { return }
        let f = window.frame
        if f.width >= normalMinSize.width && f.height >= normalMinSize.height {
            UserDefaults.standard.set(NSStringFromRect(f), forKey: "BabylineNormalFrame")
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isQuitting { return true }
        enterTaskbarMode()
        return false
    }

    func windowDidResignKey(_ notification: Notification) {
        stopPtzImmediately()
    }

    func popoverDidClose(_ notification: Notification) {
        if (notification.object as? NSPopover) === ptzPopover {
            stopPtzImmediately()
        }
    }

    private func enterTaskbarMode() {
        stopPtzImmediately()
        if alertsPopover?.isShown == true { alertsPopover.performClose(nil) }
        if ptzPopover?.isShown == true { ptzPopover.performClose(nil) }

        foregroundHandoffWork?.cancel()
        foregroundHandoffWork = nil
        backgroundHandoffWork?.cancel()
        backgroundHandoffWork = nil

        isInTaskbarMode = true
        window.orderOut(nil)

        // Defer policy switch to next runloop tick so closing/terminating events finish cleanly
        // without hiding or disturbing the Menu Bar status item.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isInTaskbarMode, !self.isQuitting else { return }
            if NSApp.activationPolicy() != .accessory {
                NSApp.setActivationPolicy(.accessory)
            }
            self.statusItem?.isVisible = true
            self.updateMenuBarUI()
        }

        if let stream = activeStreamName {
            // Start native Swift RTSP monitor silently first so go2rtc keeps Tuya WebRTC warm with zero echo
            backgroundMonitor.start(
                rtspPort: manager.rtspPort,
                streamName: stream,
                playAudio: false,
                volumePercent: volumeMeterSlider.volume,
                detectMotion: motionAlertEnabled
            )
            // Fallback handoff timer in case WebRTC was mid-reconnect
            let work = DispatchWorkItem { [weak self] in
                self?.completeBackgroundHandoff()
            }
            backgroundHandoffWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        } else {
            backgroundMonitor.stop()
        }

        updateMenuBarUI()
    }

    private func completeBackgroundHandoff() {
        guard isInTaskbarMode else { return }
        backgroundHandoffWork?.cancel()
        backgroundHandoffWork = nil
        if playerLoaded {
            webView.evaluateJavaScript("window.playerApi?.pauseForBackground()", completionHandler: nil)
        }
        backgroundMonitor.updateAudio(playAudio: !muted, volumePercent: volumeMeterSlider.volume)
    }

    private func showMainWindow() {
        let wasInTaskbar = isInTaskbarMode || !window.isVisible
        backgroundHandoffWork?.cancel()
        backgroundHandoffWork = nil
        foregroundHandoffWork?.cancel()
        foregroundHandoffWork = nil

        isInTaskbarMode = false
        // Mute native background audio immediately before resuming WebView so there is never an echo
        backgroundMonitor.updateAudio(playAudio: false, volumePercent: volumeMeterSlider.volume)

        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isInTaskbarMode else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.window.makeKeyAndOrderFront(nil)
        }

        if wasInTaskbar, let stream = activeStreamName {
            if playerLoaded {
                let escaped = stream.replacingOccurrences(of: "'", with: "\\'")
                webView.evaluateJavaScript("window.playerApi?.loadStream('\(escaped)')", completionHandler: nil)
                let vol = Int(volumeMeterSlider.volume.rounded())
                webView.evaluateJavaScript("window.playerApi?.setVolume(\(vol)); window.playerApi?.setMuted(\(muted ? "true" : "false"))", completionHandler: nil)
            } else {
                webView.load(URLRequest(url: manager.playerURL(streamName: stream)))
            }
            // Keep backgroundMonitor silently holding go2rtc producer briefly until WebView reports live
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.isInTaskbarMode else { return }
                self.backgroundMonitor.stop()
            }
            foregroundHandoffWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
        } else if !isInTaskbarMode {
            backgroundMonitor.stop()
        }

        updateMenuBarUI()
    }

    // MARK: - Actions

    @objc private func cameraSelectionChanged() {
        let idx = cameraPopup.indexOfSelectedItem
        guard idx >= 0 && idx < manager.state.cameras.count else { return }
        activeCameraIndex = idx
        stopPtzImmediately()
        ptzController.disconnect()
        syncCameraUI(reloadStream: true)
    }

    @objc private func qualitySegmentChanged() {
        let next = qualityControl.selectedSegment == 1 ? "sd" : "hd"
        guard next != quality else { return }
        quality = next
        saveAlertPreferences()
        syncCameraUI(reloadStream: true)
    }

    @objc private func selectHD() {
        guard quality != "hd" else { return }
        quality = "hd"
        saveAlertPreferences()
        syncCameraUI(reloadStream: true)
    }

    @objc private func selectSD() {
        guard quality != "sd" else { return }
        quality = "sd"
        saveAlertPreferences()
        syncCameraUI(reloadStream: true)
    }

    @objc private func toggleWindowVisibility() {
        if window.isVisible && !isInTaskbarMode {
            enterTaskbarMode()
        } else {
            showMainWindow()
        }
    }

    @objc private func toggleStartInMenuBarOnly() {
        startInMenuBarOnly.toggle()
        saveAlertPreferences()
        updateMenuBarUI()
    }

    private func applyAlwaysOnTop(_ enabled: Bool) {
        alwaysOnTop = enabled
        window.level = enabled ? .floating : .normal
        window.collectionBehavior = enabled ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
        updateControlsAppearance()
        updateMenuBarUI()
    }

    @objc private func toggleFloatOnTop() {
        applyAlwaysOnTop(!alwaysOnTop)
    }

    private func setMiniMode(_ enabled: Bool) {
        guard miniMode != enabled else { return }
        miniMode = enabled

        if enabled {
            if window.frame.width >= normalMinSize.width && window.frame.height >= normalMinSize.height {
                normalWindowFrame = window.frame
                UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: "BabylineNormalFrame")
            }
            // Detach bottom bar completely so its horizontal Auto Layout constraints cannot clamp Mini width
            NSLayoutConstraint.deactivate(normalLayoutConstraints)
            bottomBar.removeFromSuperview()
            bottomDivider.removeFromSuperview()
            NSLayoutConstraint.activate(miniLayoutConstraints)

            window.toolbar?.isVisible = false
            titleAccessory.view.isHidden = true
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            miniHud.isHidden = false
            miniHud.alphaValue = 0

            window.minSize = miniMinSize
            window.contentAspectRatio = NSSize(width: 16, height: 9)
            let targetSize = defaultMiniSize
            if let screen = window.screen ?? NSScreen.main {
                let vf = screen.visibleFrame
                let origin = NSPoint(x: vf.maxX - targetSize.width - 18, y: vf.maxY - targetSize.height - 18)
                window.setFrame(NSRect(origin: origin, size: targetSize), display: true, animate: true)
            } else {
                window.setContentSize(targetSize)
            }
            applyAlwaysOnTop(true)
        } else {
            window.resizeIncrements = NSSize(width: 1, height: 1)
            window.minSize = normalMinSize
            window.styleMask.remove(.fullSizeContentView)
            window.titlebarAppearsTransparent = false
            window.titleVisibility = .hidden
            titleAccessory.view.isHidden = false
            window.toolbar?.isVisible = true

            NSLayoutConstraint.deactivate(miniLayoutConstraints)
            rootView.addSubview(bottomDivider)
            rootView.addSubview(bottomBar)
            NSLayoutConstraint.activate(normalLayoutConstraints)
            miniHud.isHidden = true

            let target: NSRect
            if let prev = normalWindowFrame, prev.width >= normalMinSize.width && prev.height >= normalMinSize.height {
                target = prev
            } else {
                let vf = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
                target = NSRect(
                    x: vf.midX - defaultNormalSize.width / 2,
                    y: vf.midY - defaultNormalSize.height / 2,
                    width: defaultNormalSize.width,
                    height: defaultNormalSize.height
                )
            }
            window.setFrame(target, display: true, animate: true)
        }

        webView.evaluateJavaScript("window.playerApi?.setMini(\(enabled ? "true" : "false"))", completionHandler: nil)
        updateControlsAppearance()
        updateMenuBarUI()
    }

    @objc private func toggleMiniMode() {
        showMainWindow()
        setMiniMode(!miniMode)
    }

    @objc private func exitMiniMode() {
        setMiniMode(false)
    }

    @objc private func toggleMute() {
        muted.toggle()
        if isInTaskbarMode {
            backgroundMonitor.updateAudio(playAudio: !muted, volumePercent: volumeMeterSlider.volume)
        } else {
            webView.evaluateJavaScript("window.playerApi?.setMuted(\(muted ? "true" : "false"))", completionHandler: nil)
        }
        updateControlsAppearance()
        updateMenuBarUI()
    }

    private func applyVolumeChange(_ val: Int) {
        muted = (val == 0)
        if isInTaskbarMode {
            backgroundMonitor.updateAudio(playAudio: !muted, volumePercent: Double(val))
        } else {
            webView.evaluateJavaScript("window.playerApi?.setVolume(\(val))", completionHandler: nil)
        }
        updateControlsAppearance()
        updateMenuBarUI()
    }

    private func loadSavedAlertPreferences() {
        let d = UserDefaults.standard
        soundAlertEnabled = d.bool(forKey: "AlertSoundEnabled")
        motionAlertEnabled = d.bool(forKey: "AlertMotionEnabled")
        if d.object(forKey: "AlertSoundThreshold") != nil {
            soundThreshold = d.double(forKey: "AlertSoundThreshold")
        }
        if d.object(forKey: "AlertMotionThreshold") != nil {
            motionThreshold = d.double(forKey: "AlertMotionThreshold")
        }
        if d.object(forKey: "AlertChimeEnabled") != nil {
            alertChimeEnabled = d.bool(forKey: "AlertChimeEnabled")
        }
        ptzInvertControls = d.bool(forKey: "PTZInvertControls")
        startInMenuBarOnly = d.bool(forKey: "StartInMenuBarOnly")
        if let savedQuality = d.string(forKey: "StreamQuality"), savedQuality == "sd" || savedQuality == "hd" {
            quality = savedQuality
        }
    }

    private func saveAlertPreferences() {
        let d = UserDefaults.standard
        d.set(soundAlertEnabled, forKey: "AlertSoundEnabled")
        d.set(motionAlertEnabled, forKey: "AlertMotionEnabled")
        d.set(soundThreshold, forKey: "AlertSoundThreshold")
        d.set(motionThreshold, forKey: "AlertMotionThreshold")
        d.set(alertChimeEnabled, forKey: "AlertChimeEnabled")
        d.set(ptzInvertControls, forKey: "PTZInvertControls")
        d.set(startInMenuBarOnly, forKey: "StartInMenuBarOnly")
        d.set(quality, forKey: "StreamQuality")
    }

    @objc private func toggleAlertsPopover() {
        if alertsPopover.isShown {
            alertsPopover.performClose(nil)
        } else {
            if ptzPopover.isShown { ptzPopover.performClose(nil) }
            alertsPopover.show(relativeTo: alertsBtn.bounds, of: alertsBtn, preferredEdge: .maxY)
        }
    }

    @objc private func togglePtzPopover() {
        if ptzPopover.isShown {
            ptzPopover.performClose(nil)
        } else {
            if alertsPopover.isShown { alertsPopover.performClose(nil) }
            ptzPopover.show(relativeTo: ptzBtn.bounds, of: ptzBtn, preferredEdge: .maxY)
            ptzController.prepare(credentials: activeCameraCredentials)
        }
    }

    @objc private func ptzInvertSwitchChanged() {
        ptzInvertControls = (ptzInvertSwitch.state == .on)
        saveAlertPreferences()
    }

    private var activeCameraCredentials: TuyaStreamCredentials? {
        guard let cam = activeCamera else { return nil }
        return manager.credentials(for: cam.deviceId)
    }

    private func beginPtzMove(_ direction: PTZDirection) {
        guard let creds = activeCameraCredentials else {
            handlePtzStatusChange(.error("Sign in to Tuya Smart first"))
            return
        }
        ptzDelayedStopWork?.cancel()
        ptzDelayedStopWork = nil
        ptzPressStartedAt = Date()
        ptzMotionSuppressUntil = .distantFuture
        for (dir, btn) in ptzDirButtons {
            btn.isPressed = (dir == direction)
        }
        ptzController.startMove(direction, inverted: ptzInvertControls, credentials: creds)
    }

    private func endPtzMove() {
        for btn in ptzDirButtons.values {
            btn.isPressed = false
        }
        let elapsed = ptzPressStartedAt.map { Date().timeIntervalSince($0) } ?? 1.0
        ptzPressStartedAt = nil
        let minStepDuration: TimeInterval = 0.22
        let creds = activeCameraCredentials

        if elapsed < minStepDuration {
            ptzDelayedStopWork?.cancel()
            let remaining = minStepDuration - elapsed
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.ptzDelayedStopWork = nil
                self.ptzMotionSuppressUntil = Date().addingTimeInterval(2.0)
                self.ptzController.stopMove(credentials: creds)
            }
            ptzDelayedStopWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
        } else {
            ptzMotionSuppressUntil = Date().addingTimeInterval(2.0)
            ptzController.stopMove(credentials: creds)
        }
    }

    private func stopPtzImmediately() {
        ptzDelayedStopWork?.cancel()
        ptzDelayedStopWork = nil
        ptzPressStartedAt = nil
        activeArrowKeyCode = nil
        for btn in ptzDirButtons.values {
            btn.isPressed = false
        }
        if ptzMotionSuppressUntil == .distantFuture {
            ptzMotionSuppressUntil = Date().addingTimeInterval(2.0)
        }
        ptzController.stopMove(credentials: activeCameraCredentials)
    }

    private func handlePtzStatusChange(_ status: PTZStatus) {
        ptzStatus = status
        let attr = NSMutableAttributedString()
        let font = NSFont.systemFont(ofSize: 11, weight: .regular)
        let dotFont = NSFont.systemFont(ofSize: 8.5, weight: .bold)

        switch status {
        case .ready:
            attr.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemGreen, .font: dotFont, .baselineOffset: 0.6]))
            attr.append(NSAttributedString(string: status.summaryText, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: font]))
            ptzBtn?.contentTintColor = nil
        case .moving:
            attr.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.controlAccentColor, .font: dotFont, .baselineOffset: 0.6]))
            attr.append(NSAttributedString(string: status.summaryText, attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 11, weight: .medium)]))
            ptzBtn?.contentTintColor = .controlAccentColor
        case .connecting:
            attr.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemOrange, .font: dotFont, .baselineOffset: 0.6]))
            attr.append(NSAttributedString(string: status.summaryText, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: font]))
            ptzBtn?.contentTintColor = nil
        case .error:
            attr.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemRed, .font: dotFont, .baselineOffset: 0.6]))
            attr.append(NSAttributedString(string: status.summaryText, attributes: [.foregroundColor: NSColor.systemRed, .font: font]))
            ptzBtn?.contentTintColor = nil
        case .idle:
            attr.append(NSAttributedString(string: status.summaryText, attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: font]))
            ptzBtn?.contentTintColor = nil
        }
        ptzStatusLabel?.attributedStringValue = attr
    }

    private func directionForArrowKeyCode(_ keyCode: UInt16) -> PTZDirection? {
        switch keyCode {
        case 126: return .up
        case 125: return .down
        case 123: return .left
        case 124: return .right
        default: return nil
        }
    }

    private func installArrowKeyMonitor() {
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            guard let dir = self.directionForArrowKeyCode(event.keyCode) else { return event }

            // Only intercept arrows when no modifiers are pressed and our main window/popover is active
            let forbiddenMods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard forbiddenMods.isEmpty else { return event }
            guard !self.manager.state.cameras.isEmpty else { return event }
            guard self.window.attachedSheet == nil else { return event }
            guard self.window.isKeyWindow || self.ptzPopover.isShown else { return event }
            if self.window.firstResponder is NSTextView { return event }

            if event.type == .keyDown {
                if event.isARepeat { return nil }
                if self.activeArrowKeyCode != event.keyCode {
                    self.activeArrowKeyCode = event.keyCode
                    self.beginPtzMove(dir)
                }
                return nil
            } else if event.type == .keyUp {
                if self.activeArrowKeyCode == event.keyCode {
                    self.activeArrowKeyCode = nil
                    self.endPtzMove()
                    return nil
                }
            }
            return event
        }
    }

    private func setSoundAlertEnabled(_ enabled: Bool) {
        soundAlertEnabled = enabled
        soundAlertSwitch?.state = enabled ? .on : .off
        soundMeterSlider?.isAlertEnabled = enabled
        if enabled {
            requestNotificationPermission()
            webView.evaluateJavaScript("window.playerApi?.resumeAudio()", completionHandler: nil)
        } else {
            loudSince = nil
            soundHoldUntil = .distantPast
            soundAlertActive = false
            refreshAlertBanner()
        }
        saveAlertPreferences()
        updateControlsAppearance()
        updateMenuBarUI()
    }

    private func setMotionAlertEnabled(_ enabled: Bool) {
        motionAlertEnabled = enabled
        motionAlertSwitch?.state = enabled ? .on : .off
        motionMeterSlider?.isAlertEnabled = enabled
        backgroundMonitor.updateMotionDetection(enabled: enabled)
        if enabled {
            requestNotificationPermission()
        } else {
            motionHotFrames = 0
            motionHoldUntil = .distantPast
            motionAlertActive = false
            refreshAlertBanner()
        }
        saveAlertPreferences()
        updateControlsAppearance()
        updateMenuBarUI()
    }

    @objc private func soundAlertSwitchChanged() {
        setSoundAlertEnabled(soundAlertSwitch.state == .on)
    }

    @objc private func motionAlertSwitchChanged() {
        setMotionAlertEnabled(motionAlertSwitch.state == .on)
    }

    @objc private func toggleSoundAlertFromMenu() {
        setSoundAlertEnabled(!soundAlertEnabled)
    }

    @objc private func toggleMotionAlertFromMenu() {
        setMotionAlertEnabled(!motionAlertEnabled)
    }

    @objc private func chimeSwitchChanged() {
        alertChimeEnabled = (chimeSwitch.state == .on)
        saveAlertPreferences()
    }

    @objc private func takeSnapshot() {
        webView.evaluateJavaScript("window.playerApi?.takeSnapshot()", completionHandler: nil)
    }

    @objc private func toggleWindowFullscreen() {
        if miniMode { setMiniMode(false) }
        window.toggleFullScreen(nil)
    }

    @objc private func reconnectStream() {
        if isInTaskbarMode {
            if let stream = activeStreamName {
                backgroundMonitor.start(
                    rtspPort: manager.rtspPort,
                    streamName: stream,
                    playAudio: !muted,
                    volumePercent: volumeMeterSlider.volume,
                    detectMotion: motionAlertEnabled
                )
            }
        } else {
            webView.evaluateJavaScript("window.playerApi?.reconnect()", completionHandler: nil)
        }
    }

    @objc private func copyRtspURL() {
        let url = activeRtspURL
        guard !url.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)

        rtspBtn.title = "Copied"
        rtspBtn.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            self?.rtspBtn.title = "RTSP"
            self?.rtspBtn.image = NSImage(systemSymbolName: "link", accessibilityDescription: "Copy RTSP URL")
        }
    }

    @objc private func openAccountModal() {
        showMainWindow()
        if miniMode { setMiniMode(false) }
        connectSheet?.present(on: window)
    }

    @objc private func closeToMenuBar() {
        enterTaskbarMode()
    }

    @objc private func quitApp() {
        isQuitting = true
        NSApp.terminate(nil)
    }

    // MARK: - Sound & Movement Alert Evaluation

    private func handleAudioLevel(_ level: Double) {
        volumeMeterSlider?.liveLevel = level
        soundMeterSlider?.liveLevel = level
        guard soundAlertEnabled else { return }

        let now = Date()
        if level >= soundThreshold {
            if loudSince == nil { loudSince = now }
            if let since = loudSince, now.timeIntervalSince(since) >= 0.6 {
                soundHoldUntil = now.addingTimeInterval(3.5)
                if !soundAlertActive {
                    soundAlertActive = true
                    refreshAlertBanner()
                }
                if now.timeIntervalSince(lastSoundNotificationAt) >= 15 {
                    lastSoundNotificationAt = now
                    fireAlertFeedback(body: "Sound detected in nursery")
                }
            }
        } else {
            loudSince = nil
            if soundAlertActive && now >= soundHoldUntil {
                soundAlertActive = false
                refreshAlertBanner()
            }
        }
    }

    private func handleMotionLevel(_ level: Double) {
        motionMeterSlider?.liveLevel = level
        guard motionAlertEnabled else { return }

        let now = Date()
        if now < ptzMotionSuppressUntil {
            motionHotFrames = 0
            return
        }
        if level >= motionThreshold {
            motionHotFrames += 1
            // Require 2 consecutive samples above threshold (~0.5s visible, ~1-2s when hidden)
            if motionHotFrames >= 2 {
                motionHoldUntil = now.addingTimeInterval(3.5)
                if !motionAlertActive {
                    motionAlertActive = true
                    refreshAlertBanner()
                }
                if now.timeIntervalSince(lastMotionNotificationAt) >= 15 {
                    lastMotionNotificationAt = now
                    fireAlertFeedback(body: "Movement detected in nursery")
                }
            }
        } else {
            motionHotFrames = 0
            if motionAlertActive && now >= motionHoldUntil {
                motionAlertActive = false
                refreshAlertBanner()
            }
        }
    }

    private func fireAlertFeedback(body: String) {
        if alertChimeEnabled {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        if !isInTaskbarMode {
            NSApp.requestUserAttention(.informationalRequest)
        }
        postNotification(title: activeCamera?.name ?? "Babyline 8.4", body: body)
    }

    private func refreshAlertBanner() {
        let active = anyAlertActive
        if soundAlertActive && motionAlertActive {
            alertPillLabel.stringValue = "Sound & movement detected"
        } else if motionAlertActive {
            alertPillLabel.stringValue = "Movement detected in nursery"
        } else if soundAlertActive {
            alertPillLabel.stringValue = "Sound detected in nursery"
        }
        alertPill.isHidden = !active
        stageContainer.layer?.borderWidth = active ? 3 : 0
        stageContainer.layer?.borderColor = active ? NSColor.systemOrange.cgColor : nil
        updateControlsAppearance()
        updateMenuBarUI()
    }

    // MARK: - WebKit Message Bridge

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "nativeApp",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        switch type {
        case "playerReady":
            playerLoaded = true
            let vol = Int(volumeMeterSlider.volume.rounded())
            webView.evaluateJavaScript("window.playerApi?.setVolume(\(vol)); window.playerApi?.setMuted(\(muted ? "true" : "false"))", completionHandler: nil)

        case "status":
            guard !isInTaskbarMode else { return }
            let kind = (body["kind"] as? String) ?? "idle"
            let text = (body["text"] as? String) ?? ""
            setStatus(kind: kind, text: text)
            if kind == "live" && backgroundMonitor.isRunning {
                foregroundHandoffWork?.cancel()
                foregroundHandoffWork = nil
                backgroundMonitor.stop()
            }

        case "audioState":
            guard !isInTaskbarMode else { return }
            if let m = body["muted"] as? Bool { muted = m }
            if let v = body["volume"] as? Int { volumeMeterSlider.volume = Double(v) }
            updateControlsAppearance()
            updateMenuBarUI()

        case "audioLevel":
            guard !isInTaskbarMode else { return }
            if let lvl = body["level"] as? Double {
                handleAudioLevel(lvl)
            } else if let lvlInt = body["level"] as? Int {
                handleAudioLevel(Double(lvlInt))
            }

        case "motionLevel":
            guard !isInTaskbarMode else { return }
            if let lvl = body["level"] as? Double {
                handleMotionLevel(lvl)
            } else if let lvlInt = body["level"] as? Int {
                handleMotionLevel(Double(lvlInt))
            }

        case "startWindowDrag":
            if let event = NSApp.currentEvent {
                window.performDrag(with: event)
            }

        case "log":
            let lvl = (body["level"] as? String) ?? "info"
            let txt = (body["text"] as? String) ?? ""
            NSLog("[Player/%@] %@", lvl, txt)

        case "snapshot":
            if let filename = body["filename"] as? String, let dataUrl = body["dataUrl"] as? String {
                saveSnapshot(filename: filename, dataUrl: dataUrl)
            }

        default:
            break
        }
    }

    private func saveSnapshot(filename: String, dataUrl: String) {
        guard let comma = dataUrl.firstIndex(of: ",") else { return }
        let b64 = String(dataUrl[dataUrl.index(after: comma)...])
        guard let data = Data(base64Encoded: b64) else { return }
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let safeName = (filename as NSString).lastPathComponent
        let dest = desktop.appendingPathComponent(safeName)
        do {
            try data.write(to: dest)
            snapshotBtn.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Saved")
            snapshotBtn.contentTintColor = .systemGreen
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.snapshotBtn.image = NSImage(systemSymbolName: "camera", accessibilityDescription: "Save Snapshot")
                self?.snapshotBtn.contentTintColor = nil
            }
            postNotification(title: "Snapshot Saved", body: "Saved to Desktop/\(safeName)")
        } catch {
            NSLog("Snapshot save error: %@", error.localizedDescription)
        }
    }

    // MARK: - Notifications & WKUIDelegate

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func postNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            self.showMainWindow()
        }
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.grant)
    }
}

@main
enum BabylineMonitorMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
