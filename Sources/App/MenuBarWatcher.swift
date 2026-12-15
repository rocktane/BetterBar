import AppKit
import os

/// Global input around the menu bar: clicks on empty space, Cmd-drags of
/// icons, and the auto-hide clock. A Cmd-drop only tells which section the
/// user chose for the app; BetterBar moves an icon itself only once, when
/// it is new (see `IconPlacer`).
@MainActor
final class MenuBarWatcher {
    private static let log = Logger(subsystem: "com.yohan.betterbar", category: "input")
    private let sections: SectionController
    private let preferences: Preferences
    private let separators = Separators()
    private let placer: IconPlacer
    private let showContextMenu: (NSPoint) -> Void

    private var monitors: [Any] = []
    private var clock = AutoHideClock(delay: nil)
    private var timer: Timer?
    private var lastHandledEvent: (TimeInterval, NSEvent.EventType)?
    private var pendingMenu: DispatchWorkItem?
    private var clickTask: Task<Void, Never>?
    private var lastBusy = false

    /// A Cmd-press on an icon, which becomes a drag once the pointer moves.
    struct Press {
        let icon: IconDrop.Lookup
        let origin: NSPoint
        private(set) var drop: IconDrop?
        var dragging: Bool { drop != nil }

        mutating func beginDrag(at point: NSPoint, timestamp: TimeInterval) -> Bool {
            // Small movements during a click leave the bar in place. AX
            // can still identify the icon until we cross the threshold.
            guard !dragging, hypot(point.x - origin.x, point.y - origin.y) > BarLayout.dragThreshold
            else { return false }
            drop = IconDrop(lookup: icon, dragStartedAt: timestamp)
            return true
        }
    }
    private var pressGeneration = 0
    private var press: Press?
    /// From the first Cmd-drag until Command is released: everything stays
    /// revealed and the separators drawn, so that several icons can be
    /// dropped in a row.
    private var cmdDragSession = false
    private var pendingDrops: [IconDrop] = []
    private var dropTask: Task<Void, Never>?

    init(sections: SectionController, preferences: Preferences, showContextMenu: @escaping (NSPoint) -> Void) {
        self.sections = sections
        self.preferences = preferences
        self.showContextMenu = showContextMenu
        placer = IconPlacer(sections: sections, reader: BarReader(sections: sections), separators: separators)
    }

    func start() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .flagsChanged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(global) }
        // Clicks on the menu bar while betterbar's Settings is frontmost.
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) { monitors.append(local) }
        sections.onStateChange = { [weak self] state in self?.stateChanged(state) }
        sections.onInventory = { [weak self] in self?.placer.placeNewIcons() }
        placer.placeNewIcons()
    }

    func stop() {
        dropTask?.cancel()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        separators.show(false)
        stopClock()
    }

    // MARK: Events

    private func handle(_ event: NSEvent) {
        // BetterBar's own drags, while placing a new icon.
        if IconPlacer.isOwnEvent(event) { return }
        // Global and local monitors can both see one event.
        if let last = lastHandledEvent, last == (event.timestamp, event.type) { return }
        lastHandledEvent = (event.timestamp, event.type)

        switch event.type {
        case .leftMouseDown, .rightMouseDown: mouseDown(event)
        case .leftMouseDragged: mouseDragged(event)
        case .leftMouseUp: mouseUp()
        case .flagsChanged: endCmdDragSessionIfDone()
        default: break
        }
    }

    /// The pointer may already be over a neighbour when the monitor runs.
    private func location(of event: NSEvent) -> NSPoint {
        guard let point = event.cgEvent?.location else { return NSEvent.mouseLocation }
        return NSPoint(x: point.x, y: MenuBarGeometry.primaryHeight - point.y)
    }

    private func mouseDown(_ event: NSEvent) {
        pendingMenu?.cancel()
        if press?.dragging == true {
            guard event.type == .leftMouseDown else { return }
            // Missed the previous mouse-up. Resume any earlier drops whose
            // read was interrupted, without inventing a drop for this one.
            if !pendingDrops.isEmpty { resolvePendingDrops() }
        }
        press = nil
        pressGeneration += 1
        // Command released while its key-up went unseen.
        endCmdDragSessionIfDone()
        let point = location(of: event)
        guard let probes = MenuBarGeometry.probePoints(for: point) else {
            collapseAfterOutsideClick(at: point)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let generation = pressGeneration

        if flags.contains(.command) {
            guard event.type == .leftMouseDown else { return }
            // Track the press at once; which app owns the icon is resolved
            // in the background and is needed only at the drop.
            let icon = Task.detached(priority: .userInitiated) { [probe = probes[0]] in
                MenuBarGeometry.pressedIcon(at: probe)
            }
            press = Press(icon: icon, origin: point)
            Task {
                guard await icon.value == nil, self.pressGeneration == generation,
                      self.press?.dragging == false else { return }
                self.press = nil
            }
            return
        }
        let secondary = event.type == .rightMouseDown || flags.contains(.control)
        let option = flags.contains(.option)
        let clickCount = event.clickCount
        // AX queries can finish out of order. Preserve input order; the
        // controller ignores subsequent presses in a multi-click sequence.
        let previousClick = clickTask
        clickTask = Task {
            await previousClick?.value
            let empty = await Task.detached { MenuBarGeometry.isEmptySpace(probes: probes) }.value
            Self.log.debug("press at \(point.x, privacy: .public) empty=\(empty, privacy: .public)")
            guard empty else { return }
            if secondary {
                // Opening on the same runloop turn lets the mouse-up close it.
                let work = DispatchWorkItem { self.showContextMenu(point) }
                self.pendingMenu = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
            } else {
                self.sections.click(option: option, clickCount: clickCount)
            }
        }
    }

    /// A click away from the bar conceals at once, rather than after the
    /// auto-hide delay. A click in a menu or popover opened from a revealed
    /// icon keeps it revealed: concealing the icon would cut its menu off.
    private func collapseAfterOutsideClick(at point: NSPoint) {
        guard sections.state.isRevealing, !sections.isHolding,
              !MenuBarGeometry.isInIconMenu(point)
        else { return }
        Self.log.debug("click outside the bar: collapsing")
        sections.collapse()
    }

    private func mouseDragged(_ event: NSEvent) {
        guard press?.beginDrag(at: location(of: event), timestamp: event.timestamp) == true else { return }
        // The layout is moving again. Keep the pending drops and read them
        // together once this drag ends.
        dropTask?.cancel()
        guard !cmdDragSession else { return }
        cmdDragSession = true
        Self.log.debug("cmd-drag: revealed until Command is released")
        sections.beginHold()
        separators.show(true, style: preferences.separatorStyle)
    }

    private func mouseUp() {
        guard let finished = press else { return }
        press = nil
        guard let drop = finished.drop else { return }
        pendingDrops.append(drop)
        resolvePendingDrops()
    }

    private func resolvePendingDrops() {
        dropTask = Task {
            let results = await IconDrop.sections(for: pendingDrops, appForPID: Self.assignableApp)
            guard !Task.isCancelled else { return }
            for (app, section) in results { sections.setSection(section, for: app) }
            pendingDrops.removeAll()
            dropTask = nil
            endCmdDragSessionIfDone()
        }
    }

    /// Conceals again once Command is up and every drop has been read.
    private func endCmdDragSessionIfDone() {
        guard cmdDragSession, pendingDrops.isEmpty, press?.dragging != true,
              !NSEvent.modifierFlags.contains(.command)
        else { return }
        cmdDragSession = false
        Self.log.debug("cmd-drag: done")
        separators.show(false)
        sections.endHold()
    }

    /// Apple's own hosts (Clock, Control Center…) cannot be concealed.
    private static func assignableApp(pid: pid_t) -> MenuBarApp? {
        guard pid != ProcessInfo.processInfo.processIdentifier,
              let process = NSRunningApplication(processIdentifier: pid),
              !BarReader.isApple(process)
        else { return nil }
        let exe = process.executableURL?.lastPathComponent ?? ""
        return MenuBarApp(id: BarReader.key(of: process),
                          bundleID: process.bundleIdentifier, name: process.localizedName ?? exe,
                          bundlePath: process.bundleURL?.path, iconCount: 0)
    }

    // MARK: Auto-hide

    private func stateChanged(_ state: RevealState) {
        guard state.isRevealing else { return stopClock() }
        // A new app may have been waiting for the user to reveal the bar.
        placer.placeNewIcons(checkSeparators: state == .allShown)
        clock = AutoHideClock(delay: preferences.effectiveAutoHideDelay)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        clock.delay = preferences.effectiveAutoHideDelay
        let pressing = press != nil, inBar = MenuBarGeometry.isInMenuBar(NSEvent.mouseLocation)
        let buttons = NSEvent.pressedMouseButtons != 0, menuOpen = MenuBarGeometry.isIconMenuOpen()
        let busy = pressing || inBar || buttons || menuOpen || sections.isHolding || placer.isPlacing
        if busy != lastBusy {
            lastBusy = busy
            Self.log.debug("auto-hide busy=\(busy, privacy: .public) press=\(pressing, privacy: .public) bar=\(inBar, privacy: .public) buttons=\(buttons, privacy: .public) menu=\(menuOpen, privacy: .public)")
        }
        if clock.tick(busy: busy, now: Date()) {
            Self.log.debug("auto-hide: collapsing")
            sections.collapse()
        }
    }

    private func stopClock() {
        timer?.invalidate()
        timer = nil
    }
}
