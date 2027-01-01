import AppKit
import PetNotiCore
import SwiftUI

/// Borderless, transparent, non-activating floating NSPanel that stays above all normal macOS windows
/// without stealing typing focus from the active editor/browser/chat app.
final class NonActivatingPetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }
}

/// Translucent green magnetic snap guide overlay shown only while dragging the pet.
/// Reuses existing NSHostingViews and only updates when screen or highlighted zone changes (zero per-pixel allocation).
@MainActor
final class SnapGuideOverlayController {
    private var panels: [PerchAnchor: NSPanel] = [:]
    private var hosts: [PerchAnchor: NSHostingView<SnapGuideView>] = [:]
    private var lastScreenFrame: NSRect = .zero
    private var lastHighlighted: PerchAnchor? = nil
    private var isVisible = false

    func showGuides(on screen: NSScreen, highlighted: PerchAnchor?) {
        if isVisible && screen.frame == lastScreenFrame && highlighted == lastHighlighted {
            return
        }
        lastScreenFrame = screen.frame
        lastHighlighted = highlighted
        isVisible = true

        let vf = screen.visibleFrame
        let full = screen.frame
        let specs: [(PerchAnchor, NSRect, String)] = [
            (.notch, NSRect(x: full.midX - 110, y: vf.maxY - 62, width: 220, height: 54), "松手吸附 · 刘海栖息"),
            (.right, NSRect(x: vf.maxX - 78, y: vf.midY - 105, width: 68, height: 210), "右边\n值守"),
            (.left,  NSRect(x: vf.minX + 10, y: vf.midY - 105, width: 68, height: 210), "左边\n值守")
        ]

        for (anchor, rect, title) in specs {
            let isHot = highlighted == anchor
            if let panel = panels[anchor], let host = hosts[anchor] {
                if panel.frame != rect {
                    panel.setFrame(rect, display: false)
                }
                host.rootView = SnapGuideView(title: title, isHot: isHot)
                panel.orderFrontRegardless()
            } else {
                let p = NonActivatingPetPanel(contentRect: rect)
                p.ignoresMouseEvents = true
                p.level = .statusBar
                let host = NSHostingView(rootView: SnapGuideView(title: title, isHot: isHot))
                p.contentView = host
                panels[anchor] = p
                hosts[anchor] = host
                p.orderFrontRegardless()
            }
        }
    }

    func hideAll() {
        isVisible = false
        lastHighlighted = nil
        for (_, p) in panels {
            p.orderOut(nil)
        }
    }
}

private struct SnapGuideView: View {
    let title: String
    let isHot: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 15, style: .continuous)
            .fill(Color(hex: "#2b7a58").opacity(isHot ? 0.28 : 0.11))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(
                        Color(hex: "#2b7a58").opacity(isHot ? 0.95 : 0.55),
                        style: StrokeStyle(lineWidth: 2, dash: isHot ? [] : [6, 4])
                    )
            )
            .overlay(
                Text(title)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Color(hex: "#1c5e42"))
                    .multilineTextAlignment(.center)
                    .padding(6)
            )
    }
}

/// Manages TWO decoupled transparent non-activating NSPanels:
/// 1) `petPanel`: holds ONLY the pet + unread badge — stays 100% motionless when menus/bubbles open or close!
/// 2) `surfacePanel`: holds Quick Popover / Notification Bubble / Quiet Whisper — auto-flips above/below/beside
///    the pet depending on available screen space so the pet NEVER jumps when clicked anywhere on screen.
@MainActor
final class FloatingPetWindowController {
    private let state: AppState
    private let petPanel: NonActivatingPetPanel
    private let petHostingView: NSHostingView<FloatingPetView>
    private let surfacePanel: NonActivatingPetPanel
    private let surfaceHostingView: NSHostingView<FloatingSurfaceView>
    private let snapGuides = SnapGuideOverlayController()
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localMouseUpMonitor: Any?
    private var globalMouseUpMonitor: Any?
    private var screenChangeObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var preferredScreenFrame: NSRect?
    private var isDragging = false
    private var dragStartOffset: CGPoint = .zero
    private var isSurfaceVisible = false

    init(state: AppState) {
        self.state = state
        self.petPanel = NonActivatingPetPanel(contentRect: NSRect(x: 400, y: 400, width: 146, height: 140))
        self.surfacePanel = NonActivatingPetPanel(contentRect: NSRect(x: 400, y: 400, width: 320, height: 200))

        self.petHostingView = NSHostingView(
            rootView: FloatingPetView(state: state, onDragChanged: { _ in }, onDragEnded: { _ in })
        )
        self.surfaceHostingView = NSHostingView(rootView: FloatingSurfaceView(state: state))

        self.petHostingView.rootView = FloatingPetView(
            state: state,
            onDragChanged: { [weak self] mousePoint in self?.handleDragChanged(mousePoint) },
            onDragEnded: { [weak self] mousePoint in self?.handleDragEnded(mousePoint) }
        )
        self.petPanel.contentView = petHostingView
        self.surfacePanel.contentView = surfaceHostingView

        setupOutsideClickMonitor()
        setupDragSafetyMonitors()
        setupScreenChangeObserver()
        updateWindowBehavior()
        repositionPanel(animated: false)
        petPanel.orderFrontRegardless()
    }

    func teardown() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localClickMonitor {
            NSEvent.removeMonitor(monitor)
            localClickMonitor = nil
        }
        if let monitor = localMouseUpMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseUpMonitor = nil
        }
        if let monitor = globalMouseUpMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseUpMonitor = nil
        }
        if let obs = screenChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            screenChangeObserver = nil
        }
        if let obs = resignActiveObserver {
            NotificationCenter.default.removeObserver(obs)
            resignActiveObserver = nil
        }
        if let obs = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            sleepObserver = nil
        }
        isDragging = false
        isSurfaceVisible = false
        state.isHoveringBubble = false
        surfacePanel.orderOut(nil)
        snapGuides.hideAll()
    }

    private func setupDragSafetyMonitors() {
        localMouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.isDragging else { return }
                self.handleDragEnded(NSEvent.mouseLocation)
            }
            return event
        }
        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isDragging else { return }
                self.handleDragEnded(NSEvent.mouseLocation)
            }
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isDragging else { return }
                self.cancelInterruptedDrag()
            }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isDragging else { return }
                self.cancelInterruptedDrag()
            }
        }
    }

    private func cancelInterruptedDrag() {
        isDragging = false
        snapGuides.hideAll()
        repositionPanel(animated: true)
    }

    private func setupScreenChangeObserver() {
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.repositionPanel(animated: false)
            }
        }
    }

    private func resolvedTargetScreen() -> NSScreen? {
        // On multi-display setups, keep the pet on the display where the user placed it
        if state.config.anchor == .desk, let dx = state.config.deskX, let dy = state.config.deskY {
            let pt = CGPoint(x: dx, y: dy)
            if let match = NSScreen.screens.first(where: { NSMouseInRect(pt, $0.frame, false) }) {
                return match
            }
        }
        if let preferred = preferredScreenFrame,
           let match = NSScreen.screens.first(where: { $0.frame == preferred }) {
            return match
        }
        return petPanel.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    func show() {
        updateWindowBehavior()
        repositionPanel(animated: false)
        petPanel.orderFrontRegardless()
    }

    func updateWindowBehavior() {
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if !state.config.hideInFullScreen {
            behavior.insert(.fullScreenAuxiliary)
        }
        let targetLevel: NSWindow.Level = state.config.anchor == .notch ? .statusBar : .floating
        petPanel.collectionBehavior = behavior
        petPanel.level = targetLevel
        surfacePanel.collectionBehavior = behavior
        surfacePanel.level = targetLevel
    }

    private var hasActiveSurface: Bool {
        state.quickPopoverOpen
            || (!state.bubbleFolded && state.currentItem != nil)
            || state.quietWhisperText != nil
    }

    func repositionPanel(animated: Bool = true) {
        guard !isDragging else { return }
        updateWindowBehavior()
        guard let screen = resolvedTargetScreen() else { return }

        // 1. Position `petPanel` cleanly at its exact anchor — only moves if anchor/desk coordinates actually changed
        petHostingView.layoutSubtreeIfNeeded()
        let petSize = petHostingView.fittingSize
        let vf = screen.visibleFrame
        let full = screen.frame
        let petOrigin: CGPoint

        switch state.config.anchor {
        case .notch:
            let x = full.midX - petSize.width / 2
            let y = vf.maxY - petSize.height + 12
            petOrigin = CGPoint(x: x, y: y)
        case .desk:
            if let dx = state.config.deskX, let dy = state.config.deskY {
                let x = min(max(vf.minX + 4, dx - petSize.width / 2), vf.maxX - petSize.width - 4)
                let y = min(max(vf.minY + 4, dy - petSize.height / 2), vf.maxY - petSize.height - 4)
                petOrigin = CGPoint(x: x, y: y)
            } else {
                let x = vf.maxX - petSize.width - 20
                let y = vf.minY + 18
                petOrigin = CGPoint(x: x, y: y)
            }
        case .right:
            let x = vf.maxX - petSize.width + 14
            let y = vf.midY - petSize.height / 2
            petOrigin = CGPoint(x: x, y: y)
        case .left:
            let x = vf.minX - 14
            let y = vf.midY - petSize.height / 2
            petOrigin = CGPoint(x: x, y: y)
        }

        let targetPetFrame = NSRect(origin: petOrigin, size: petSize)
        let petFrameChanged = abs(petPanel.frame.origin.x - targetPetFrame.origin.x) > 0.5
            || abs(petPanel.frame.origin.y - targetPetFrame.origin.y) > 0.5
            || abs(petPanel.frame.size.width - targetPetFrame.size.width) > 0.5
            || abs(petPanel.frame.size.height - targetPetFrame.size.height) > 0.5

        if petFrameChanged {
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.20
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    petPanel.animator().setFrame(targetPetFrame, display: true)
                }
            } else {
                petPanel.setFrame(targetPetFrame, display: true)
            }
        }

        // 2. Position `surfacePanel` right beside/above/below the motionless pet based on available screen space
        repositionSurfacePanel(relativeTo: targetPetFrame, on: screen)
    }

    private func repositionSurfacePanel(relativeTo petFrame: NSRect, on screen: NSScreen) {
        guard hasActiveSurface else {
            if isSurfaceVisible {
                isSurfaceVisible = false
                state.isHoveringBubble = false
                surfacePanel.orderOut(nil)
            }
            return
        }

        surfaceHostingView.layoutSubtreeIfNeeded()
        let surfSize = surfaceHostingView.fittingSize
        guard surfSize.width > 30, surfSize.height > 30 else {
            if isSurfaceVisible {
                isSurfaceVisible = false
                state.isHoveringBubble = false
                surfacePanel.orderOut(nil)
            }
            return
        }

        let vf = screen.visibleFrame
        let margin: CGFloat = 6
        // Visually compensate for the 14pt shadow padding on both panels so the gap feels crisp (~6pt)
        let gap: CGFloat = -16
        let surfOrigin: CGPoint

        switch state.config.anchor {
        case .notch:
            let x = clamp(petFrame.midX - surfSize.width / 2, min: vf.minX + margin, max: vf.maxX - surfSize.width - margin)
            let y = clamp(petFrame.minY - surfSize.height - gap, min: vf.minY + margin, max: vf.maxY - surfSize.height - margin)
            surfOrigin = CGPoint(x: x, y: y)

        case .desk:
            // Auto-flip above vs below the pet depending on where the pet sits on screen!
            let spaceAbove = vf.maxY - petFrame.maxY - margin
            let spaceBelow = petFrame.minY - vf.minY - margin
            let placeAbove = (spaceAbove >= surfSize.height + gap) || (spaceAbove >= spaceBelow)

            let rawY = placeAbove
                ? (petFrame.maxY + gap)
                : (petFrame.minY - surfSize.height - gap)
            let y = clamp(rawY, min: vf.minY + margin, max: vf.maxY - surfSize.height - margin)

            // Prefer aligning surface horizontally centered/trailing to the pet, clamped cleanly inside screen
            let rawX = petFrame.midX - surfSize.width / 2
            let x = clamp(rawX, min: vf.minX + margin, max: vf.maxX - surfSize.width - margin)
            surfOrigin = CGPoint(x: x, y: y)

        case .right:
            let x = clamp(petFrame.minX - surfSize.width - gap, min: vf.minX + margin, max: vf.maxX - surfSize.width - margin)
            let y = clamp(petFrame.midY - surfSize.height / 2, min: vf.minY + margin, max: vf.maxY - surfSize.height - margin)
            surfOrigin = CGPoint(x: x, y: y)

        case .left:
            let x = clamp(petFrame.maxX + gap, min: vf.minX + margin, max: vf.maxX - surfSize.width - margin)
            let y = clamp(petFrame.midY - surfSize.height / 2, min: vf.minY + margin, max: vf.maxY - surfSize.height - margin)
            surfOrigin = CGPoint(x: x, y: y)
        }

        let targetSurfFrame = NSRect(origin: surfOrigin, size: surfSize)
        if !isSurfaceVisible {
            // Position synchronously BEFORE showing, then crisp fade-in (zero jump or resize wobble!)
            isSurfaceVisible = true
            surfacePanel.alphaValue = 0
            surfacePanel.setFrame(targetSurfFrame, display: true)
            surfacePanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                surfacePanel.animator().alphaValue = 1
            }
        } else {
            // Already open (e.g., cycling notifications or switching bubble <-> popover): snap cleanly
            surfacePanel.alphaValue = 1
            surfacePanel.setFrame(targetSurfFrame, display: true)
            surfacePanel.orderFrontRegardless()
        }

        // Reconcile hover state whenever surface shrinks/moves out from under a stationary cursor
        // (inset by 14pt to match FloatingSurfaceView's transparent shadow padding)
        if state.isHoveringBubble && !targetSurfFrame.insetBy(dx: 14, dy: 14).contains(NSEvent.mouseLocation) {
            state.isHoveringBubble = false
        }
    }

    private func clamp(_ value: CGFloat, min minVal: CGFloat, max maxVal: CGFloat) -> CGFloat {
        guard maxVal >= minVal else { return minVal }
        return Swift.min(Swift.max(value, minVal), maxVal)
    }

    private func detectSnapZone(mouse: CGPoint, screen: NSScreen) -> PerchAnchor {
        guard state.config.magneticSnap else { return .desk }
        let vf = screen.visibleFrame
        let full = screen.frame
        if mouse.y > vf.maxY - 96 && abs(mouse.x - full.midX) < 220 {
            return .notch
        }
        if mouse.x > vf.maxX - 96 && mouse.y > vf.minY + 60 && mouse.y < vf.maxY - 60 {
            return .right
        }
        if mouse.x < vf.minX + 96 && mouse.y > vf.minY + 60 && mouse.y < vf.maxY - 60 {
            return .left
        }
        return .desk
    }

    private func handleDragChanged(_ mousePoint: CGPoint) {
        if !isDragging {
            isDragging = true
            if state.quickPopoverOpen {
                state.quickPopoverOpen = false
            }
            if isSurfaceVisible {
                isSurfaceVisible = false
                state.isHoveringBubble = false
                surfacePanel.orderOut(nil)
            }
            dragStartOffset = CGPoint(
                x: mousePoint.x - petPanel.frame.origin.x,
                y: mousePoint.y - petPanel.frame.origin.y
            )
        }

        // Guard against missed onEnded when mouse button was already released during a cancelled gesture
        if (NSEvent.pressedMouseButtons & 1) == 0 {
            handleDragEnded(mousePoint)
            return
        }

        let screen = NSScreen.screens.first(where: { NSMouseInRect(mousePoint, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }

        let newOrigin = CGPoint(
            x: mousePoint.x - dragStartOffset.x,
            y: mousePoint.y - dragStartOffset.y
        )
        petPanel.setFrameOrigin(newOrigin)

        if state.config.magneticSnap {
            let zone = detectSnapZone(mouse: mousePoint, screen: screen)
            snapGuides.showGuides(on: screen, highlighted: zone == .desk ? nil : zone)
        }
    }

    private func handleDragEnded(_ mousePoint: CGPoint) {
        guard isDragging else { return }
        isDragging = false
        snapGuides.hideAll()

        let screen = NSScreen.screens.first(where: { NSMouseInRect(mousePoint, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else {
            repositionPanel(animated: true)
            return
        }

        let zone = detectSnapZone(mouse: mousePoint, screen: screen)
        preferredScreenFrame = screen.frame
        if zone == .desk {
            // Exact center of petPanel where the user released it — zero drop jump!
            // Note: state.setAnchor triggers onAnchorOrLayoutChanged -> async repositionPanel(animated: true)
            let petCenter = CGPoint(x: petPanel.frame.midX, y: petPanel.frame.midY)
            state.setAnchor(.desk, deskPoint: petCenter)
        } else {
            state.setAnchor(zone)
        }
    }

    private func setupOutsideClickMonitor() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.state.quickPopoverOpen else { return }
                let mouse = NSEvent.mouseLocation
                let insidePet = self.petPanel.frame.contains(mouse)
                let insideSurface = self.isSurfaceVisible && self.surfacePanel.frame.contains(mouse)
                if !insidePet && !insideSurface {
                    self.state.quickPopoverOpen = false
                    DispatchQueue.main.async { [weak self] in
                        self?.repositionPanel(animated: false)
                    }
                }
            }
        }

        // Global monitors ignore clicks inside PetNoti's own windows (e.g. SettingsWindow); handle those locally too
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.state.quickPopoverOpen else { return event }
            if event.window == self.petPanel || event.window == self.surfacePanel {
                return event
            }
            // Exclude left-click on NSStatusBar item so mouseDown doesn't close right before mouseUp toggles it back open
            if event.type == .leftMouseDown, let win = event.window, win.level == .statusBar {
                return event
            }
            self.state.quickPopoverOpen = false
            DispatchQueue.main.async { [weak self] in
                self?.repositionPanel(animated: false)
            }
            return event
        }
    }
}
