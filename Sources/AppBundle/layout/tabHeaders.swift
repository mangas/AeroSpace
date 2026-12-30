import AppKit
import Foundation
import Common

enum TabHeaderMetrics {
    static let height = CGFloat(28)
    static let horizontalPadding = CGFloat(6)
    static let verticalPadding = CGFloat(4)
    static let itemSpacing = CGFloat(6)
    static let cornerRadius = CGFloat(7)
    static let minTabWidth = CGFloat(72)
    static let titleHorizontalInset = CGFloat(10)
    static let closeButtonSize = CGFloat(12)
    static let closeButtonTrailingInset = CGFloat(9)
    static let closeButtonLeadingSpacing = CGFloat(6)
}

struct TabHeaderItem: Identifiable {
    let id: String
    let targetWindow: Window
    let title: String
    let frame: Rect
    let titleFrame: Rect
    let closeButtonFrame: Rect
    let isActive: Bool
}

struct TabHeaderSnapshot: Identifiable {
    let id: ObjectIdentifier
    let headerFrame: Rect
    let items: [TabHeaderItem]

    var activeWindow: Window? { items.first(where: \.isActive)?.targetWindow }

    /// The snapshot can be older than the focus when scroll events come faster than layouts, hence `focused`
    func tab(at offset: Int, from focused: Window?) -> Window? {
        let current = items.firstIndex { $0.targetWindow == focused } ?? items.firstIndex(where: \.isActive)
        return current.flatMap { items.getOrNil(atIndex: $0 + offset)?.targetWindow }
    }
}

@MainActor
final class LayoutContext {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps
    let hideCorner: OptimalHideCorner
    let suppressScrollingPeek: Bool
    var tabHeaderSnapshots: [TabHeaderSnapshot] = []

    init(_ workspace: Workspace) {
        let monitor = workspace.workspaceMonitorInfo
        let monitors = globalUnsortedMonitorInfos
        self.workspace = workspace
        self.hideCorner = monitor.optimalHideCorner(monitors: monitors)
        self.suppressScrollingPeek = monitor.hasMonitorInRightSpillBand(monitors: monitors)
        self.resolvedGaps = ResolvedGaps(gaps: config.gaps, monitor: monitor)
    }
}

@MainActor
final class TabHeaderInteractionState {
    static let shared = TabHeaderInteractionState()

    private var latestInteractionAt: Date = .distantPast
    private var hasPendingGlobalMouseUpSuppression = false
    private let suppressionInterval: TimeInterval = 0.35

    private init() {}

    func markInteraction() {
        latestInteractionAt = .now
        hasPendingGlobalMouseUpSuppression = true
    }

    func consumePendingGlobalMouseRefreshSuppression(now: Date = .now) -> Bool {
        guard hasPendingGlobalMouseUpSuppression else { return false }
        hasPendingGlobalMouseUpSuppression = false
        return latestInteractionAt.distance(to: now) <= suppressionInterval
    }
}

/// Turns scroll wheel events into steps between tabs: 1 is the next tab, -1 the previous one
struct TabHeaderScroll {
    static let preciseThreshold = CGFloat(60)

    private var accumulated = CGFloat(0)

    mutating func step(deltaX: CGFloat, deltaY: CGFloat, isPrecise: Bool, isGestureStart: Bool, isMomentum: Bool) -> Int {
        if isMomentum { return 0 }
        // Positive deltas scroll towards the beginning. macOS has already applied the natural scrolling setting
        let delta = abs(deltaX) > abs(deltaY) ? -deltaX : -deltaY
        if !isPrecise { return delta == 0 ? 0 : (delta > 0 ? 1 : -1) }
        if isGestureStart || accumulated * delta < 0 { accumulated = 0 }
        accumulated += delta
        guard abs(accumulated) >= Self.preciseThreshold else { return 0 }
        defer { accumulated = 0 }
        return accumulated > 0 ? 1 : -1
    }
}

extension TreeNode {
    @MainActor
    func tabHeaderTargetWindow() -> Window? {
        switch nodeCases {
            case .window(let window):
                return window.lifeStatus.isInhabited ? window : nil
            case .tilingContainer:
                return mostRecentInhabitedChild?.tabHeaderTargetWindow()
            case .monitor, .workspacesContainer, .workspace, .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer, .floatingWindowsContainer:
                return nil
        }
    }
}

extension Window {
    var tabHeaderTitle: String {
        let appName = app.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return appName.isEmpty ? "Window \(windowId)" : appName
    }
}
