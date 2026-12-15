import Foundation

/// One item of the status area, read through Accessibility.
struct BarItem: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// One of BetterBar's two separators.
        case separator
        /// An icon, with the section its app belongs to.
        case icon(BarSection)
        /// One of Apple's items: never concealed, never assigned a section.
        case fixed
    }

    /// `pid:index`, stable between two reads of an unchanged bar.
    let id: String
    /// The owning app's assignment key (see `AppIdentity.key`).
    let owner: String
    let kind: Kind
    let minX: Double
    let maxX: Double

    var midX: Double { (minX + maxX) / 2 }
}

/// A Cmd-drag of one icon: press at its centre, release at `toX`.
struct BarMove: Equatable, Sendable {
    let itemID: String
    let fromX: Double
    let toX: Double
}

/// The zones a Cmd-drop can land in, left to right:
/// `Always Hidden ‹ separator ‹ Hidden ‹ separator ‹ Visible`.
///
/// Assignments are the only source of truth. The bar is read to place a
/// drop, and to put a brand-new icon in the Visible zone once (macOS adds
/// it at the far left); otherwise BetterBar never moves an icon. Which
/// separator is which does not matter: only their order on the bar.
enum BarLayout {
    /// The zone a horizontal position falls in, given the separators'
    /// centres; nil unless there are exactly two.
    static func zone(atX x: Double, separatorMidXs: [Double]) -> BarSection? {
        guard separatorMidXs.count == 2 else { return nil }
        let bounds = separatorMidXs.sorted()
        if x < bounds[0] { return .alwaysHidden }
        if x < bounds[1] { return .hidden }
        return .visible
    }

    /// One observation of the pressed icon and both boundaries. Compare
    /// the geometry, since a moving icon can spend several reads in one zone.
    struct DropPosition: Equatable {
        let icon: CGRect
        let separators: [CGRect]

        var section: BarSection? {
            let bounds = separators.map { Double($0.midX) }.sorted()
            guard bounds.count == 2, bounds[0] < bounds[1], !icon.isEmpty,
                  !bounds.contains(where: { icon.minX <= $0 && $0 <= icon.maxX })
            else { return nil }
            return zone(atX: icon.midX, separatorMidXs: bounds)
        }
    }

    /// Recover after macOS recorded the icons while BetterBar was absent.
    /// Only our own separators can move. If the existing apps don't already
    /// form three ordered groups, no pair of boundaries describes the bar.
    static func separatorMove(_ items: [BarItem], hiddenOwners: Set<String>) -> BarMove? {
        let ordered = items.sorted { $0.midX < $1.midX }
        let separators = ordered.filter { $0.kind == .separator }
        let hidden = ordered.filter { $0.kind == .icon(.hidden) }
        guard separators.count == 2, let first = hidden.first, let last = hidden.last,
              Set(hidden.map(\.owner)) == hiddenOwners else { return nil }
        let left = separators[0], right = separators[1]
        let before = ordered.last { $0.kind == .icon(.alwaysHidden) }
        let after = ordered.first { $0.kind == .icon(.visible) }
        guard (before?.midX ?? -.infinity) < first.midX, last.midX < (after?.midX ?? .infinity) else { return nil }

        // If both boundaries are too far left, move the right one first.
        // Crossing the other separator would swap their roles on the next read.
        if left.midX > first.midX || (left.midX < (before?.midX ?? -.infinity) && right.midX > first.midX) {
            let previous = ordered.last { $0.kind != .separator && $0.midX < first.midX }
            let target = previous.map { ($0.midX + first.midX) / 2 } ?? first.midX - edgeMargin
            return BarMove(itemID: left.id, fromX: left.midX, toX: target)
        }
        if right.midX < last.midX || right.midX > (after?.midX ?? .infinity) {
            let next = ordered.first { $0.kind != .separator && $0.midX > last.midX }
            let target = next.map { ($0.midX + last.midX) / 2 } ?? last.midX + edgeMargin
            return BarMove(itemID: right.id, fromX: right.midX, toX: target)
        }
        return nil
    }

    /// The next drag putting a newly seen Visible icon of one of `owners`
    /// in the Visible zone, or nil when there is none left. Only Visible
    /// icons are moved: an app that already has a section was placed by the
    /// user.
    ///
    /// Insert immediately after the right separator. A visible neighbour
    /// cannot substitute for a missing boundary: dragging past it rewrites
    /// its saved position relative to any concealed items.
    ///
    /// Observed on macOS 27: while an icon is dragged, it passes a neighbour
    /// once the pointer crosses that neighbour's centre, measured where the
    /// neighbour stood before the drag. So releasing halfway between two
    /// centres inserts the icon between those two items. Moving the
    /// rightmost icon first keeps an app's icons in their order.
    static func placementMove(_ items: [BarItem], owners: Set<String>, skipping skipped: Set<String> = []) -> BarMove? {
        guard let layout = misplaced(items, owners: owners),
              let item = layout.icons.last(where: { !skipped.contains($0.id) })
        else { return nil }
        let others = items.sorted { $0.midX < $1.midX }.filter { $0.id != item.id }
        let toX: Double
        if let next = others.first(where: { $0.midX > layout.anchor.midX }) {
            toX = (layout.anchor.midX + next.midX) / 2
        } else {
            toX = layout.anchor.midX + edgeMargin
        }
        return BarMove(itemID: item.id, fromX: item.midX, toX: toX)
    }

    /// The Visible icons of `owners` outside the Visible zone, left to right,
    /// and the item they go right after. Wait for both separators.
    static func misplaced(_ items: [BarItem], owners: Set<String>) -> (anchor: BarItem, icons: [BarItem])? {
        let ordered = items.sorted { $0.midX < $1.midX }
        let movable = ordered.filter { owners.contains($0.owner) && $0.kind == .icon(.visible) }
        let separators = ordered.filter { $0.kind == .separator }
        guard separators.count == 2, let right = separators.last else { return nil }
        return (right, movable.filter { $0.midX < right.midX })
    }

    /// Past the last item, any point beyond its centre will do.
    private static let edgeMargin: Double = 8

    /// A press only becomes a drag past this distance, so a Cmd-click
    /// reveals nothing.
    static let dragThreshold: Double = 4
}
