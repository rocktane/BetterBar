import ApplicationServices
import Foundation
import os

/// Keep the hit-tested AX handle isolated, including when a second drag
/// cancels a read already in progress. Never substitute a nearby sibling.
actor PressedIcon {
    let pid: pid_t
    let capturedAt: TimeInterval
    private let element: AXUIElement

    init(pid: pid_t, capturedAt: TimeInterval, element: sending AXUIElement) {
        self.pid = pid
        self.capturedAt = capturedAt
        self.element = element
    }

    func frame() -> CGRect? { Inventory.frame(of: element) }
}

struct IconDrop {
    private static let log = Logger(subsystem: "com.yohan.betterbar", category: "drops")

    /// Mouse-up can precede the AX hit-test started at mouse-down.
    typealias Lookup = Task<PressedIcon?, Never>
    typealias Position = BarLayout.DropPosition

    let lookup: Lookup
    let dragStartedAt: TimeInterval

    struct Snapshot {
        let separators: [CGRect]
        let frames: [String: CGRect]
    }

    private static func positions(_ icons: [String: PressedIcon]) async -> Snapshot {
        let separators = Inventory.frames(pid: ProcessInfo.processInfo.processIdentifier)
            .sorted { $0.midX < $1.midX }
        var frames: [String: CGRect] = [:]
        for (key, icon) in icons where separators.count == 2 {
            frames[key] = await icon.frame()
        }
        return Snapshot(separators: separators, frames: frames)
    }

    /// Resolve in input order. The last icon dropped for each app chooses
    /// its section, even when the hit-tests finish in a different order.
    @MainActor
    static func sections(
        for drops: [IconDrop],
        appForPID: (pid_t) -> MenuBarApp?,
        read: ([String: PressedIcon]) async -> Snapshot = positions
    ) async -> [(MenuBarApp, BarSection)] {
        var latest: [String: (app: MenuBarApp, icon: PressedIcon)] = [:]
        for drop in drops {
            guard !Task.isCancelled else { return [] }
            // The PID and role can arrive late. The element itself must have
            // been captured by the time the gesture crossed the drag threshold.
            guard let icon = await drop.lookup.value else { continue }
            guard icon.capturedAt <= drop.dragStartedAt else {
                log.debug("Ignoring late AX hit, \(icon.capturedAt - drop.dragStartedAt, privacy: .public) s after drag started")
                continue
            }
            guard let app = appForPID(icon.pid) else { continue }
            latest[app.id] = (app, icon)
        }
        guard !latest.isEmpty else { return [] }

        // Two early samples can agree on the pre-drop layout. Wait for
        // macOS to snap, then confirm each app independently.
        let icons = latest.mapValues(\.icon)
        try? await Task.sleep(for: .milliseconds(500))
        var previous: [String: Position] = [:]
        var confirmed: [String: Position] = [:]
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return [] }
            let snapshot = await read(icons)
            if snapshot.separators.count == 2 {
                // Both boundaries are shared, even by an app missing in
                // this AX read. Never mix confirmations from two layouts.
                confirmed = confirmed.filter { $0.value.separators == snapshot.separators }
            }
            let current = snapshot.frames.mapValues { Position(icon: $0, separators: snapshot.separators) }
            for (key, position) in current {
                // A missing AX reply cannot undo a confirmed drop. Actual
                // movement invalidates it until the new slot settles.
                if position != confirmed[key] { confirmed[key] = nil }
                if position == previous[key], position.section != nil { confirmed[key] = position }
            }
            if confirmed.count == latest.count { break }
            previous = current
        }
        return latest.values.compactMap { drop in
            guard let section = confirmed[drop.app.id]?.section else {
                log.debug("No stable drop position for PID \(drop.icon.pid, privacy: .public)")
                return nil
            }
            return (drop.app, section)
        }
    }
}
