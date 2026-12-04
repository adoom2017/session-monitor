import AppKit
import SMCore
import SwiftUI

/// Preset dimensions for the collapsed desktop pet.
enum PetSizePreset: String, CaseIterable, Identifiable, Sendable {
  case small
  case medium
  case large

  var id: String { rawValue }

  var dimension: CGFloat {
    switch self {
    case .small: 72
    case .medium: 96
    case .large: 128
    }
  }

  var displayName: String {
    switch self {
    case .small: "小"
    case .medium: "中"
    case .large: "大"
    }
  }
}

/// Loads all custom per-state sprite frames off the main actor.
func loadAllCustomPetFrames() async -> [DesktopPetState: [CatSpriteFrame]] {
  let home =
    ProcessInfo.processInfo.environment["SM_HOME"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    } ?? FileManager.default.homeDirectoryForCurrentUser
  return await Task.detached(priority: .utility) {
    var loaded: [DesktopPetState: [CatSpriteFrame]] = [:]
    for state in DesktopPetState.allCases {
      if let frames = try? PetAssetStore.loadFrames(for: state, home: home), !frames.isEmpty {
        loaded[state] = frames.map { CatSpriteFrame(image: $0.image, duration: $0.duration) }
      }
    }
    return loaded
  }.value
}

extension DesktopPetState {
  var catPose: CatPetPose {
    switch self {
    case .running: .running
    case .resting: .resting
    case .waitingInteraction: .waitingInteraction
    }
  }

  var accentColor: Color {
    switch self {
    case .running: Theme.green
    case .resting: Theme.idle
    case .waitingInteraction: Theme.orange
    }
  }
}

@MainActor @Observable final class PanelPreferences {
  private let persistDefaults = ProcessInfo.processInfo.environment["SM_SNAPSHOT_DIR"] == nil

  var visible: Bool {
    didSet { if persistDefaults { UserDefaults.standard.set(visible, forKey: "desktopPet.visible") } }
  }
  var expanded: Bool {
    didSet { if persistDefaults { UserDefaults.standard.set(expanded, forKey: "panelExpanded") } }
  }
  var showCollapsedDock: Bool {
    didSet {
      if persistDefaults {
        UserDefaults.standard.set(showCollapsedDock, forKey: "panel.showCollapsedDock")
      }
    }
  }
  var pinnedToDesktop: Bool {
    didSet {
      if persistDefaults {
        UserDefaults.standard.set(pinnedToDesktop, forKey: "desktopPet.pinnedToDesktop")
      }
    }
  }
  var sizePreset: PetSizePreset {
    didSet {
      if persistDefaults {
        UserDefaults.standard.set(sizePreset.rawValue, forKey: "desktopPet.size")
      }
    }
  }
  var quotaExpanded: Bool {
    didSet {
      if persistDefaults {
        UserDefaults.standard.set(quotaExpanded, forKey: "panel.quotaExpanded")
      }
    }
  }
  var customRevision: Int = 0
  var summary = DesktopPetSummary(
    state: .resting, waitingCount: 0, runningCount: 0, activeCount: 0, targetSessionID: nil)
  var anchorEdge: SMCore.HorizontalEdge = .trailing
  var maxExpandedHeight: CGFloat = 760
  var panelOnScreen: Bool = true
  /// Tip of the row under the mouse, shown in the panel's tip bar (tooltips never appear in this
  /// non-activating panel, so hover tips are drawn by the panel itself).
  var hoverTip: (owner: String, text: String, symbol: String)?

  init() {
    visible = UserDefaults.standard.object(forKey: "desktopPet.visible") as? Bool ?? true
    expanded = UserDefaults.standard.object(forKey: "panelExpanded") as? Bool ?? false
    showCollapsedDock =
      UserDefaults.standard.object(forKey: "panel.showCollapsedDock") as? Bool ?? true
    pinnedToDesktop = UserDefaults.standard.bool(forKey: "desktopPet.pinnedToDesktop")
    if let raw = UserDefaults.standard.string(forKey: "desktopPet.size"),
      let preset = PetSizePreset(rawValue: raw)
    {
      sizePreset = preset
    } else {
      sizePreset = .medium
    }
    quotaExpanded = UserDefaults.standard.bool(forKey: "panel.quotaExpanded")
  }

  func hover(_ owner: String, tip: String?, symbol: String = "lightbulb.fill") {
    if let tip {
      hoverTip = (owner, tip, symbol)
    } else if hoverTip?.owner == owner {
      hoverTip = nil  // only the row that set it may clear it (exit/enter order is not guaranteed)
    }
  }
}

/// Mouse enter/exit that works while the app is inactive and the panel is not key: SwiftUI's
/// hover and `.help` tooltips depend on an active window, which this panel never is. The view
/// never takes clicks (hitTest → nil).
struct HoverReporter: NSViewRepresentable {
  let onChange: (Bool) -> Void
  func makeNSView(context: Context) -> TrackingView { TrackingView(onChange: onChange) }
  func updateNSView(_ view: TrackingView, context: Context) { view.onChange = onChange }

  final class TrackingView: NSView {
    var onChange: (Bool) -> Void
    init(onChange: @escaping (Bool) -> Void) {
      self.onChange = onChange
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
          owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onChange(true) }
    override func mouseExited(with event: NSEvent) { onChange(false) }
  }
}

/// Amber marker for sessions outside tmux; the explanation appears in the tip bar on hover.
struct OutsideTmuxBadge: View {
  var body: some View {
    Tag(text: "非 tmux", symbol: "lightbulb.fill", color: Theme.orange)
      .accessibilityLabel("提示：未在 tmux 中运行")
  }
}

struct TipBar: View {
  let text: String
  var symbol = "lightbulb.fill"
  /// Hints are orange; plain information (usage) is blue.
  private var tint: Color { symbol == "lightbulb.fill" ? Theme.orange : Theme.blue }
  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: symbol).foregroundStyle(tint)
      Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    // Solid, not a material: the rows underneath must not show through the text.
    .background(
      RoundedRectangle(cornerRadius: Theme.radiusMedium).fill(Theme.canvasRaised)
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusMedium).fill(tint.opacity(0.10)))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4))
    .overlay(RoundedRectangle(cornerRadius: Theme.radiusMedium).strokeBorder(tint.opacity(0.4)))
    .padding(8)
    .allowsHitTesting(false)
  }
}

extension Session {
  var stateLabel: String {
    switch state {
    case .working: "工作中"
    case .needsPermission: "需要授权"
    case .needsInput: "等待输入"
    case .done where unread: "已完成"
    case .done, .idle: "空闲"
    case .ended: "已结束"
    case .unknown: "未知状态：\(rawStatus ?? "unknown")"
    }
  }
  var stateColor: Color {
    switch state {
    case .needsPermission: Theme.orange
    case .needsInput: Theme.yellow
    case .done where unread: Theme.blue
    case .working: Theme.green
    default: Theme.idle
    }
  }
  var detail: String {
    switch state {
    case .working:
      if runningSubagents > 0 {
        let label = "子代理 \(runningSubagents)"
        return currentTool.map { "\(label) · \($0)" } ?? "\(label) 运行中"
      }
      return currentTool ?? "正在处理"
    case .needsPermission, .needsInput: return attentionMessage ?? stateLabel
    case .done:
      if runningSubagents > 0 {
        return "已完成（后台子代理 \(runningSubagents) 个运行中）"
      } else {
        return "\(stateLabel)：\(lastAssistantSnippet ?? "")"
      }
    default: return stateLabel
    }
  }
}

extension Session {
  /// A terminal session without a tmux pane: jumps rely on tty/directory matching, and closing
  /// its tab ends it for good. Codex desktop threads are not terminal sessions.
  var outsideTmux: Bool {
    state != .ended && terminal.tmuxPane == nil
      && terminal.termProgram != CodexSource.desktopProgram
  }

  /// Notes shown in the tip bar when hovering this row.
  func tips(hooksInstalled: Bool?) -> String {
    var notes: [String] = []
    if source == .sessionFileOnly {
      notes.append(
        hooksInstalled == true
          ? "hook 已安装；这个会话自 \(AppInfo.name) 启动后还没有新事件，暂按会话文件显示忙/闲，下一次活动后改由 hook 驱动。"
          : "未接入 hook：仅根据会话文件显示忙/闲，无法判断权限等待。")
    }
    if source == .processScan {
      switch kind {
      case .pi: notes.append("从运行中的 Pi 进程发现，尚未收到它的扩展事件；下一次活动后实时更新。")
      case .agy: notes.append("从运行中的 Antigravity CLI 进程发现，尚未收到它的 hook 事件；下一次活动后实时更新。")
      default: notes.append("从运行中的 Codex 进程发现，尚未收到它的 hook 事件；忙/闲来自 Codex 会话记录。")
      }
    }
    if state == .needsPermission { notes.append("若已在终端拒绝权限，状态会在下一次输入后更新。") }
    if outsideTmux { notes.append(Self.outsideTmuxTip) }
    return notes.joined(separator: "\n")
  }

  static let outsideTmuxTip =
    "未在 tmux 中运行：跳转只能按终端/目录匹配，可能不精确；关闭这个标签页或窗口后会话就结束了，"
    + "无法像 tmux 那样重新打开（tmux 会话关掉标签页后仍在后台，可新开标签页接回）。建议用 tmux 启动。"
}

extension Session {
  /// Shape encodes state as well as color, so states stay distinguishable at a glance.
  var stateSymbol: String {
    switch state {
    case .needsPermission: "exclamationmark.circle.fill"
    case .needsInput: "questionmark.circle.fill"
    case .done where unread: "checkmark.circle.fill"
    case .done, .idle: "moon.circle.fill"
    case .working: "ellipsis.circle.fill"
    case .ended: "xmark.circle"
    case .unknown: "circle.dashed"
    }
  }
}

struct StateDot: View {
  let session: Session
  var size: CGFloat = 20
  var panelOnScreen: Bool = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pulse = false
  private var animated: Bool {
    !reduceMotion && panelOnScreen && [.working, .needsPermission].contains(session.state)
  }
  var body: some View {
    Image(systemName: session.stateSymbol)
      .font(.system(size: size, weight: .semibold))
      .symbolRenderingMode(.palette)
      .foregroundStyle(.white, session.stateColor)
      .shadow(color: session.state == .ended ? .clear : session.stateColor.opacity(0.55), radius: 5)
      .frame(width: size + 2, height: size + 2)
      .opacity(session.state == .ended ? 0.45 : (animated && pulse ? 0.5 : 1))
      .animation(
        animated ? .easeInOut(duration: 1.0).repeatForever(autoreverses: true) : nil, value: pulse
      )
      .onAppear { pulse = animated }
      .onChange(of: animated) { _, enabled in pulse = enabled }
      .accessibilityHidden(true)
  }
}

/// Distinguishes Claude, Codex and Pi sessions in a mixed list.
struct AgentBadge: View {
  let kind: AgentKind
  var body: some View {
    Tag(text: kind.displayName, color: Theme.agent(kind))
  }
}

struct SessionRow: View {
  let session: Session
  let now: Date
  let store: SessionStore
  let jump: (Session) -> Void
  let copy: (String) -> Void
  let preferences: PanelPreferences
  @State private var shake = 0.0
  @State private var hovering = false
  static let height: CGFloat = 58

  private var rowHelp: String { session.tips(hooksInstalled: store.claudeHooksInstalled) }



  private var duration: String {
    let minutes = max(0, Int(now.timeIntervalSince(session.stateSince) / 60))
    if minutes == 0 { return "<1m" }
    if minutes < 60 { return "\(minutes)m" }
    return "\(minutes / 60)h\(minutes % 60)m"
  }

  var body: some View {
    Button {
      jump(session)
    } label: {
      HStack(alignment: .top, spacing: 10) {
        StateDot(session: session, panelOnScreen: preferences.panelOnScreen).padding(.top, 2)
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(session.displayName).font(.system(.body, design: .default, weight: .semibold))
              .lineLimit(1)
            AgentBadge(kind: session.kind)
            if session.outsideTmux { OutsideTmuxBadge() }
            Spacer(minLength: 6)
            Text(duration).font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
          }
          HStack(spacing: 6) {
            Text("\(session.projectName) · \(session.detail)").font(.caption).foregroundStyle(
              Theme.textSecondary
            ).lineLimit(1)
            if let usage = session.usage {
              Spacer(minLength: 0)
              UsageBadge(usage: usage)
                .background(
                  HoverReporter { inside in
                    preferences.hover(session.id + "#usage", tip: inside ? usage.tip : nil, symbol: "chart.bar.fill")
                  })
            }
          }
        }
      }
      .padding(.horizontal, 14).padding(.vertical, 10)
      .frame(height: SessionRow.height)
      .background(
        HoverReporter { hovering in
          self.hovering = hovering
          preferences.hover(session.id, tip: hovering && !rowHelp.isEmpty ? rowHelp : nil)
        })
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: Theme.radiusMedium, style: .continuous)
          .fill(hovering ? Theme.fill : .clear)
          .padding(.horizontal, 6)
      )
      .animation(Theme.motion, value: hovering)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .modifier(RowShake(progress: shake))
    .onChange(of: store.jumpFailureToken) { _, _ in
      if store.failedJump == session.id { withAnimation(.linear(duration: 0.35)) { shake += 1 } }
    }
    .contextMenu {
      Button("跳转") { jump(session) }
      Button("标为已读") { store.markRead(session.id) }
      Button("复制 cwd") { if let cwd = session.cwd { copy(cwd) } }.disabled(session.cwd == nil)
      Button("复制 session id") { copy(session.currentSessionId) }
      Divider()
      Button("从列表移除", role: .destructive) { store.remove(session.id) }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      "\(session.displayName)，\(session.stateLabel)，\(session.detail)，\(duration)"
    )
    .accessibilityHint("跳转到此会话")
  }
}

private struct RowShake: GeometryEffect {
  var progress: Double
  var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }
  func effectValue(size: CGSize) -> ProjectionTransform {
    ProjectionTransform(CGAffineTransform(translationX: 5 * sin(progress * .pi * 8), y: 0))
  }
}

extension SessionStore {
  /// Collapsed-capsule groups, in priority order. Shared with PanelController for sizing.
  var capsuleCounts: [(String, Int, Color)] {
    let sessions = self.sessions
    return [
      (
        "需要介入", sessions.filter { [.needsPermission, .needsInput].contains($0.state) }.count,
        Theme.orange
      ),
      ("完成未读", sessions.filter { $0.state == .done && $0.unread }.count, Theme.blue),
      ("工作中", sessions.filter { $0.state == .working }.count, Theme.green),
      (
        "空闲",
        sessions.filter {
          $0.state == .idle || $0.state == .unknown || ($0.state == .done && !$0.unread)
        }.count, Theme.idle
      ),
    ]
  }
}

struct PanelContent: View {
  let store: SessionStore
  let agyQuota: AgyQuotaState
  @Bindable var preferences: PanelPreferences
  let jump: (Session) -> Void
  let jumpByID: (String) -> Void
  let copy: (String) -> Void
  let showLog: () -> Void
  let openSettings: () -> Void
  let openPetSettings: () -> Void
  let refreshQuota: () -> Void
  /// Expands unless the press ended a drag of the panel.
  let expand: () -> Void
  let onExpandedSizeChange: (CGSize) -> Void
  let onCollapsedSizeChange: (CGSize) -> Void
  @State private var customFrames: [DesktopPetState: [CatSpriteFrame]] = [:]
  @State private var hoveringCollapsed = false
  @State private var headerHeight: CGFloat = 56
  @State private var footerHeight: CGFloat = 44
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  static let cardWidth: CGFloat = 360
  static let perchedPetSize: CGFloat = 64
  static let perchTopInset: CGFloat = 56

  private var activeCounts: [(String, Int, Color)] {
    Array(store.capsuleCounts.prefix(3)).filter { $0.1 > 0 }
  }

  /// Only when the hooks are really missing; quiet sessions after a restart are expected.
  private var fileOnlyCount: Int {
    guard store.claudeHooksInstalled == false else { return 0 }
    return store.sessions.filter { $0.source == .sessionFileOnly }.count
  }

  var body: some View {
    Group {
      if preferences.expanded {
        expandedView
      } else {
        collapsedView
      }
    }
    .task(id: preferences.customRevision) {
      customFrames = await loadAllCustomPetFrames()
    }
  }

  private var sessionListHeight: CGFloat {
    let desired = min(CGFloat(store.sessions.count), 8) * SessionRow.height
    let reserved = Self.perchTopInset + headerHeight + footerHeight + 8
    let available = max(2 * SessionRow.height, preferences.maxExpandedHeight - reserved)
    return min(desired, available)
  }

  private var expandedView: some View {
    let perchAlignment: Alignment = preferences.anchorEdge == .leading ? .topLeading : .topTrailing
    let perchPaddingEdge: Edge.Set = preferences.anchorEdge == .leading ? .leading : .trailing

    return ZStack(alignment: perchAlignment) {
      expandedCard
        .padding(.top, Self.perchTopInset)

      Button {
        preferences.expanded = false
      } label: {
        petBody(size: Self.perchedPetSize)
          .frame(width: Self.perchedPetSize, height: Self.perchedPetSize)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("收起会话面板")
      .padding(.top, 6)
      .padding(perchPaddingEdge, 18)
      .zIndex(1)
      .contextMenu { petContextMenu }
    }
    .frame(width: Self.cardWidth)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { onExpandedSizeChange($0) }
  }

  private var expandedCard: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          Text("Sessions").font(.headline)
          Tag(text: preferences.summary.state.displayName, color: preferences.summary.state.accentColor)
          Spacer()
          Button("全部已读") { store.markAllRead() }.buttonStyle(.glassPillCompact)
          Button {
            preferences.expanded = false
          } label: {
            Image(systemName: "chevron.up").accessibilityLabel("收起")
          }.buttonStyle(GlassCircleButtonStyle(size: 22))
        }.padding(.horizontal, 14).padding(.vertical, 12)

        if fileOnlyCount > 0 {
          Button(action: openSettings) {
            Label("Claude hook 未安装：\(fileOnlyCount) 个会话仅显示忙/闲 · 点此安装", systemImage: "info.circle")
              .font(.caption2.weight(.medium)).foregroundStyle(Theme.orange).lineLimit(1)
              .padding(.horizontal, 8).padding(.vertical, 3)
              .background(Capsule().fill(Theme.orange.opacity(0.12)))
              .overlay(Capsule().strokeBorder(Theme.orange.opacity(0.3), lineWidth: 0.75))
          }
          .buttonStyle(.plain)
          .padding(.horizontal, 14).padding(.bottom, 8)
        }

        Rectangle().fill(Theme.separator).frame(height: 1).padding(.horizontal, 12)
      }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
        if $0 > 0 { headerHeight = ceil($0) }
      }

      Group {
        if store.sessions.isEmpty {
          VStack(spacing: 8) {
            Image(systemName: "rectangle.stack").font(.title2).foregroundStyle(Theme.textSecondary)
            Text("暂无会话").font(.body)
            Text("安装 hook 后，新的会话事件会显示在这里。")
              .font(.caption).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
          }.frame(maxWidth: .infinity).padding(24)
        } else {
          ScrollView {
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
              LazyVStack(spacing: 0) {
                ForEach(store.sessions) { session in
                  SessionRow(
                    session: session, now: timeline.date, store: store, jump: jump, copy: copy,
                    preferences: preferences)
                }
              }
            }
          }
          .frame(height: sessionListHeight)
          .padding(.vertical, 4)
        }
      }
      .overlay(alignment: .bottom) {
        if let tip = preferences.hoverTip {
          TipBar(text: tip.text, symbol: tip.symbol).transition(.opacity)
        }
      }

      VStack(spacing: 0) {
        Rectangle().fill(Theme.separator).frame(height: 1).padding(.horizontal, 12)
        ExpandedPanelQuotaSection(
          agyQuota: agyQuota,
          isExpanded: $preferences.quotaExpanded,
          onRefresh: refreshQuota
        )

        if let error = store.lastError {
          Rectangle().fill(Theme.separator).frame(height: 1)
          VStack(alignment: .leading, spacing: 6) {
            Label("发生错误", systemImage: "exclamationmark.triangle.fill").font(.caption.bold())
              .foregroundStyle(Theme.pink)
            Text(error).font(.caption2).lineLimit(3).textSelection(.disabled)
            HStack {
              Button("查看日志", action: showLog)
              Spacer()
              Button("关闭提示") { store.clearError() }
            }.buttonStyle(.glassPillCompact)
          }.padding(12)
        }
      }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
        if $0 > 0 { footerHeight = ceil($0) }
      }
    }
    .animation(.easeOut(duration: 0.12), value: preferences.hoverTip?.text)
    .frame(width: Self.cardWidth)
    .glassSurface(cornerRadius: Theme.radiusLarge, reduceTransparency: reduceTransparency)
  }

  private var collapsedView: some View {
    let petSize = preferences.sizePreset.dimension
    let dockVisible = preferences.showCollapsedDock || hoveringCollapsed

    return VStack(spacing: 4) {
      petBody(size: petSize)
        .frame(width: petSize, height: petSize)

      if dockVisible {
        collapsedDock
          .transition(.opacity)
      }
    }
    .background(HoverReporter { hoveringCollapsed = $0 })
    .animation(Theme.motion, value: dockVisible)
    .padding(.top, 8)
    .padding(.horizontal, 6)
    .padding(.bottom, 4)
    .fixedSize()
    .onGeometryChange(for: CGSize.self) { $0.size } action: { onCollapsedSizeChange($0) }
    .contentShape(Rectangle())
    .contextMenu { petContextMenu }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("桌面宠物：\(preferences.summary.state.displayName)，点击展开会话列表")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { expand() }
  }

  private var collapsedDock: some View {
    HStack(spacing: 8) {
      if store.lastError != nil {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.caption2)
          .foregroundStyle(Theme.pink)
      }
      ForEach(activeCounts.indices, id: \.self) { index in
        let item = activeCounts[index]
        HStack(spacing: 4) {
          GlowDot(color: item.2, size: 7)
          Text("\(item.1)")
            .font(.caption2.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
        }
        .accessibilityLabel("\(item.0) \(item.1)")
      }
      if store.lastError != nil || !activeCounts.isEmpty {
        Rectangle()
          .fill(Theme.separator)
          .frame(width: 1, height: 12)
      }
      CollapsedDockQuotaView(agyQuota: agyQuota)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .glassSurface(cornerRadius: 14, reduceTransparency: reduceTransparency)
    .fixedSize()
  }

  @ViewBuilder
  private func petBody(size: CGFloat) -> some View {
    let paused = !preferences.panelOnScreen
    let allowRestingLoop = !preferences.expanded && hoveringCollapsed
    if let frames = customFrames[preferences.summary.state], !frames.isEmpty {
      CustomPetSpriteView(
        frames: frames,
        pose: preferences.summary.state.catPose,
        size: size,
        paused: paused,
        allowRestingLoop: allowRestingLoop
      )
    } else {
      CatPetCanvasView(
        pose: preferences.summary.state.catPose,
        size: size,
        paused: paused,
        allowRestingLoop: allowRestingLoop
      )
    }
  }

  @ViewBuilder
  private var petContextMenu: some View {
    let summary = preferences.summary
    Text("状态：\(summary.state.displayName)（\(summary.activeCount) 个活跃会话）")
    Button(preferences.expanded ? "收起面板" : "展开会话面板") {
      preferences.expanded.toggle()
    }
    if let targetID = summary.targetSessionID {
      Button(summary.state == .waitingInteraction ? "跳转到待处理会话" : "跳转到运行中会话") {
        jumpByID(targetID)
      }
    }
    Divider()
    Menu("宠物尺寸") {
      ForEach(PetSizePreset.allCases) { preset in
        Button {
          preferences.sizePreset = preset
        } label: {
          if preferences.sizePreset == preset {
            Label(preset.displayName, systemImage: "checkmark")
          } else {
            Text(preset.displayName)
          }
        }
      }
    }
    Toggle("收起时显示状态底座", isOn: $preferences.showCollapsedDock)
    Button(preferences.pinnedToDesktop ? "置顶悬浮" : "贴在桌面") {
      preferences.pinnedToDesktop.toggle()
    }
    Button("刷新 Antigravity 额度", action: refreshQuota)
    Button("自定义宠物外观…", action: openPetSettings)
    Divider()
    Button("隐藏桌面小组件") {
      preferences.visible = false
    }
  }
}
