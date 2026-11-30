import AppKit
import Observation
import SMCore
import SwiftUI

private final class SessionPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

private final class PassiveHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Manages the single unified non-activating floating pet & session panel.
@MainActor final class PanelController: NSObject, NSWindowDelegate {
  let panel: NSPanel
  let preferences = PanelPreferences()
  private let store: SessionStore
  private var collapsedAnchor: PetPanelAnchor?
  private var lastCollapsedSize = CGSize(width: 120, height: 120)
  private var lastMeasuredExpandedSize: CGSize?
  private var lastExpandedState: Bool
  private var isApplyingFrame = false
  private var screensSleeping = false
  private var outsideClickMonitor: Any?
  private var pressMonitor: Any?
  /// The mouse-down of the current press on the panel (nil when it began on a scroller).
  private var pressEvent: NSEvent?
  /// The current press turned into a window drag; its mouse-up must not click what it lands on.
  private var dragged = false
  /// Pointer travel that turns a press into a drag; below it the press stays a click.
  private static let dragThreshold: CGFloat = 4
  private static let screenMargin: CGFloat = 12
  private static let originKey = "desktopPet.origin"

  init(
    store: SessionStore,
    agyQuota: AgyQuotaState,
    jump: @escaping (Session) -> Void,
    jumpByID: @escaping (String) -> Void,
    copy: @escaping (String) -> Void,
    showLog: @escaping () -> Void,
    openSettings: @escaping () -> Void,
    openPetSettings: @escaping () -> Void,
    refreshQuota: @escaping () -> Void
  ) {
    self.store = store
    self.lastExpandedState = false
    panel = SessionPanel(
      contentRect: NSRect(x: 0, y: 0, width: 120, height: 120),
      styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered,
      defer: false)
    super.init()
    panel.isMovableByWindowBackground = false
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.isReleasedWhenClosed = false
    panel.delegate = self
    panel.title = AppInfo.name

    var controllerRef: PanelController?
    let rootView = PanelContent(
      store: store,
      agyQuota: agyQuota,
      preferences: preferences,
      jump: { session in
        if controllerRef?.dragged == false { jump(session) }
      },
      jumpByID: jumpByID,
      copy: copy,
      showLog: showLog,
      openSettings: openSettings,
      openPetSettings: openPetSettings,
      refreshQuota: refreshQuota,
      expand: { controllerRef?.expandUnlessDragged() },
      onExpandedSizeChange: { size in controllerRef?.handleExpandedSizeChange(size) },
      onCollapsedSizeChange: { size in controllerRef?.handleCollapsedSizeChange(size) }
    )
    let hosting = PassiveHostingView(rootView: rootView)
    hosting.sizingOptions = [.intrinsicContentSize]
    panel.contentView = hosting
    controllerRef = self

    initializePosition()
    applyWindowLevel()
    syncVisibility()
    syncFrameForCurrentMode()

    NotificationCenter.default.addObserver(
      self, selector: #selector(screensChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(occlusionChanged),
      name: NSWindow.didChangeOcclusionStateNotification, object: panel)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(screensDidSleep),
      name: NSWorkspace.screensDidSleepNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(screensDidWake),
      name: NSWorkspace.screensDidWakeNotification, object: nil)
    // The panel never takes keyboard focus (it must not steal typing), so "losing focus" means a
    // click anywhere outside it: global monitors only see events aimed at other apps.
    outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.collapseIfExpanded() }
    }
    pressMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    ) { [weak self] event in
      let consumed = MainActor.assumeIsolated { self?.handlePress(event) ?? false }
      return consumed ? nil : event
    }
    observePreferences()
  }

  func update(sessions: [Session]) {
    let next = DesktopPetPolicy.evaluate(sessions: sessions)
    if preferences.summary != next {
      preferences.summary = next
    }
  }

  func show() {
    preferences.visible = true
    panel.orderFrontRegardless()
    syncOcclusionState()
  }

  func syncVisibility() {
    if preferences.visible {
      panel.orderFrontRegardless()
    } else {
      panel.orderOut(nil)
    }
    syncOcclusionState()
  }

  private func syncOcclusionState() {
    let snapshotMode = ProcessInfo.processInfo.environment["SM_SNAPSHOT_DIR"] != nil
    let onScreen = snapshotMode || (preferences.visible && !screensSleeping && panel.occlusionState.contains(.visible))
    if preferences.panelOnScreen != onScreen {
      preferences.panelOnScreen = onScreen
    }
  }

  @objc private func occlusionChanged() {
    syncOcclusionState()
  }

  @objc private func screensDidSleep() {
    screensSleeping = true
    syncOcclusionState()
  }

  @objc private func screensDidWake() {
    screensSleeping = false
    syncOcclusionState()
  }

  func toggleVisible() {
    preferences.visible.toggle()
  }

  func toggleExpanded() {
    if !preferences.visible {
      preferences.visible = true
      preferences.expanded = true
    } else {
      preferences.expanded.toggle()
    }
  }

  func expandUnlessDragged() {
    if !dragged { preferences.expanded = true }
  }

  private func collapseIfExpanded() {
    if preferences.expanded { preferences.expanded = false }
  }

  private func observePreferences() {
    withObservationTracking {
      _ = preferences.visible
      _ = preferences.expanded
      _ = preferences.pinnedToDesktop
      _ = preferences.sizePreset
      _ = preferences.showCollapsedDock
      _ = preferences.quotaExpanded
      applyWindowLevel()
      syncVisibility()
      syncFrameForCurrentMode()
    } onChange: { [weak self] in
      Task { @MainActor in self?.observePreferences() }
    }
  }

  /// Returns true when the event started a window drag (and is consumed).
  private func handlePress(_ event: NSEvent) -> Bool {
    guard event.window === panel else { return false }
    if event.type == .leftMouseDown {
      dragged = false
      let hit = panel.contentView?.hitTest(
        panel.contentView?.convert(event.locationInWindow, from: nil) ?? .zero)
      pressEvent = hit is NSScroller ? nil : event
      return false
    }
    if event.type == .leftMouseUp {
      let wasDragged = dragged
      let hadPress = pressEvent != nil
      pressEvent = nil
      dragged = false
      // SwiftUI buttons in this never-key panel can miss a click while the app is inactive,
      // so clicking anywhere on the collapsed cat/dock expands the panel here.
      if !wasDragged, hadPress, !preferences.expanded {
        preferences.expanded = true
      }
      return false
    }
    guard !dragged, let down = pressEvent else { return false }
    let start = down.locationInWindow
    let now = event.locationInWindow
    guard hypot(now.x - start.x, now.y - start.y) > Self.dragThreshold else { return false }
    dragged = true
    panel.performDrag(with: down)
    return true
  }

  private func applyWindowLevel() {
    if preferences.expanded || !preferences.pinnedToDesktop {
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    } else {
      panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
      panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }
    panel.hasShadow = preferences.expanded
  }

  private func minimumCollapsedSize() -> CGSize {
    let side = preferences.sizePreset.dimension + 12
    return CGSize(width: side, height: side)
  }

  private func fallbackCollapsedSize() -> CGSize {
    let minSize = minimumCollapsedSize()
    guard preferences.showCollapsedDock else { return minSize }
    return CGSize(width: max(minSize.width, 148), height: minSize.height + 27)
  }

  private func initializePosition() {
    let visibleFrame = currentVisibleFrame()
    preferences.maxExpandedHeight = max(260, visibleFrame.height - 2 * Self.screenMargin)
    let initialSize = fallbackCollapsedSize()
    lastCollapsedSize = initialSize
    let origin: CGPoint
    if let saved = UserDefaults.standard.string(forKey: Self.originKey) {
      origin = NSPointFromString(saved)
    } else {
      origin = defaultCollapsedOrigin(size: initialSize, in: visibleFrame)
    }
    let collapsed = PetPanelGeometry.collapsedFrame(
      origin: origin, size: initialSize, in: visibleFrame, margin: Self.screenMargin)
    let anchor = PetPanelGeometry.anchor(for: collapsed, in: visibleFrame)
    collapsedAnchor = anchor
    preferences.anchorEdge = PetPanelGeometry.perchAlignment(for: anchor)
    lastExpandedState = preferences.expanded
    isApplyingFrame = true
    panel.setFrame(collapsed, display: false)
    isApplyingFrame = false
  }

  func syncFrameForCurrentMode() {
    let visibleFrame = currentVisibleFrame()
    let maxHeight = max(260, visibleFrame.height - 2 * Self.screenMargin)
    if preferences.maxExpandedHeight != maxHeight {
      preferences.maxExpandedHeight = maxHeight
    }
    let anchor = currentAnchor(in: visibleFrame)
    let nextEdge = PetPanelGeometry.perchAlignment(for: anchor)
    if preferences.anchorEdge != nextEdge { preferences.anchorEdge = nextEdge }

    if preferences.expanded {
      if let measured = lastMeasuredExpandedSize, measured.height >= 140 {
        let expandedSize = CGSize(
          width: PanelContent.cardWidth,
          height: min(max(140, measured.height), maxHeight))
        let targetFrame = PetPanelGeometry.expandedFrame(
          from: anchor,
          collapsedSize: lastCollapsedSize,
          expandedSize: expandedSize,
          in: visibleFrame,
          margin: Self.screenMargin)
        applyPanelFrame(targetFrame)
      }
    } else {
      let minSize = minimumCollapsedSize()
      let safeCollapsed = CGSize(
        width: max(minSize.width, lastCollapsedSize.width),
        height: max(minSize.height, lastCollapsedSize.height))
      let targetFrame = PetPanelGeometry.collapsedFrame(
        restoring: anchor,
        size: safeCollapsed,
        in: visibleFrame,
        margin: Self.screenMargin)
      applyPanelFrame(targetFrame)
    }
  }

  private func handleExpandedSizeChange(_ size: CGSize) {
    guard preferences.expanded, size.width >= 1, size.height >= 1 else { return }
    let ceilSize = CGSize(width: ceil(size.width), height: ceil(size.height))
    lastMeasuredExpandedSize = ceilSize
    let visibleFrame = currentVisibleFrame()
    let maxHeight = max(260, visibleFrame.height - 2 * Self.screenMargin)
    if preferences.maxExpandedHeight != maxHeight {
      preferences.maxExpandedHeight = maxHeight
    }
    let expandedSize = CGSize(
      width: PanelContent.cardWidth,
      height: min(max(140, ceilSize.height), maxHeight))
    let anchor = currentAnchor(in: visibleFrame)
    let nextEdge = PetPanelGeometry.perchAlignment(for: anchor)
    if preferences.anchorEdge != nextEdge { preferences.anchorEdge = nextEdge }
    let targetFrame = PetPanelGeometry.expandedFrame(
      from: anchor,
      collapsedSize: lastCollapsedSize,
      expandedSize: expandedSize,
      in: visibleFrame,
      margin: Self.screenMargin)
    applyPanelFrame(targetFrame)
  }

  private func handleCollapsedSizeChange(_ size: CGSize) {
    guard !preferences.expanded, size.width >= 1, size.height >= 1 else { return }
    let minSize = minimumCollapsedSize()
    let nextSize = CGSize(
      width: max(minSize.width, ceil(size.width)),
      height: max(minSize.height, ceil(size.height)))
    lastCollapsedSize = nextSize
    let visibleFrame = currentVisibleFrame()
    let anchor = currentAnchor(in: visibleFrame)
    let nextEdge = PetPanelGeometry.perchAlignment(for: anchor)
    if preferences.anchorEdge != nextEdge { preferences.anchorEdge = nextEdge }
    let targetFrame = PetPanelGeometry.collapsedFrame(
      restoring: anchor,
      size: nextSize,
      in: visibleFrame,
      margin: Self.screenMargin)
    applyPanelFrame(targetFrame)
  }

  private func applyPanelFrame(_ targetFrame: NSRect) {
    lastExpandedState = preferences.expanded
    let changed =
      abs(panel.frame.origin.x - targetFrame.origin.x) >= 0.5
      || abs(panel.frame.origin.y - targetFrame.origin.y) >= 0.5
      || abs(panel.frame.width - targetFrame.width) >= 0.5
      || abs(panel.frame.height - targetFrame.height) >= 0.5
    if changed {
      isApplyingFrame = true
      panel.setFrame(targetFrame, display: true)
      panel.invalidateShadow()
      isApplyingFrame = false
      ensureVisible()
    }
  }

  private func currentVisibleFrame() -> CGRect {
    (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
      ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
  }

  private func currentAnchor(in visibleFrame: CGRect) -> PetPanelAnchor {
    if let collapsedAnchor {
      return collapsedAnchor
    }
    let anchor = PetPanelGeometry.anchor(for: panel.frame, in: visibleFrame)
    collapsedAnchor = anchor
    return anchor
  }

  private func defaultCollapsedOrigin(size: CGSize, in visibleFrame: CGRect) -> CGPoint {
    CGPoint(
      x: visibleFrame.maxX - size.width - 28,
      y: visibleFrame.minY + 28)
  }

  @objc private func screensChanged() {
    syncFrameForCurrentMode()
    ensureVisible()
  }

  func ensureVisible() {
    let visible = NSScreen.screens.contains {
      $0.visibleFrame.intersection(panel.frame).width >= min(60, panel.frame.width)
        && $0.visibleFrame.intersection(panel.frame).height >= 30
    }
    if !visible, let screen = NSScreen.main ?? NSScreen.screens.first {
      let frame = screen.visibleFrame
      let origin = defaultCollapsedOrigin(size: panel.frame.size, in: frame)
      isApplyingFrame = true
      panel.setFrameOrigin(origin)
      isApplyingFrame = false
      if !preferences.expanded {
        let anchor = PetPanelGeometry.anchor(for: panel.frame, in: frame)
        collapsedAnchor = anchor
        preferences.anchorEdge = PetPanelGeometry.perchAlignment(for: anchor)
      }
    }
  }

  func windowDidMove(_ notification: Notification) {
    guard !isApplyingFrame else { return }
    let visibleFrame = currentVisibleFrame()
    let anchor: PetPanelAnchor
    if preferences.expanded {
      let hEdge = collapsedAnchor?.horizontalEdge ?? preferences.anchorEdge
      let vEdge =
        collapsedAnchor?.verticalEdge
        ?? (panel.frame.midY >= visibleFrame.midY ? .top : .bottom)
      let collapsedX =
        hEdge == .leading ? panel.frame.minX : panel.frame.maxX - lastCollapsedSize.width
      let collapsedY =
        vEdge == .top ? panel.frame.maxY - lastCollapsedSize.height : panel.frame.minY
      let clampedCollapsed = PetPanelGeometry.collapsedFrame(
        origin: CGPoint(x: collapsedX, y: collapsedY),
        size: lastCollapsedSize,
        in: visibleFrame,
        margin: Self.screenMargin)
      anchor = PetPanelGeometry.anchor(for: clampedCollapsed, in: visibleFrame)
    } else {
      let clampedCollapsed = PetPanelGeometry.collapsedFrame(
        origin: panel.frame.origin,
        size: panel.frame.size,
        in: visibleFrame,
        margin: Self.screenMargin)
      if abs(clampedCollapsed.origin.x - panel.frame.origin.x) >= 0.5
        || abs(clampedCollapsed.origin.y - panel.frame.origin.y) >= 0.5
      {
        isApplyingFrame = true
        panel.setFrameOrigin(clampedCollapsed.origin)
        isApplyingFrame = false
      }
      anchor = PetPanelGeometry.anchor(for: clampedCollapsed, in: visibleFrame)
    }
    collapsedAnchor = anchor
    preferences.anchorEdge = PetPanelGeometry.perchAlignment(for: anchor)
    if ProcessInfo.processInfo.environment["SM_SNAPSHOT_DIR"] == nil {
      UserDefaults.standard.set(NSStringFromPoint(anchor.collapsedOrigin), forKey: Self.originKey)
    }
  }

  /// Debug aid (SM_SNAPSHOT_DIR): renders collapsed, collapsed-pet-only, expanded, expanded-quota,
  /// and tip states to PNGs.
  func writeSnapshots(to directory: URL) {
    let rows = store.sessions.map { s in
      "\(s.id)\tpid=\(s.pid.map(String.init) ?? "-")\tsid=\(s.currentSessionId)\t\(s.state)\t\(s.source)"
        + "\tcwd=\(s.cwd ?? "-")\toutsideTmux=\(s.outsideTmux)\t\(s.terminal)"
    }
    try? (rows.joined(separator: "\n") + "\n").write(
      to: directory.appendingPathComponent("sessions.txt"), atomically: true, encoding: .utf8)

    let wasVisible = preferences.visible
    let wasExpanded = preferences.expanded
    let wasDock = preferences.showCollapsedDock
    let wasQuotaExpanded = preferences.quotaExpanded

    preferences.visible = true
    syncVisibility()

    let cases: [(expanded: Bool, dock: Bool, quota: Bool, filename: String)] = [
      (false, true, false, "panel-collapsed.png"),
      (false, false, false, "panel-collapsed-pet-only.png"),
      (true, true, false, "panel-expanded.png"),
      (true, true, true, "panel-expanded-quota.png"),
    ]

    for item in cases {
      preferences.expanded = item.expanded
      preferences.showCollapsedDock = item.dock
      preferences.quotaExpanded = item.quota
      RunLoop.main.run(until: Date().addingTimeInterval(0.45))
      syncFrameForCurrentMode()
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      capturePanel(to: directory.appendingPathComponent(item.filename))
    }

    if let session = store.sessions.first(where: \.outsideTmux) {
      preferences.expanded = true
      preferences.quotaExpanded = false
      preferences.hover(session.id, tip: session.tips(hooksInstalled: store.claudeHooksInstalled))
      RunLoop.main.run(until: Date().addingTimeInterval(0.45))
      syncFrameForCurrentMode()
      capturePanel(to: directory.appendingPathComponent("panel-tip.png"))
      preferences.hover(session.id, tip: nil)
    }

    preferences.visible = wasVisible
    preferences.expanded = wasExpanded
    preferences.showCollapsedDock = wasDock
    preferences.quotaExpanded = wasQuotaExpanded
    syncVisibility()
    syncFrameForCurrentMode()
  }

  private func capturePanel(to url: URL) {
    guard let view = panel.contentView,
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
  }
}
