import AppKit
import ApplicationServices

// MARK: - Keyboard locker

private final class KeyboardLocker {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    var isRunning: Bool { eventTap != nil }

    func start() -> Bool {
        guard eventTap == nil else { return true }

        // Intercept regular keyboard events plus NX_SYSDEFINED (14) for media/brightness/volume keys.
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << 14)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.tapCallback,
            userInfo: refcon
        ) else {
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        eventTap = nil
        runLoopSource = nil
    }

    deinit {
        stop()
    }

    private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let userInfo {
                let locker = Unmanaged<KeyboardLocker>.fromOpaque(userInfo).takeUnretainedValue()
                if let tap = locker.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        // NX_SYSDEFINED (rawValue 14): only drop auxiliary keyboard/media control events (subtype 8).
        if type.rawValue == 14 {
            if let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        // Drop keyDown, keyUp, and flagsChanged.
        return nil
    }
}

// MARK: - Exit button

private final class ExitPillButton: NSView {
    var onClick: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?

    private(set) var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "退出清洁模式")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 24
        layer?.borderWidth = 1
        updateAppearance(animated: false)

        if let symbol = NSImage(systemSymbolName: "xmark", accessibilityDescription: "退出清洁模式") {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            iconView.image = symbol.withSymbolConfiguration(config)
            iconView.contentTintColor = NSColor(white: 1.0, alpha: 0.92)
        }
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 15, weight: .medium)
        titleLabel.textColor = NSColor(white: 1.0, alpha: 0.94)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [iconView, titleLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 48),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
        updateAppearance(animated: true)
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        NSCursor.arrow.set()
        updateAppearance(animated: true)
        onHoverChange?(false)
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance(animated: false)
    }

    override func mouseDragged(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if isPressed != inside {
            isPressed = inside
            updateAppearance(animated: false)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateAppearance(animated: true)
        if inside {
            onClick?()
        }
    }

    private func updateAppearance(animated: Bool) {
        let bg: NSColor
        let border: NSColor
        if isPressed {
            bg = NSColor(white: 0.10, alpha: 0.96)
            border = NSColor(white: 1.0, alpha: 0.30)
        } else if isHovered {
            bg = NSColor(white: 0.22, alpha: 0.96)
            border = NSColor(white: 1.0, alpha: 0.38)
        } else {
            bg = NSColor(white: 0.14, alpha: 0.92)
            border = NSColor(white: 1.0, alpha: 0.22)
        }

        let apply = {
            self.layer?.backgroundColor = bg.cgColor
            self.layer?.borderColor = border.cgColor
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                apply()
            }
        } else {
            apply()
        }
    }
}

// MARK: - Overlay window & view

private final class CleanOverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        backgroundColor = .black
        isOpaque = true
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

private final class CleanOverlayView: NSView {
    var onPointerActivity: ((CleanOverlayView, Bool) -> Void)?
    var onExitRequested: (() -> Void)?
    var onButtonHoverChange: ((Bool) -> Void)?

    private let hudStack = NSStackView()
    private let exitButton = ExitPillButton()
    private let statusLabel = NSTextField(labelWithString: "键盘输入已锁定")
    private var trackingArea: NSTrackingArea?
    private var isHUDVisible = false

    var isHoveringExitButton: Bool { exitButton.isHovered }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        exitButton.translatesAutoresizingMaskIntoConstraints = false
        exitButton.onClick = { [weak self] in self?.onExitRequested?() }
        exitButton.onHoverChange = { [weak self] hovering in self?.onButtonHoverChange?(hovering) }

        statusLabel.font = .systemFont(ofSize: 12, weight: .regular)
        statusLabel.textColor = NSColor(white: 1.0, alpha: 0.42)
        statusLabel.alignment = .center

        hudStack.orientation = .vertical
        hudStack.alignment = .centerX
        hudStack.spacing = 12
        hudStack.addArrangedSubview(exitButton)
        hudStack.addArrangedSubview(statusLabel)
        hudStack.translatesAutoresizingMaskIntoConstraints = false
        hudStack.alphaValue = 0
        hudStack.isHidden = true
        addSubview(hudStack)

        NSLayoutConstraint.activate([
            hudStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            hudStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerActivity?(self, false)
    }

    override func mouseDown(with event: NSEvent) {
        onPointerActivity?(self, true)
    }

    override func rightMouseDown(with event: NSEvent) {
        onPointerActivity?(self, true)
    }

    func setHUDVisible(_ visible: Bool, animated: Bool) {
        guard isHUDVisible != visible else { return }
        isHUDVisible = visible

        if visible {
            hudStack.isHidden = false
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    self.hudStack.animator().alphaValue = 1
                }
            } else {
                hudStack.alphaValue = 1
            }
        } else {
            if animated {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.32
                    self.hudStack.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    guard let self, !self.isHUDVisible else { return }
                    self.hudStack.isHidden = true
                })
            } else {
                hudStack.alphaValue = 0
                hudStack.isHidden = true
            }
        }
    }
}

// MARK: - Clean Mode controller

final class CleanModeController {
    private let keyboardLocker = KeyboardLocker()
    private var windows: [CleanOverlayWindow] = []
    private var views: [CleanOverlayView] = []
    private var hideTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var previousApp: NSRunningApplication?

    private var launchMouseLocation: NSPoint = .zero
    private var hasMovedSinceLaunch = false
    private var cursorHidden = false

    private(set) var isActive = false

    func enter() {
        guard !isActive else { return }

        // Check Accessibility permission first (required for active CGEventTap).
        guard AXIsProcessTrusted() else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
            showPermissionAlert(alreadyTrusted: false)
            return
        }

        // Install the keyboard event tap before dimming the screen so input is guaranteed locked.
        guard keyboardLocker.start() else {
            showPermissionAlert(alreadyTrusted: true)
            return
        }

        isActive = true
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        } else {
            previousApp = nil
        }

        launchMouseLocation = NSEvent.mouseLocation
        hasMovedSinceLaunch = false

        buildOverlays(animated: true)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isActive else { return }
            self.buildOverlays(animated: false)
        }

        // Hide the cursor shortly after entering if the user doesn't move the pointer.
        scheduleAutoHide(delay: 1.0)
    }

    func exit(animated: Bool = true) {
        guard isActive else { return }
        isActive = false

        keyboardLocker.stop()
        hideTimer?.invalidate()
        hideTimer = nil

        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }

        setCursorHidden(false)
        NSCursor.arrow.set()

        let closingWindows = windows
        windows = []
        views = []

        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                for window in closingWindows {
                    window.animator().alphaValue = 0
                }
            }, completionHandler: {
                for window in closingWindows {
                    window.orderOut(nil)
                }
            })
        } else {
            for window in closingWindows {
                window.orderOut(nil)
            }
        }

        if let prev = previousApp, !prev.isTerminated {
            prev.activate(options: [])
        }
        previousApp = nil
    }

    private func buildOverlays(animated: Bool) {
        for window in windows {
            window.orderOut(nil)
        }
        windows = []
        views = []

        let mouseLocation = NSEvent.mouseLocation
        var keyWindow: CleanOverlayWindow?

        for screen in NSScreen.screens {
            let window = CleanOverlayWindow(screen: screen)
            let view = CleanOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.autoresizingMask = [.width, .height]
            view.onPointerActivity = { [weak self] activeView, force in
                self?.handlePointerActivity(in: activeView, force: force)
            }
            view.onExitRequested = { [weak self] in
                self?.exit()
            }
            view.onButtonHoverChange = { [weak self] hovering in
                self?.handleButtonHoverChange(hovering)
            }
            window.contentView = view

            if animated {
                window.alphaValue = 0
            }

            windows.append(window)
            views.append(view)

            if screen.frame.contains(mouseLocation) {
                keyWindow = window
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        for window in windows {
            if window === keyWindow {
                window.makeKeyAndOrderFront(nil)
            } else {
                window.orderFrontRegardless()
            }
        }
        if keyWindow == nil {
            windows.first?.makeKeyAndOrderFront(nil)
        }

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                for window in self.windows {
                    window.animator().alphaValue = 1
                }
            }
        }
    }

    private func handlePointerActivity(in activeView: CleanOverlayView, force: Bool) {
        guard isActive else { return }

        if !hasMovedSinceLaunch {
            if !force {
                let current = NSEvent.mouseLocation
                let distance = hypot(current.x - launchMouseLocation.x, current.y - launchMouseLocation.y)
                if distance < 8 {
                    return
                }
            }
            hasMovedSinceLaunch = true
        }

        setCursorHidden(false)
        for view in views {
            view.setHUDVisible(view === activeView, animated: true)
        }

        if !views.contains(where: { $0.isHoveringExitButton }) {
            scheduleAutoHide(delay: 2.5)
        } else {
            hideTimer?.invalidate()
            hideTimer = nil
        }
    }

    private func handleButtonHoverChange(_ hovering: Bool) {
        guard isActive else { return }
        if hovering {
            hideTimer?.invalidate()
            hideTimer = nil
            setCursorHidden(false)
        } else {
            scheduleAutoHide(delay: 2.5)
        }
    }

    private func scheduleAutoHide(delay: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, self.isActive else { return }
            if self.views.contains(where: { $0.isHoveringExitButton }) { return }
            for view in self.views {
                view.setHUDVisible(false, animated: true)
            }
            self.setCursorHidden(true)
        }
    }

    private func setCursorHidden(_ hidden: Bool) {
        guard cursorHidden != hidden else { return }
        cursorHidden = hidden
        if hidden {
            NSCursor.hide()
        } else {
            NSCursor.unhide()
        }
    }

    private func showPermissionAlert(alreadyTrusted: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "需要“辅助功能”权限"
        if alreadyTrusted {
            alert.informativeText = "无法锁定键盘输入。请前往“系统设置 → 隐私与安全性 → 辅助功能”，将 InputPrimary 关闭后重新开启（或移除后重新添加），再重新进入清洁模式。"
        } else {
            alert.informativeText = "清洁模式需要“辅助功能”权限以锁定键盘输入。请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 InputPrimary，完成后重新点击“清洁模式”。"
        }
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")

        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
