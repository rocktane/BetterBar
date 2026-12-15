import AppKit
import os

/// Places new icons once and restores BetterBar's own separators on a full reveal.
///
/// macOS 27 adds every new icon at the far left of the status area, left of
/// both separators: in the Always Hidden zone. Its app has no section yet,
/// so it stays drawn while collapsed, but revealing the other sections
/// draws all their icons to its right. The first time an app's icons are
/// seen outside their zone, they are Cmd-dragged into the Visible zone (see
/// `BarLayout.placementMove`), the way the user would. After that the
/// app is never moved again: the order of the bar stays the user's.
///
/// Wait for an unrestricted bar. Dragging while an icon is concealed
/// changes its neighbours' saved positions without updating its own.
/// Restore the pointer after a drag. Never start while a button or a
/// modifier is held, and stop on physical input.
@MainActor
final class IconPlacer {
    private static let log = Logger(subsystem: "com.yohan.betterbar", category: "placer")

    /// Marks the events BetterBar posts, so that its own monitors skip them.
    static let eventTag: Int64 = 0x4242_4152

    private let sections: SectionController
    private let reader: BarReader
    private let separators: Separators
    private var checkOnReveal = false
    private(set) var isPlacing = false
    private var pending = false

    init(sections: SectionController, reader: BarReader, separators: Separators) {
        self.sections = sections
        self.reader = reader
        self.separators = separators
    }

    static func isOwnEvent(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == eventTag
    }

    /// Inventory scans only consider new apps. An explicit full reveal also
    /// requests one check of our boundaries, even if the user is still busy.
    func placeNewIcons(checkSeparators: Bool = false) {
        if checkSeparators { checkOnReveal = true }
        if sections.state != .allShown { checkOnReveal = false }
        guard !isPlacing else { pending = true; return }
        guard sections.canPlaceNewIcons, AXIsProcessTrusted(), checkOnReveal || !candidates().isEmpty else { return }
        Self.log.debug("new apps: \(self.candidates().sorted().joined(separator: " "), privacy: .public)")
        isPlacing = true
        Task {
            await place()
            isPlacing = false
            if pending { pending = false; placeNewIcons() }
        }
    }

    /// Apps never seen in place, without a section: a section comes from a
    /// Cmd-drop, so the user already placed those.
    private func candidates() -> Set<String> {
        let preferences = sections.preferences
        return Set(sections.apps.map(\.id).filter { preferences.assignments[$0] == nil })
            .subtracting(preferences.placedApps)
    }

    /// The user is not dragging, clicking or holding a modifier that would
    /// change what a synthetic Cmd-drag does.
    private var isIdle: Bool {
        sections.canPlaceNewIcons && NSEvent.pressedMouseButtons == 0
            && NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            && CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: Self.anyInput) >= Self.quietPeriod
    }

    /// No physical input for this long before a drag starts, so that the
    /// user is unlikely to type or click while it runs.
    private static let quietPeriod: TimeInterval = 1.5
    private static let anyInput = CGEventType(rawValue: ~0)!

    private func place() async {
        guard isIdle else {
            Self.log.debug("not idle: buttons \(NSEvent.pressedMouseButtons, privacy: .public) flags \(NSEvent.modifierFlags.rawValue, privacy: .public) holding \(self.sections.isHolding, privacy: .public)")
            return retryLater()
        }
        var items = await reader.settledItems()
        guard sections.canPlaceNewIcons else { return }
        let owners = candidates().intersection(items.map(\.owner))
        Self.log.debug("new apps drawn: \(owners.sorted().joined(separator: " "), privacy: .public) bar: \(items.map { "\($0.owner)@\(Int($0.midX))" }.joined(separator: " "), privacy: .public)")
        guard checkOnReveal || !owners.isEmpty else { return }

        // Apps already in their zone (or with a section the user chose) are
        // never moved; only misplaced Visible icons are.
        var stuck: Set<String> = []
        var placed = owners
        startWatchingInput()
        defer { stopWatchingInput() }
        for _ in 0..<30 {
            // A Cmd-drop while we waited placed that app: leave it alone.
            let current = owners.intersection(candidates())
            placed.formIntersection(current.union(sections.preferences.placedApps))
            guard let move = BarLayout.placementMove(items, owners: current, skipping: stuck) else { break }
            guard isIdle, !interrupted, let y = reader.midY[move.itemID] else { return retryLater() }
            Self.log.debug("placing new icon \(move.itemID, privacy: .public) \(move.fromX, privacy: .public) → \(move.toX, privacy: .public)")
            guard await drag(move, y: y) else { return retryLater() }
            let next = await reader.settledItems()
            // An icon that does not move is given up on, not dragged forever.
            if next == items { stuck.insert(move.itemID) }
            items = next
        }
        // A restriction or a missing separator leaves the placement pending.
        guard sections.canPlaceNewIcons, BarLayout.misplaced(items, owners: placed) != nil else { return }
        // One attempt per app: whatever happens next is the user's choice.
        sections.preferences.markPlaced(placed)
        if checkOnReveal {
            checkOnReveal = false
            await restoreSeparators(ifNeeded: items)
        }
    }

    /// Once per explicit full reveal. Never reveal a section for a repair
    /// or compete with a real drag. Expand the handles only if out of place.
    private func restoreSeparators(ifNeeded items: [BarItem]) async {
        let hidden = Set(sections.apps.map(\.id).filter { sections.preferences.section(for: $0) == .hidden })
        guard sections.state == .allShown,
              BarLayout.separatorMove(items, hiddenOwners: hidden) != nil else { return }
        // A new icon's drag may have reset the idle clock. Keep the request
        // until the bar is quiet, then read a fresh layout before acting.
        guard isIdle, !interrupted else {
            checkOnReveal = true
            return retryLater()
        }
        separators.show(true, style: .space)
        defer { if !sections.isHolding { separators.show(false) } }
        for attempt in 0..<2 {
            let current = await reader.settledItems(requireStable: true)
            guard sections.state == .allShown, !interrupted,
                  let move = BarLayout.separatorMove(current, hiddenOwners: hidden),
                  let y = reader.midY[move.itemID] else { return }
            // The previous synthetic drag can reset the system idle clock.
            // Keep watching for physical input throughout this short wait.
            if attempt > 0 {
                let elapsed = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: Self.anyInput)
                if elapsed < Self.quietPeriod {
                    try? await Task.sleep(for: .seconds(Self.quietPeriod - elapsed))
                }
            }
            guard sections.state == .allShown, isIdle, !interrupted,
                  await drag(move, y: y, separator: true) else { return }
        }
        // Let the final drop settle before returning to zero width.
        try? await Task.sleep(for: .milliseconds(500))
    }

    // MARK: User input

    private var inputMonitors: [Any] = []
    /// Set by any physical input while placing: the drag stops at once.
    private var interrupted = false
    /// The user pressed the left button during a placement and has not
    /// released it: their own release ends the drag, never a synthetic one.
    private var userHoldsButton = false

    private func startWatchingInput() {
        interrupted = false
        userHoldsButton = false
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown, .mouseMoved,
                                           .leftMouseDragged, .rightMouseDragged, .scrollWheel, .keyDown, .flagsChanged]
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard !Self.isOwnEvent(event) else { return }
            let type = event.type
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.interrupted { Self.log.debug("input interrupts placement: type \(type.rawValue, privacy: .public)") }
                self.interrupted = true
                if type == .leftMouseDown { self.userHoldsButton = true }
                if type == .leftMouseUp { self.userHoldsButton = false }
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { inputMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { handler($0); return $0 }) { inputMonitors.append(local) }
    }

    private func stopWatchingInput() {
        inputMonitors.forEach(NSEvent.removeMonitor)
        inputMonitors.removeAll()
    }

    /// The user was busy: look again in a moment. One retry at a time,
    /// whatever the number of callers.
    private var retry: Task<Void, Never>?

    private func retryLater() {
        Self.log.debug("busy: placing later")
        guard retry == nil else { return }
        retry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.retry = nil
            self?.placeNewIcons()
        }
    }

    /// A Cmd-drag from the icon's centre to `move.toX`, in small steps so
    /// that MenuBarAgent sees every neighbour being passed. Any physical
    /// input stops it: before the press nothing is posted, during the drag
    /// the button is released where it is. The pointer is put back unless
    /// the user moved it. Returns whether the drag ran to its end.
    private func drag(_ move: BarMove, y: Double, separator: Bool = false) async -> Bool {
        // Posted at the session level from a private source: at the HID
        // level, the Command flag of these events would stay in the
        // hardware modifier state and turn the user's keys into shortcuts.
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0
        let saved = CGEvent(source: nil)?.location
        func post(_ type: CGEventType, x: Double, command: Bool = true) {
            post(type, at: CGPoint(x: x, y: y), command: command)
        }
        func post(_ type: CGEventType, at point: CGPoint, command: Bool = true) {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: point, mouseButton: .left)
            else { return }
            event.flags = command ? .maskCommand : []
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
            event.post(tap: .cgSessionEventTap)
        }
        /// Even there, the session keeps Command down after the drag:
        /// release it, keeping the modifiers the user physically holds,
        /// unless they hold Command themselves (their release ends it).
        func releaseCommand() {
            let physical = CGEventSource.flagsState(.hidSystemState)
                .intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
            guard !physical.contains(.maskCommand),
                  let event = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false)
            else { return }
            event.flags = physical
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
            event.post(tap: .cgSessionEventTap)
        }
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func restorePointer() { if !interrupted, let saved { CGWarpMouseCursorPosition(saved) } }

        post(.mouseMoved, x: move.fromX, command: false)
        await pause(40)
        if separator {
            // Check the actual target immediately before pressing. A neighbour
            // may have moved into the slot since the last stable inventory.
            let point = CGPoint(x: move.fromX, y: y)
            let hit = await Task.detached { MenuBarGeometry.pressedIcon(at: point) }.value
            guard hit?.pid == ProcessInfo.processInfo.processIdentifier,
                  sections.state == .allShown else { restorePointer(); return false }
        }
        guard !interrupted, isIdle else { restorePointer(); return false }
        post(.leftMouseDown, x: move.fromX)
        await pause(80)
        let steps = max(8, Int(abs(move.toX - move.fromX) / 8))
        var x = move.fromX
        for step in 1...steps {
            if interrupted { break }
            x = move.fromX + (move.toX - move.fromX) * Double(step) / Double(steps)
            post(.leftMouseDragged, x: x)
            await pause(12)
        }
        if !interrupted { await pause(80) }
        // Interrupted: release where the user has the pointer, never pull
        // it back to the drag's last step, and not at all while the user
        // holds the button: their release ends it.
        if userHoldsButton {
            // Nothing to post.
        } else if interrupted, let here = CGEvent(source: nil)?.location {
            post(.leftMouseUp, at: here)
        } else {
            post(.leftMouseUp, x: x)
        }
        await pause(40)
        releaseCommand()
        restorePointer()
        return !interrupted
    }
}
