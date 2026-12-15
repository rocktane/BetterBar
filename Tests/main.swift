import AppKit

// Minimal runner: `make test`; spacing tests use an isolated preferences domain.
nonisolated(unsafe) var failures = 0
func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { failures += 1; print("FAIL line \(line): \(message)") }
}

func app(_ id: String, path: String = "/Applications/X.app", icons: Int = 1) -> MenuBarApp {
    MenuBarApp(id: id, bundleID: id.hasPrefix("exe:") ? nil : id, name: id, bundlePath: path, iconCount: icons)
}

// MARK: Reveal state

check(RevealState.collapsed.afterClick(option: false) == .hiddenShown, "click reveals Hidden")
check(RevealState.hiddenShown.afterClick(option: false) == .collapsed, "click again conceals")
check(RevealState.collapsed.afterClick(option: true) == .allShown, "option-click reveals all")
check(RevealState.hiddenShown.afterClick(option: true) == .allShown, "option-click from Hidden reveals all")
check(RevealState.allShown.afterClick(option: false) == .collapsed, "click from all conceals")
check(RevealState.allShown.afterClick(option: true) == .collapsed, "option-click from all conceals")
do {
    // However many plain clicks, Always Hidden is never revealed.
    var state = RevealState.collapsed
    for _ in 0..<10 { state = state.afterClick(option: false); check(state != .allShown, "plain clicks never reveal Always Hidden") }
}
check(RevealState.hiddenShown.concealedSections == [.alwaysHidden], "Hidden shown keeps Always Hidden concealed")

// A temporary reveal for arranging must never become the user's toggle state.
let interactionDomain = "com.yohan.betterbar.interaction-tests.\(UUID().uuidString)"
let interactionDefaults = UserDefaults(suiteName: interactionDomain)!
let interaction = SectionController(preferences: Preferences(defaults: interactionDefaults))
interaction.beginHold()
check(!interaction.canPlaceNewIcons, "a user drag never starts automatic placement")
check(interaction.state == .collapsed, "internal hold preserves the user's collapsed state")
interaction.click(option: false)
check(interaction.state == .hiddenShown, "click during hold reveals only Hidden")
interaction.endHold()
check(interaction.canPlaceNewIcons, "an unrestricted bar permits new icon placement again")
check(interaction.state == .hiddenShown, "ending hold preserves the latest click")
interaction.click(option: false)
check(interaction.state == .collapsed, "second click conceals Hidden")
interaction.click(option: true)
interaction.click(option: false)
interaction.click(option: false)
check(interaction.state == .hiddenShown, "after concealing all, next click reveals only Hidden")
interaction.click(option: false, clickCount: 2)
check(interaction.state == .hiddenShown, "second press of a double-click does not toggle Hidden back")
interaction.click(option: true, clickCount: 2)
check(interaction.state == .hiddenShown, "Option on second press does not reveal Always Hidden")
interaction.click(option: false, clickCount: 3)
check(interaction.state == .hiddenShown, "subsequent multi-click presses are ignored")
interaction.click(option: true, clickCount: 1)
check(interaction.state == .allShown, "only an Option single click reveals Always Hidden")
interaction.click(option: true, clickCount: 2)
check(interaction.state == .allShown, "Option double-click does not immediately conceal everything again")
interactionDefaults.removePersistentDomain(forName: interactionDomain)

// MARK: Allow list

let running = [app("com.a"), app("com.h"), app("com.ah"), app("eu.exelban.Stats", icons: 5)]
let assignments: [String: BarSection] = ["com.h": .hidden, "com.ah": .alwaysHidden, "eu.exelban.Stats": .hidden]

let collapsed = RestrictionPlanner.allowList(state: .collapsed, assignments: assignments, running: running, knownBundleIDs: ["com.installed"])
check(collapsed != nil, "collapsed holds a restriction")
check(collapsed?.contains("com.a") == true, "visible app allowed")
check(collapsed?.contains("com.installed") == true, "installed apps pre-allowed")
check(collapsed?.contains("com.apple.controlcenter") == true, "system hosts allowed")
check(collapsed?.contains("com.h") == false && collapsed?.contains("com.ah") == false, "concealed apps excluded")
check(collapsed?.contains("eu.exelban.Stats") == false, "multi-icon app concealed as a whole")

let hiddenShown = RestrictionPlanner.allowList(state: .hiddenShown, assignments: assignments, running: running, knownBundleIDs: [])
check(hiddenShown?.contains("com.h") == true && hiddenShown?.contains("com.ah") == false, "Hidden shown, Always Hidden not")

check(RestrictionPlanner.allowList(state: .allShown, assignments: assignments, running: running, knownBundleIDs: []) == nil, "all shown releases")
check(RestrictionPlanner.allowList(state: .collapsed, assignments: [:], running: running, knownBundleIDs: []) == nil, "nothing assigned, nothing held")
check(RestrictionPlanner.allowList(state: .hiddenShown, assignments: ["com.h": .hidden], running: running, knownBundleIDs: []) == nil,
      "no Always Hidden app running, nothing held while Hidden shown")
check(RestrictionPlanner.allowList(state: .collapsed, assignments: ["com.gone": .hidden], running: running, knownBundleIDs: ["com.gone"]) == nil,
      "concealed app not running, nothing held")
// The separators are concealed with the sections, so that MenuBarAgent
// cannot record them next to each other while the Hidden icons are away.
let own = "com.yohan.betterbar"
let withSeparators = RestrictionPlanner.allowList(state: .collapsed, assignments: assignments, running: running + [app(own)],
                                                  knownBundleIDs: [own], separatorOwner: own)
check(withSeparators?.contains(own) == false, "separators concealed while collapsed, even though running and installed")
check(withSeparators?.contains("com.a") == true, "visible apps still allowed with the separators concealed")
let partiallyRevealed = RestrictionPlanner.allowList(state: .hiddenShown, assignments: assignments,
                                                     running: running + [app(own)], knownBundleIDs: [], separatorOwner: own)
check(partiallyRevealed?.contains(own) == true && partiallyRevealed?.contains("com.h") == true,
      "macOS must record Hidden and its zero-width separators together when only Always Hidden is concealed")
check(partiallyRevealed?.contains("com.ah") == false, "showing the separators never reveals Always Hidden")
check(RestrictionPlanner.allowList(state: .hiddenShown, assignments: assignments, running: [app("com.ah"), app(own)],
                                   knownBundleIDs: [own], separatorOwner: own)?.contains(own) == false,
      "keep both boundaries off the bar while all Hidden apps are absent")
check(RestrictionPlanner.allowList(state: .allShown, assignments: assignments, running: running,
                                   knownBundleIDs: [], separatorOwner: own) == nil, "all shown still releases")
check(RestrictionPlanner.allowList(state: .collapsed, assignments: [:], running: running,
                                   knownBundleIDs: [], separatorOwner: own) == nil,
      "concealing the separators alone never holds a restriction")
let known = RestrictionPlanner.allowList(state: .collapsed, assignments: ["com.h": .hidden], running: running, knownBundleIDs: ["com.h"])
check(known?.contains("com.h") == false, "a known bundle id never overrides concealment")

// MARK: Identity

check(AppIdentity.isIdentifiable(bundleID: "a", bundlePath: "/Applications/A.app"), "/Applications")
check(AppIdentity.isIdentifiable(bundleID: "a", bundlePath: "/Applications/Folder/A.app"), "/Applications sub-folder")
check(!AppIdentity.isIdentifiable(bundleID: "a", bundlePath: NSHomeDirectory() + "/Applications/A.app"), "~/Applications")
check(!AppIdentity.isIdentifiable(bundleID: "a", bundlePath: "/Users/x/code/build/A.app"), "build folder")
check(!AppIdentity.isIdentifiable(bundleID: nil, bundlePath: "/Applications/A.app"), "no bundle id")
check(AppIdentity.key(bundleID: nil, executableName: "tool") == "exe:tool", "key without bundle id")

// MARK: Click classification

for screen in NSScreen.screens {
    let top = NSPoint(x: screen.frame.midX, y: screen.frame.maxY)
    let probe = MenuBarGeometry.probePoints(for: top)?.first
    check(probe == CGPoint(x: top.x, y: MenuBarGeometry.primaryHeight - screen.frame.maxY + 1),
          "top-edge clicks probe inside the menu bar instead of the screen boundary")
    let inside = NSPoint(x: top.x, y: top.y - 12)
    check(MenuBarGeometry.probePoints(for: inside)?.first == CGPoint(x: inside.x, y: MenuBarGeometry.primaryHeight - inside.y),
          "clicks inside the bar keep their actual position")
}

check(ClickClassifier.isEmptySpace([.bar]), "bar is empty")
check(!ClickClassifier.isEmptySpace([.icon]), "icon is not empty")
check(!ClickClassifier.isEmptySpace([.appMenu]), "app menu is not empty")
check(!ClickClassifier.isEmptySpace([.other]), "unknown is not empty")
check(!ClickClassifier.isEmptySpace([.bar, .icon]), "mirrored icon vetoes")
check(ClickClassifier.isEmptySpace([.bar, .other, .bar]), "mirrors agreeing")
check(!ClickClassifier.isEmptySpace([]), "no probe")
let xs = ClickClassifier.mirroredXs(x: 2900, from: (1800, 3000), to: (0, 1800))
check(xs.contains(1700), "right-aligned mirror")
check(xs.contains(1100), "left-aligned mirror")

// MARK: Bar layout

func sep(_ id: String, _ x: Double) -> BarItem { BarItem(id: id, owner: "self", kind: .separator, minX: x - 1, maxX: x + 1) }
func icon(_ id: String, _ x: Double, _ section: BarSection = .visible, owner: String? = nil) -> BarItem {
    BarItem(id: id, owner: owner ?? id, kind: .icon(section), minX: x - 10, maxX: x + 10)
}

check(BarLayout.zone(atX: 100, separatorMidXs: [200, 150]) == .alwaysHidden, "left of both")
check(BarLayout.zone(atX: 170, separatorMidXs: [200, 150]) == .hidden, "between")
check(BarLayout.zone(atX: 250, separatorMidXs: [150, 200]) == .visible, "right of both")
check(BarLayout.zone(atX: 250, separatorMidXs: [150]) == nil, "missing separator")

func position(_ x: CGFloat, _ boundaries: [CGFloat] = [150, 200]) -> BarLayout.DropPosition {
    BarLayout.DropPosition(icon: CGRect(x: x - 10, y: 0, width: 20, height: 24),
                           separators: boundaries.map { CGRect(x: $0 - 4, y: 0, width: 8, height: 24) })
}
check(position(100).section == .alwaysHidden, "left of both separators")
check(position(170).section == .hidden, "between the separators")
check(position(250).section == .visible, "right of both separators")
check(position(100, [150]).section == nil, "missing separator")
check(position(100, [150, 150]).section == nil, "collapsed separator frames cannot confirm a drop")
check(position(149).section == nil, "an icon still crossing a separator cannot confirm a drop")

// The injected reader uses object identity. No real AX reads or interactions.
func testIcon(_ pid: pid_t, capturedAt: TimeInterval = 1) -> PressedIcon {
    PressedIcon(pid: pid, capturedAt: capturedAt, element: AXUIElementCreateApplication(pid))
}
func drop(_ lookup: IconDrop.Lookup) -> IconDrop {
    IconDrop(lookup: lookup, dragStartedAt: 2)
}
func snapshot(_ xs: [String: CGFloat], _ boundaries: [CGFloat] = [150, 200]) -> IconDrop.Snapshot {
    IconDrop.Snapshot(separators: position(0, boundaries).separators, frames: xs.mapValues { position($0).icon })
}
do {
    let first = testIcon(2, capturedAt: 1.035), sibling = testIcon(2)
    var press = MenuBarWatcher.Press(icon: Task { first }, origin: .zero)
    check(!press.beginDrag(at: CGPoint(x: 0.5, y: 0), timestamp: 1.008), "trackpad jitter is not a drag")
    check(press.beginDrag(at: CGPoint(x: 5, y: 0), timestamp: 1.050), "crossing the threshold starts a drag")
    check(!press.beginDrag(at: CGPoint(x: 10, y: 0), timestamp: 1.090), "later motion cannot restart a drag")
    check(press.drop?.dragStartedAt == 1.050, "the capture deadline is threshold crossing, not sub-point motion")
    let drops = [
        drop(Task { try? await Task.sleep(for: .milliseconds(20)); return testIcon(1) }),
        drop(Task { sibling }),
        drop(Task { testIcon(3) }), // unassignable
        press.drop!,
        drop(Task { testIcon(4, capturedAt: 3) }), // another icon now occupies the original point
    ]
    var reads = 0
    let results = await IconDrop.sections(for: drops, appForPID: { pid in
        switch pid {
        case 1: app("a")
        case 2: app("stats", icons: 2)
        case 4: app("neighbour")
        default: nil
        }
    }) { icons in
        check(icons.count == 2 && icons["stats"] === first, "track the last pressed icon after its sibling shifts")
        reads += 1
        switch reads {
        case 1, 2: return snapshot([:], []) // missing separators
        case 3: return snapshot(["stats": 240, "a": 100])
        case 4: return snapshot(["stats": 225, "a": 100]) // both Visible, still moving
        case 5: return snapshot(["stats": 170, "a": 100], [150, 210])
        default: return snapshot(["stats": 170, "a": 100])
        }
    }
    let domain = "com.yohan.betterbar.drop-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    let prefs = Preferences(defaults: defaults)
    prefs.setSection(.hidden, for: app("other"))
    for (app, section) in results { prefs.setSection(section, for: app) }
    let saved = Preferences(defaults: defaults).assignments
    check(reads == 7, "the icon and separators must stop moving before confirmation")
    check(saved == ["a": .alwaysHidden, "stats": .hidden, "other": .hidden],
          "late metadata survives, a late hit is ignored and the last valid drop wins")
    for state: RevealState in [.collapsed, .hiddenShown, .collapsed, .allShown] {
        let allowed = RestrictionPlanner.allowList(state: state, assignments: saved,
            running: [app("a"), app("stats"), app("other"), app("visible")], knownBundleIDs: [])
        check((allowed?.contains("a") ?? true) == (state == .allShown), "Always Hidden follows Option-click")
        check((allowed?.contains("stats") ?? true) == state.isRevealing, "Hidden follows each reveal")
        check(allowed?.contains("visible") ?? true, "Visible stays visible")
    }
    defaults.removePersistentDomain(forName: domain)
}

do {
    let drops = [1, 2, 3].map { pid in drop(Task { testIcon(pid_t(pid)) }) }
    var reads = 0
    let results = await IconDrop.sections(for: drops, appForPID: { app(String($0)) }) { _ in
        reads += 1
        // App 3 is never readable. On the final read app 1 is missing
        // while app 2 has actually moved, invalidating its confirmation.
        if reads == 12 { return snapshot(["2": 220]) }
        return snapshot(["1": 170, "2": 100])
    }
    check(results.count == 1 && results.first?.0.id == "1" && results.first?.1 == .hidden,
          "an AX miss preserves a confirmed drop, a conflicting observation invalidates it")
}

do {
    let drops = [drop(Task { testIcon(1) }), drop(Task { testIcon(2) })]
    var reads = 0
    let results = await IconDrop.sections(for: drops, appForPID: { app(String($0)) }) { _ in
        reads += 1
        if reads <= 2 { return snapshot(["1": 170]) }
        if reads == 3 { return snapshot([:], [185, 200]) }
        return snapshot(["2": 240])
    }
    check(results.count == 1 && results.first?.0.id == "2",
          "a separator shift invalidates a missing icon's confirmation even if the boundary later returns")
}

// macOS persisted the icons while BetterBar was absent. Only the two
// boundaries should move, and only if the apps already form ordered groups.
let drifted = [sep("L", 1372), icon("b", 1384, .alwaysHidden), icon("tg", 1417.5, .hidden),
               sep("R", 1439), icon("shot", 1454, .hidden), icon("v", 1482)]
let hiddenOwners: Set<String> = ["tg", "shot"]
check(BarLayout.separatorMove(drifted, hiddenOwners: hiddenOwners) ==
      BarMove(itemID: "L", fromX: 1372, toX: 1400.75), "restore left boundary without moving Bitwarden")
let leftFixed = [sep("L", 1396)] + drifted.dropFirst()
check(BarLayout.separatorMove(leftFixed, hiddenOwners: hiddenOwners) ==
      BarMove(itemID: "R", fromX: 1439, toX: 1468), "put Shottr back inside by moving only the right boundary")
let aligned = leftFixed.filter { $0.id != "R" } + [sep("R", 1469)]
check(BarLayout.separatorMove(aligned, hiddenOwners: hiddenOwners) == nil, "stable boundaries are left alone")
check(BarLayout.separatorMove(drifted, hiddenOwners: hiddenOwners.union(["missing"])) == nil,
      "do not infer a boundary from a partial inventory")
check(BarLayout.separatorMove(drifted + [icon("mixed", 1443, .alwaysHidden)], hiddenOwners: hiddenOwners) == nil,
      "never reorder interleaved groups")
check(BarLayout.separatorMove([sep("L", 40), sep("R", 40), icon("h", 60, .hidden)], hiddenOwners: ["h"])?.itemID == "R",
      "coincident separators can be detected before expanding them")
let outside = [icon("a", 100, .alwaysHidden), icon("h", 140, .hidden), icon("v", 180)]
check(BarLayout.separatorMove(outside + [sep("L", 40), sep("R", 60)], hiddenOwners: ["h"]) ==
      BarMove(itemID: "R", fromX: 60, toX: 160), "both too far left: move the right handle without crossing the left")
check(BarLayout.separatorMove(outside + [sep("L", 40), sep("R", 160)], hiddenOwners: ["h"]) ==
      BarMove(itemID: "L", fromX: 40, toX: 120), "a later reveal completes an interrupted two-step repair")
check(BarLayout.separatorMove(outside + [sep("L", 220), sep("R", 240)], hiddenOwners: ["h"]) ==
      BarMove(itemID: "L", fromX: 220, toX: 120), "both too far right: move the left handle first")

// New icons: macOS adds them at the far left, in the Always Hidden zone.
let newIcon = [icon("new", 80), sep("L", 150), sep("R", 150), icon("v", 200), icon("w", 230)]
let placement = BarLayout.placementMove(newIcon, owners: ["new"])
check(placement == BarMove(itemID: "new", fromX: 80, toX: 175), "new icon goes right after the separators")
check(BarLayout.placementMove(newIcon, owners: ["v"]) == nil, "an icon already in its zone is not moved")
check(BarLayout.placementMove([icon("h", 80, .hidden), sep("L", 150), sep("R", 200)], owners: ["h"]) == nil,
      "an app with a section is never moved")
check(BarLayout.placementMove(newIcon, owners: ["new"], skipping: ["new"]) == nil, "a stuck icon is given up on")
check(BarLayout.placementMove([icon("new", 80), sep("L", 150)], owners: ["new"]) == nil, "one separator: the bar cannot be read")
// Inserting after a visible neighbour while the separators are concealed
// rewrites the neighbour's distance from the right edge, but not theirs.
let concealedSeps = [icon("new", 80), icon("v", 200), icon("w", 230)]
check(BarLayout.placementMove(concealedSeps, owners: ["new"]) == nil,
      "never drag past a visible neighbour while both separators are concealed")
check(BarLayout.misplaced(concealedSeps, owners: ["new"]) == nil,
      "an unplaced icon remains eligible on reveal")
let hiddenShownBar = [icon("new", 80), icon("h", 120, .hidden), icon("u", 150), icon("v", 200)]
check(BarLayout.placementMove(hiddenShownBar, owners: ["new"]) == nil,
      "missing separator frames must not trigger a drag across Hidden")
check(BarLayout.placementMove([icon("v", 100), icon("new", 200)], owners: ["new"]) == nil,
      "separators concealed: already right of a Visible icon")
check(BarLayout.placementMove([icon("new", 80), icon("h", 120, .hidden)], owners: ["new"]) == nil,
      "separators concealed, no Visible icon to anchor to")
check(BarLayout.misplaced([icon("new", 80), icon("h", 120, .hidden)], owners: ["new"]) == nil,
      "no anchor: the bar cannot tell, the app is not recorded as placed")
check(BarLayout.misplaced([icon("new", 80), sep("L", 150)], owners: ["new"]) == nil,
      "one separator read: the bar cannot tell")
check(BarLayout.misplaced([sep("L", 150), sep("R", 150), icon("new", 175)], owners: ["new"])?.icons.isEmpty == true,
      "already in the Visible zone: known and in place")
check(BarLayout.placementMove([icon("new", 80), sep("L", 150), sep("R", 160)], owners: ["new"])?.toX == 168,
      "no icon after the separators")
let twoNew = [icon("n1", 60, owner: "multi"), icon("n2", 90, owner: "multi"), sep("L", 150), sep("R", 170), icon("v", 210)]
check(BarLayout.placementMove(twoNew, owners: ["multi"])?.itemID == "n2", "rightmost icon first keeps an app's order")

// MARK: Placement memory (isolated domain)

let placedDomain = "com.yohan.betterbar.placed-tests.\(UUID().uuidString)"
let placedDefaults = UserDefaults(suiteName: placedDomain)!
let placedPrefs = Preferences(defaults: placedDefaults)
placedPrefs.markPlaced(["com.a"])
placedPrefs.setSection(.hidden, for: app("com.b"))
check(Preferences(defaults: placedDefaults).placedApps == ["com.a", "com.b"], "placed apps persist, a Cmd-drop places")
placedDefaults.removePersistentDomain(forName: placedDomain)

// MARK: Reveal pacing

check(RestrictionPlanner.conceals(from: nil, to: ["a"]), "restricting an unrestricted bar conceals")
check(!RestrictionPlanner.conceals(from: ["a"], to: nil), "releasing conceals nothing")
check(RestrictionPlanner.reveals(from: ["a"], to: nil), "releasing reveals")
check(RestrictionPlanner.conceals(from: ["a", "b"], to: ["a"]), "dropping an app conceals it")
check(!RestrictionPlanner.reveals(from: ["a", "b"], to: ["a"]), "dropping an app reveals nothing")
check(RestrictionPlanner.reveals(from: ["a"], to: ["a", "b"]), "allowing an app reveals it")
check(!RestrictionPlanner.conceals(from: ["a"], to: ["a"]) && !RestrictionPlanner.reveals(from: ["a"], to: ["a"]), "same list")

// MARK: Auto-hide

let t0 = Date()
var clock = AutoHideClock(delay: 5, now: t0)
check(!clock.tick(busy: true, now: t0 + 10), "busy never hides")
check(!clock.tick(busy: false, now: t0 + 14), "4 s away")
check(clock.tick(busy: false, now: t0 + 15), "5 s away hides")
var never = AutoHideClock(delay: nil, now: t0)
check(!never.tick(busy: false, now: t0 + 3600), "disabled never hides")

// Use the same window classifier as the live auto-hide timer.
let menuBars = [CGRect(x: 0, y: 0, width: 1800, height: 39)]
var menuWindow: [String: Any] = [
    kCGWindowLayer as String: Int(CGWindowLevelForKey(.mainMenuWindow)),
    kCGWindowOwnerPID as String: pid_t(123),
    kCGWindowOwnerName as String: "Example",
    kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1800, height: 39).dictionaryRepresentation,
]
check(!MenuBarGeometry.isIconMenuWindow(menuWindow, ownPID: 456, menuBars: menuBars), "the menu bar itself must not block auto-hide")
// Itsycal's actual popover uses the main-menu level (24), just below
// the menu bar: rejecting that entire level hides icons during its use.
menuWindow[kCGWindowBounds as String] = CGRect(x: 1495, y: 41, width: 212, height: 878).dictionaryRepresentation
check(MenuBarGeometry.isIconMenuWindow(menuWindow, ownPID: 456, menuBars: menuBars), "menu-level popover pauses auto-hide")
menuWindow[kCGWindowLayer as String] = Int(CGWindowLevelForKey(.popUpMenuWindow))
check(MenuBarGeometry.isIconMenuWindow(menuWindow, ownPID: 456, menuBars: menuBars), "open icon menu pauses auto-hide")
var menuClock = AutoHideClock(delay: 5, now: t0)
check(!menuClock.tick(busy: true, now: t0 + 20), "open menu keeps icons shown")
check(!menuClock.tick(busy: false, now: t0 + 24.9), "wait full delay after menu closes")
check(menuClock.tick(busy: false, now: t0 + 25), "hide five seconds after menu closes")
menuWindow[kCGWindowAlpha as String] = 0.0
check(!MenuBarGeometry.isIconMenuWindow(menuWindow, ownPID: 456, menuBars: menuBars), "invisible menu cannot block auto-hide")
menuWindow[kCGWindowAlpha as String] = 1.0
menuWindow[kCGWindowBounds as String] = CGRect(x: 1900, y: 39, width: 200, height: 300).dictionaryRepresentation
check(!MenuBarGeometry.isIconMenuWindow(menuWindow, ownPID: 456, menuBars: menuBars), "window outside display cannot block auto-hide")

// MARK: System spacing (isolated domain, never global preferences)

let spacingDomain = "com.yohan.betterbar.spacing-tests.\(UUID().uuidString)" as CFString
let spacingKeys = ["NSStatusItemSpacing", "NSStatusItemSelectionPadding"]
@MainActor
func spacingPreference(_ key: String, host: CFString = kCFPreferencesCurrentHost) -> Any? {
    CFPreferencesCopyValue(key as CFString, spacingDomain, kCFPreferencesCurrentUser, host)
}
@MainActor
func setSpacingPreference(_ key: String, value: Int, host: CFString) {
    CFPreferencesSetValue(key as CFString, NSNumber(value: value), spacingDomain, kCFPreferencesCurrentUser, host)
    CFPreferencesSynchronize(spacingDomain, kCFPreferencesCurrentUser, host)
}
let spacing = MenuBarSpacing(domain: spacingDomain)
check(spacing.value == 16 && !spacing.hasOverride && !spacing.hasChanges, "fresh spacing uses Apple defaults")
check(spacingKeys.allSatisfy { spacingPreference($0) == nil }, "reading spacing does not write overrides")
spacing.value = 8
check(spacingKeys.allSatisfy { spacingPreference($0) == nil }, "moving the slider does not write before Apply")
do {
    try spacing.apply()
    check(spacingKeys.allSatisfy { (spacingPreference($0) as? NSNumber)?.intValue == 8 }, "Apply persists both system preferences")
    let reopened = MenuBarSpacing(domain: spacingDomain)
    check(reopened.value == 8 && reopened.hasOverride && !reopened.hasChanges, "reopening reads existing spacing")
    spacing.value = 0
    try spacing.apply()
    check(spacingKeys.allSatisfy { (spacingPreference($0) as? NSNumber)?.intValue == 0 }, "minimum spacing is saved as zero, not removed")
    spacing.value = 32
    try spacing.apply()
    check(spacingKeys.allSatisfy { (spacingPreference($0) as? NSNumber)?.intValue == 32 }, "spacing can increase")
    setSpacingPreference("NSStatusItemSpacing", value: 12, host: kCFPreferencesAnyHost)
    setSpacingPreference("unrelated", value: 42, host: kCFPreferencesAnyHost)
    try spacing.reset()
    check(spacing.value == 16 && !spacing.hasOverride && !spacing.hasChanges, "Reset returns the UI to Apple defaults")
    check(spacingKeys.allSatisfy { spacingPreference($0) == nil && spacingPreference($0, host: kCFPreferencesAnyHost) == nil }, "Reset removes overrides in both scopes")
    check((spacingPreference("unrelated", host: kCFPreferencesAnyHost) as? NSNumber)?.intValue == 42, "Reset preserves unrelated preferences")
    setSpacingPreference("NSStatusItemSpacing", value: 6, host: kCFPreferencesAnyHost)
    let inherited = MenuBarSpacing(domain: spacingDomain)
    check(inherited.value == 6, "existing all-host settings are displayed")
    inherited.value = 16
    try inherited.apply()
    check(spacingKeys.allSatisfy { spacingPreference($0) == nil && spacingPreference($0, host: kCFPreferencesAnyHost) == nil }, "applying the Apple value removes overrides")
} catch {
    check(false, "spacing persistence failed: \(error)")
}
for host in [kCFPreferencesCurrentHost, kCFPreferencesAnyHost] {
    for key in spacingKeys + ["unrelated"] {
        CFPreferencesSetValue(key as CFString, nil, spacingDomain, kCFPreferencesCurrentUser, host)
    }
    CFPreferencesSynchronize(spacingDomain, kCFPreferencesCurrentUser, host)
}

// MARK: Assertion tracker

do {
    // A rejected activation keeps the previous restriction held.
    var t = AssertionTracker()
    t.requested(1, allowing: ["a"])
    check(t.activated(1, succeeded: true).invalidate.isEmpty, "first confirmed")
    t.requested(2, allowing: ["a", "b"])
    check(t.live == [1, 2], "old one held while the new one activates")
    let r = t.activated(2, succeeded: false)
    check(r.invalidate == [2] && r.latestFailed, "failed latest is reported")
    check(t.confirmed == 1 && t.isActive && t.allowed == ["a"], "previous restriction still held")
}
do {
    // A superseded request failing late changes nothing.
    var t = AssertionTracker()
    t.requested(1, allowing: ["a"]); _ = t.activated(1, succeeded: true)
    t.requested(2, allowing: ["b"]); t.requested(3, allowing: ["c"])
    let late = t.activated(2, succeeded: false)
    check(late.invalidate == [2] && !late.latestFailed, "stale failure ignored")
    check(t.live == [1, 3] && t.allowed == ["c"], "confirmed and latest kept")
    check(Set(t.activated(3, succeeded: true).invalidate) == [1], "older dropped once latest confirmed")
    check(t.live == [3], "only the latest remains")
}
do {
    // Nothing confirmed yet: a superseded success keeps the bar restricted.
    var t = AssertionTracker()
    t.requested(1, allowing: ["a"]); t.requested(2, allowing: ["b"])
    check(t.activated(1, succeeded: true).invalidate.isEmpty, "superseded kept while nothing confirmed")
    check(t.activated(2, succeeded: false).latestFailed, "latest failure reported")
    check(t.live.contains(1), "bar still restricted after the latest fails")
    check(!t.release().isEmpty && t.live.isEmpty && !t.isActive, "release drops everything")
}

print(failures == 0 ? "All tests passed" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
