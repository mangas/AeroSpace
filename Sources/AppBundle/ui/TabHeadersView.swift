import AppKit
import SwiftUI

@MainActor
final class TabHeadersPanel: NSPanelHud {
    private let hostingView: NSHostingView<TabHeaderStripView>
    private var snapshot: TabHeaderSnapshot
    private var scroll = TabHeaderScroll()

    init(snapshot: TabHeaderSnapshot) {
        self.snapshot = snapshot
        self.hostingView = NSHostingView(rootView: TabHeaderStripView(snapshot: snapshot))
        super.init()
        self.level = .normal
        self.ignoresMouseEvents = false
        self.hasShadow = false
        self.backgroundColor = .clear
        self.isOpaque = false
        self.contentView = hostingView
    }

    func update(snapshot: TabHeaderSnapshot) {
        self.snapshot = snapshot
        hostingView.rootView = TabHeaderStripView(snapshot: snapshot)
        hostingView.frame = NSRect(origin: .zero, size: snapshot.headerFrame.size)
        setFrame(snapshot.headerFrame.nsRect, display: true)
        orderAboveActiveWindow()
    }

    private func orderAboveActiveWindow() {
        let activeWindowId = snapshot.activeWindow.flatMap { $0.macAppUnsafe.nativeWindowId(of: $0.windowId) } ?? 0
        // macOS puts the panel in front of all windows if the window it's ordered relative to is off screen
        if isVisible && !isOnScreen(activeWindowId) { return }
        order(.above, relativeTo: Int(activeWindowId))
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel {
            let step = scroll.step(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                isPrecise: event.hasPreciseScrollingDeltas,
                isGestureStart: event.phase.contains(.began),
                isMomentum: !event.momentumPhase.isEmpty,
            )
            if step != 0 {
                focusTab { [snapshot] in snapshot.tab(at: step, from: globalFocus.windowOrNil) }
            }
            return
        }
        super.sendEvent(event)
        // A click may raise the panel above floating windows
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { orderAboveActiveWindow() }
    }
}

@MainActor
final class TabHeadersPanelController {
    static let shared = TabHeadersPanelController()

    private var panels: [ObjectIdentifier: TabHeadersPanel] = [:]

    private init() {}

    func refresh(with snapshots: [TabHeaderSnapshot]) {
        let nextIds = Set(snapshots.map(\.id))
        for (id, panel) in panels where !nextIds.contains(id) {
            panel.close()
            panels.removeValue(forKey: id)
        }
        for snapshot in snapshots {
            let panel: TabHeadersPanel
            if let existing = panels[snapshot.id] {
                panel = existing
            } else {
                panel = TabHeadersPanel(snapshot: snapshot)
                panels[snapshot.id] = panel
            }
            panel.update(snapshot: snapshot)
        }
    }

    func closeAll() {
        for (_, panel) in panels {
            panel.close()
        }
        panels = [:]
    }
}

private func isOnScreen(_ windowId: CGWindowID) -> Bool {
    let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowId) as? [[CFString: Any]]
    return info?.first?[kCGWindowIsOnscreen] as? Bool == true
}

@MainActor
private func focusTab(_ target: @escaping @MainActor () -> Window?) {
    Task.startUnstructured { @MainActor in
        guard let token: RunSessionGuard = .isServerEnabled else { return }
        try await runLightSession(.menuBarButton, token) {
            guard let window = target(), globalFocus.windowOrNil != window else { return }
            _ = window.focusWindow()
        }
    }
}

private struct TabHeaderStripView: View {
    let snapshot: TabHeaderSnapshot

    var body: some View {
        ZStack(alignment: .topLeading) {
            background
            ForEach(snapshot.items) { item in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: TabHeaderMetrics.cornerRadius, style: .continuous)
                        .fill(item.isActive ? AnyShapeStyle(Color.accentColor.opacity(0.5)) : AnyShapeStyle(.quaternary))

                    Text(item.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .font(.system(size: 12, weight: item.isActive ? .semibold : .regular))
                        .foregroundStyle(item.isActive ? .primary : .secondary)
                        .padding(.leading, TabHeaderMetrics.titleHorizontalInset)
                        .padding(.trailing, TabHeaderMetrics.titleHorizontalInset)
                        .frame(
                            width: item.titleFrame.width,
                            height: item.titleFrame.height,
                            alignment: .leading,
                        )
                        .offset(
                            x: item.titleFrame.topLeftX - item.frame.topLeftX,
                            y: item.titleFrame.topLeftY - item.frame.topLeftY,
                        )

                    Button {
                        activate(item.targetWindow)
                    } label: {
                        Rectangle()
                            .fill(Color.white.opacity(0.001))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: item.frame.width, height: item.frame.height)

                    Button {
                        close(item.targetWindow)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(item.isActive ? .primary : .secondary)
                            .frame(width: item.closeButtonFrame.width, height: item.closeButtonFrame.height)
                            .background(
                                Circle()
                                    .fill(.quaternary.opacity(item.isActive ? 1 : 0)),
                            )
                    }
                    .buttonStyle(.plain)
                    .offset(
                        x: item.closeButtonFrame.topLeftX - item.frame.topLeftX,
                        y: item.closeButtonFrame.topLeftY - item.frame.topLeftY,
                    )
                }
                .frame(width: item.frame.width, height: item.frame.height, alignment: .topLeading)
                .offset(x: item.frame.topLeftX, y: item.frame.topLeftY)
            }
        }
        .frame(width: snapshot.headerFrame.width, height: snapshot.headerFrame.height, alignment: .topLeading)
    }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: TabHeaderMetrics.cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
        }
    }

    private func activate(_ window: Window) {
        TabHeaderInteractionState.shared.markInteraction()
        focusTab { window }
    }

    private func close(_ window: Window) {
        Task.startUnstructured { @MainActor in
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            TabHeaderInteractionState.shared.markInteraction()
            try await runLightSession(.menuBarButton, token) {
                window.closeAxWindow()
            }
        }
    }
}
