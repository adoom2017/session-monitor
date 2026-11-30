import AppKit
import SMCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

enum AppInfo {
  static var shortVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
  }
  static var build: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
  }
  /// e.g. "1.1.0 (202610200526)"
  static var version: String { "\(shortVersion) (\(build))" }
  /// The product name in the system language: 码哨 (Chinese) or Codewhistle.
  static var name: String {
    Bundle.main.localizedInfoDictionary?["CFBundleDisplayName"] as? String
      ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Codewhistle"
  }
}

/// What the settings window can ask the app to do.
struct SettingsActions {
  let installHooks: (HookInstaller.Agent) async throws -> URL
  let uninstallHooks: (HookInstaller.Agent) async throws -> URL
  let setAgyContextEnabled: (Bool) async throws -> URL
  let requestNotifications: () async -> Void
  let showLog: () -> Void
  let openDataDirectory: () -> Void
  let report: (any Error, String) -> Void
  let remote: RemoteAccess
  let panel: PanelPreferences
}

/// One settings tab, shown in the window's toolbar (see AppDelegate.makeSettingsWindow).
enum SettingsTab: String, CaseIterable {
  case integration, notifications, phone, general, pet, about

  var title: String {
    switch self {
    case .integration: "集成"
    case .notifications: "通知"
    case .phone: "手机"
    case .general: "通用"
    case .pet: "宠物"
    case .about: "关于"
    }
  }
  var symbol: String {
    switch self {
    case .integration: "puzzlepiece.extension"
    case .notifications: "bell.badge"
    case .phone: "iphone"
    case .general: "gearshape"
    case .pet: "pawprint.fill"
    case .about: "info.circle"
    }
  }

  @MainActor func view(actions: SettingsActions) -> AnyView {
    switch self {
    case .integration: AnyView(IntegrationSettings(actions: actions))
    case .notifications: AnyView(NotificationSettings(actions: actions))
    case .phone: AnyView(PhoneSettings(remote: actions.remote))
    case .general: AnyView(GeneralSettings(actions: actions))
    case .pet: AnyView(PetSettings(actions: actions, panel: actions.panel))
    case .about: AnyView(AboutSettings())
    }
  }
}

private let settingsWidth: CGFloat = 520

/// Title with a secondary explanation line, used by every row.
private func labeled(_ title: String, _ detail: String) -> some View {
  VStack(alignment: .leading, spacing: 2) {
    Text(title)
    Text(detail).font(.caption).foregroundStyle(.secondary)
  }
}

/// One settings row: optional status icon, title + explanation, and the control on the right,
/// vertically centered on the two-line label (Form's own rows align controls to the first line).
private struct SettingsRow<Control: View>: View {
  let title: String
  let detail: String
  var icon: (symbol: String, color: Color)?
  @ViewBuilder let control: Control

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      if let icon {
        Image(systemName: icon.symbol).font(.system(size: 15)).foregroundStyle(icon.color)
          .frame(width: 18)
      }
      labeled(title, detail)
      Spacer(minLength: 12)
      control.fixedSize()
    }
  }
}

private extension View {
  func settingsPage() -> some View {
    formStyle(.grouped).tint(Theme.blue)
      .frame(width: settingsWidth).fixedSize(horizontal: false, vertical: true)
  }
  /// Re-read external state when the window comes back (e.g. after System Settings or Codex /hooks).
  func onWindowFocus(_ action: @escaping () -> Void) -> some View {
    onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
      action()
    }
  }
}

/// Shortcut shown as a glass keycap, same height as the pill buttons.
private struct KeyCap: View {
  let text: String
  var body: some View {
    ZStack {
      Capsule().fill(Theme.fill)
      Capsule().strokeBorder(Theme.border, lineWidth: 1)
      Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        .fixedSize()
    }
    .frame(width: 56, height: PillButtonStyle.height)
    .clipShape(Capsule())
  }
}

// MARK: - 集成

struct IntegrationSettings: View {
  let actions: SettingsActions
  /// Read synchronously at creation (small files) so the tab never flashes "未安装".
  @State private var hookStatus: [HookInstaller.Agent: HookInstaller.Status] = Dictionary(
    uniqueKeysWithValues: HookInstaller.Agent.allCases.map { ($0, HookInstaller(agent: $0).status()) })
  @State private var hookMessage: String?
  @State private var busyAgent: HookInstaller.Agent?
  @State private var confirmUninstall: HookInstaller.Agent?
  @State private var agyContext = HookInstaller(agent: .agy).agyContextStatus()
  @State private var changingAgyContext = false

  var body: some View {
    Form {
      Section {
        hookRow(.claude, name: "Claude Code", folder: ".claude")
        hookRow(.codex, name: "Codex", folder: ".codex")
        hookRow(.pi, name: "Pi", folder: ".pi")
        hookRow(.agy, name: "Antigravity CLI", folder: ".gemini/antigravity-cli")
        agyContextRow
      } header: {
        Text("Hook")
      } footer: {
        Text(
          hookMessage
            ?? "安装会在配置中加入 \(AppInfo.name) 的 hook，保留你已有的其他 hook；修改前自动备份到 ~/.session-monitor/backups。"
        )
        .font(.caption).foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      Section {
        comparison
      } header: {
        Text("安装与不安装的区别")
      } footer: {
        Label(
          "不安装时最大的问题：会话停下来等你批准权限或回答问题时，面板不会变色，也不会通知，看起来还在工作或空闲。",
          systemImage: "exclamationmark.triangle.fill"
        )
        .font(.caption).foregroundStyle(Theme.orange)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .settingsPage()
    .onWindowFocus(refresh)
    .confirmationDialog(
      "卸载 \(confirmUninstall.map(Self.name) ?? "") 的 hook？",
      isPresented: Binding(get: { confirmUninstall != nil }, set: { if !$0 { confirmUninstall = nil } })
    ) {
      Button("卸载", role: .destructive) {
        if let agent = confirmUninstall { run(agent, install: false) }
      }
    } message: {
      Text(confirmUninstall == .agy
        ? "只移除 \(AppInfo.name) 自己的条目，其他 hook 不受影响。重启 Antigravity CLI 后，只显示检测到的进程。"
        : "只移除 \(AppInfo.name) 自己的条目，其他 hook 不受影响。卸载后该工具的会话只能显示忙/闲。")
    }
  }

  static func name(_ agent: HookInstaller.Agent) -> String {
    switch agent {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .pi: "Pi"
    case .agy: "Antigravity CLI"
    }
  }

  /// What the hooks add (rows: feature, with hook, without hook).
  private var comparison: some View {
    let rows: [(String, String, String)] = [
      ("会话列表、点击跳转", "✓", "✓"),
      ("工作中 / 空闲", "实时", "约 2 秒延迟"),
      ("需要授权、等待输入的提醒", "✓ 变色并通知", "✗ 看不到"),
      ("完成提醒和回复摘要", "✓", "Claude 稍有延迟；Codex 无摘要"),
      ("正在执行的命令", "✓", "✗ 只显示“正在处理”"),
      ("Codex 桌面 App 的会话", "✓", "✗ 看不到"),
    ]
    return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
      GridRow {
        Text("").gridColumnAlignment(.leading)
        Text("已安装").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Text("未安装").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      }
      Divider().gridCellUnsizedAxes(.horizontal)
      ForEach(rows, id: \.0) { row in
        GridRow {
          Text(row.0).font(.callout)
          Text(row.1).font(.callout).foregroundStyle(Theme.green)
          Text(row.2).font(.callout).foregroundStyle(row.2.hasPrefix("✗") ? Theme.orange : .secondary)
        }
      }
    }
    .padding(.vertical, 4)
  }

  @ViewBuilder
  private func hookRow(_ agent: HookInstaller.Agent, name: String, folder: String) -> some View {
    let status = hookStatus[agent] ?? .notInstalled
    let toolPresent = FileManager.default.fileExists(
      atPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder).path)
    let (symbol, color, detail): (String, Color, String) = {
      switch status {
      case .installed:
        return ("checkmark.circle.fill", Theme.green,
          agent == .agy ? "已安装，会话状态实时更新；已打开的 Antigravity CLI 会话需重启" : "已安装，会话状态实时更新")
      case .awaitingTrust(let count):
        return (
          "exclamationmark.circle.fill", Theme.orange,
          "已安装，还有 \(count) 项需要在 Codex 中批准：在任意 Codex 会话输入 /hooks 批准；已打开的 Codex 会话需重启"
        )
      case .notInstalled:
        let available = agent == .agy
          ? "未安装：仅识别运行中的 CLI，无法实时显示状态和等待输入"
          : "未安装：只能显示忙/闲，无法提示授权和等待输入"
        return (
          "circle.dashed", .secondary,
          toolPresent ? available : "未检测到 \(name)（~/\(folder) 不存在）"
        )
      case .unreadable(let message): return ("xmark.octagon.fill", Theme.pink, "配置文件无法读取：\(message)")
      }
    }()
    SettingsRow(title: name, detail: detail, icon: (symbol, color)) {
      if busyAgent == agent {
        ProgressView().controlSize(.small).frame(width: 56)
      } else if status == .notInstalled {
        Button("安装") { run(agent, install: true) }.buttonStyle(.primaryPill()).disabled(!toolPresent)
      } else if case .unreadable = status {
        EmptyView()
      } else {
        Button("卸载") { confirmUninstall = agent }.buttonStyle(.destructivePill)
          .disabled(agent == .agy && changingAgyContext)
      }
    }
  }

  private func refresh() {
    for agent in HookInstaller.Agent.allCases { hookStatus[agent] = HookInstaller(agent: agent).status() }
    agyContext = HookInstaller(agent: .agy).agyContextStatus()
  }

  private var agyContextRow: some View {
    let detail: String
    switch agyContext {
    case .enabled: detail = "已启用（同步上下文占用与剩余额度）"
    case .disabled: detail = hookStatus[.agy] == .installed ? "未启用" : "需要先安装 Antigravity CLI 的 hook"
    case .unavailable(let reason): detail = reason
    }
    return SettingsRow(title: "Antigravity 上下文占用", detail: detail) {
      if case .unavailable = agyContext {
        EmptyView()
      } else {
        Toggle("Antigravity 上下文占用", isOn: Binding(
          get: { agyContext == .enabled }, set: setAgyContextEnabled))
          .labelsHidden()
          .toggleStyle(.switch)
          .disabled(changingAgyContext || busyAgent == .agy || (agyContext == .disabled && hookStatus[.agy] != .installed))
      }
    }
  }

  private func setAgyContextEnabled(_ enabled: Bool) {
    changingAgyContext = true
    Task {
      defer {
        changingAgyContext = false
        refresh()
      }
      do {
        _ = try await actions.setAgyContextEnabled(enabled)
        hookMessage = "已\(enabled ? "启用" : "停用")上下文占用，重启已打开的 Antigravity CLI 会话后生效。"
      } catch {
        hookMessage = "无法更新 Antigravity 上下文占用：\(error.localizedDescription)"
        actions.report(error, "更新 Antigravity 状态栏失败")
      }
    }
  }

  private func run(_ agent: HookInstaller.Agent, install: Bool) {
    busyAgent = agent
    Task {
      do {
        let backup = try await (install ? actions.installHooks(agent) : actions.uninstallHooks(agent))
        hookMessage = "\(install ? "已安装" : "已卸载")。原配置已备份：\(backup.path)"
      } catch {
        hookMessage = "\(install ? "安装" : "卸载")失败：\(error.localizedDescription)（配置未改动）"
        actions.report(error, install ? "安装 hook 失败" : "卸载 hook 失败")
      }
      busyAgent = nil
      refresh()
    }
  }
}

// MARK: - 通知

struct NotificationSettings: View {
  let actions: SettingsActions
  @AppStorage("notify.needsPermission") private var notifyPermission = true
  @AppStorage("notify.needsInput") private var notifyInput = true
  @AppStorage("notify.done") private var notifyDone = true
  @State private var authorization: UNAuthorizationStatus?

  var body: some View {
    Form {
      Section {
        statusRow
      } header: {
        Text("系统权限")
      }
      Section {
        SettingsRow(title: "需要授权", detail: "Claude / Codex / Antigravity 请求权限时提醒，有声音") {
          Toggle("需要授权", isOn: $notifyPermission).labelsHidden()
        }
        SettingsRow(title: "等待输入", detail: "需要你回答问题或确认计划时提醒，有声音") {
          Toggle("等待输入", isOn: $notifyInput).labelsHidden()
        }
        SettingsRow(title: "已完成", detail: "一轮任务结束时提醒，附最后一句回复，无声音") {
          Toggle("已完成", isOn: $notifyDone).labelsHidden()
        }
      } header: {
        Text("提醒哪些状态")
      } footer: {
        Text("Codex 的自动审核通常 2 秒内就会批准，所以 Codex 的“需要授权”会等 5 秒，仍未处理才提醒。")
          .font(.caption).foregroundStyle(.secondary)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .settingsPage()
    .task { await refreshAuthorization() }
    .onWindowFocus { Task { await refreshAuthorization() } }
  }

  @ViewBuilder private var statusRow: some View {
    let allowed = authorization == .authorized || authorization == .provisional
    SettingsRow(
      title: allowed ? "系统通知已允许" : (authorization == nil ? "正在检查系统通知权限…" : "系统通知未允许"),
      detail: allowed ? "通知样式和声音可在系统设置中调整" : "未允许时下面的开关不会生效",
      icon: allowed
        ? ("checkmark.circle.fill", Theme.green) : ("exclamationmark.triangle.fill", Theme.orange)
    ) {
      if authorization == .notDetermined {
        Button("请求权限") {
          Task {
            await actions.requestNotifications()
            await refreshAuthorization()
          }
        }.buttonStyle(.primaryPill())
      } else {
        Button("打开系统设置…", action: openSystemNotificationSettings).buttonStyle(.glassPill)
      }
    }
  }

  private func refreshAuthorization() async {
    authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
  }

  private func openSystemNotificationSettings() {
    let id = Bundle.main.bundleIdentifier ?? ""
    let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!
    if !NSWorkspace.shared.open(url) {
      actions.report(MonitorError.invalid("无法打开系统通知设置"), "打开系统设置失败")
    }
  }
}

// MARK: - 通用

struct GeneralSettings: View {
  let actions: SettingsActions
  @AppStorage(AppDelegate.detachedActionKey) private var detachedAction = ""
  @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

  var body: some View {
    Form {
      Section {
        SettingsRow(title: "会话未在任何窗口打开时", detail: "点击的 tmux session 没有标签页在显示它") {
          Picker("会话未在任何窗口打开时", selection: $detachedAction) {
            Text("每次询问").tag("")
            Text("切换最近活动的 tmux 窗口").tag(DetachedTmuxAction.switchRecent.rawValue)
            Text("新开标签页").tag(DetachedTmuxAction.newTab.rawValue)
          }.labelsHidden()
        }
      } header: {
        Text("跳转")
      }
      Section {
        SettingsRow(title: "登录时启动", detail: "开机后自动在后台运行") {
          Toggle("登录时启动", isOn: $launchAtLogin).labelsHidden()
            .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
        }
        SettingsRow(title: "显示 / 隐藏悬浮窗", detail: "全局快捷键") {
          KeyCap(text: "⌥⌘S")
        }
      } header: {
        Text("启动与快捷键")
      }
      Section {
        SettingsRow(title: "日志与数据目录", detail: "排查问题时查看") {
          HStack(spacing: 8) {
            Button("查看日志", action: actions.showLog)
            Button("打开数据目录", action: actions.openDataDirectory)
          }.buttonStyle(.glassPill)
        }
      } header: {
        Text("数据")
      } footer: {
        Text("数据目录 ~/.session-monitor 保存日志、hook 程序和配置备份；日志只保留最近 3 天。")
          .font(.caption).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .settingsPage()
  }

  private func setLaunchAtLogin(_ enabled: Bool) {
    do {
      if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      actions.report(error, "开机启动设置失败")
      launchAtLogin = SMAppService.mainApp.status == .enabled
    }
  }
}

// MARK: - 手机

struct PhoneSettings: View {
  @Bindable var remote: RemoteAccess
  @State private var enabled = UserDefaults.standard.bool(forKey: RemoteAccess.enabledKey)
  @State private var confirmRevoke: RemoteDevice?

  var body: some View {
    Form {
      Section {
        SettingsRow(
          title: "允许手机访问", detail: "已配对的手机可查看会话，并向 tmux 中的会话发消息",
          icon: enabled && remote.status.running
            ? ("checkmark.circle.fill", Theme.green) : ("iphone.slash", Theme.idle)
        ) {
          Toggle("允许手机访问", isOn: $enabled).labelsHidden()
            .onChange(of: enabled) { _, on in
              Task {
                await remote.setEnabled(on)
                enabled = remote.enabled
              }
            }
        }
        if let error = remote.error ?? remote.status.lastError {
          Label(error, systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(Theme.pink)
        }
        if remote.status.running {
          SettingsRow(title: "当前连接", detail: connectedText) {
            Text(remote.status.port.map { "端口 " + String($0) } ?? "启动中…")
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        }
      } header: {
        Text("手机访问")
      } footer: {
        Text("只接受局域网和 Tailscale 地址的连接，通信经 TLS 加密，证书指纹在配对时固定。不在 tmux 中的会话只能查看。")
          .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if remote.status.running {
        Section {
          pairingView
        } header: {
          Text("配对新手机")
        } footer: {
          Text("用\(AppInfo.name)手机 App 扫描二维码。配对码 5 分钟内有效，只能使用一次。")
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      Section {
        if remote.devices.isEmpty {
          Text("还没有配对的设备").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(remote.devices) { device in
          SettingsRow(title: device.name, detail: deviceDetail(device), icon: ("iphone", Theme.blue)) {
            Button("吊销") { confirmRevoke = device }.buttonStyle(.destructivePill)
          }
        }
      } header: {
        Text("已配对设备")
      }
    }
    .settingsPage()
    // A fresh code (and the current addresses) whenever the page is shown, and a new one when it
    // expires; the code from when access was turned on is stale by the time anyone looks.
    .task(id: remote.status.running) {
      while remote.status.running {
        remote.newPairingCode()
        do { try await Task.sleep(for: .seconds(max(1, remote.pairingExpires?.timeIntervalSinceNow ?? 0))) } catch {
          return
        }
      }
    }
    // A phone used the code (single use): show the next one.
    .onChange(of: remote.devices.map(\.id)) { if remote.status.running { remote.newPairingCode() } }
    .onWindowFocus {
      remote.reloadDevices()
      if remote.status.running { remote.newPairingCode() }
    }
    .confirmationDialog(
      "吊销「\(confirmRevoke?.name ?? "")」？", isPresented: .init(
        get: { confirmRevoke != nil }, set: { if !$0 { confirmRevoke = nil } })
    ) {
      Button("吊销", role: .destructive) {
        if let device = confirmRevoke { remote.revoke(device) }
      }
    } message: {
      Text("该设备会立即断开，需要重新扫码配对才能再次连接。")
    }
  }

  private var connectedText: String {
    remote.status.connectedDevices.isEmpty
      ? "没有手机在线" : "在线：" + remote.status.connectedDevices.joined(separator: "、")
  }

  @ViewBuilder private var pairingView: some View {
    if let pairing = remote.pairing {
      HStack(alignment: .center, spacing: 16) {
        if let image = RemoteAccess.qrCode(for: pairing.url.absoluteString, size: 132) {
          Image(nsImage: image).interpolation(.none).resizable().frame(width: 132, height: 132)
            .padding(6).background(.white, in: RoundedRectangle(cornerRadius: Theme.radiusSmall))
        }
        VStack(alignment: .leading, spacing: 6) {
          Text("配对码").font(.caption).foregroundStyle(.secondary)
          Text(pairing.code).font(.system(.title3, design: .monospaced).weight(.semibold))
            .textSelection(.enabled)
          Text("地址").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
          Text(pairing.hosts.isEmpty ? "未找到局域网或 Tailscale 地址" : pairing.hosts.joined(separator: "\n"))
            .font(.caption.monospaced()).textSelection(.enabled)
          if let expires = remote.pairingExpires {
            Text(expires, style: .relative).font(.caption).foregroundStyle(.secondary)
              + Text(" 后过期").font(.caption).foregroundStyle(.secondary)
          }
          HStack(spacing: 8) {
            Button("换一个") { remote.newPairingCode() }.buttonStyle(.glassPillCompact)
            Button("复制链接") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(pairing.url.absoluteString, forType: .string)
            }.buttonStyle(.glassPillCompact)
          }.padding(.top, 4)
        }
        Spacer(minLength: 0)
      }
      .padding(.vertical, 4)
    } else {
      Button("生成配对码") { remote.newPairingCode() }.buttonStyle(.primaryPill())
    }
  }

  private func deviceDetail(_ device: RemoteDevice) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    let seen = device.lastSeen.map { "最近连接 " + formatter.localizedString(for: $0, relativeTo: Date()) } ?? "从未连接"
    return "配对于 \(device.pairedAt.formatted(date: .abbreviated, time: .shortened)) · \(seen)"
  }
}

// MARK: - 宠物

private enum PetPreviewMode: Hashable {
  case auto
  case fixed(DesktopPetState)
}

struct PetSettings: View {
  let actions: SettingsActions
  @Bindable var panel: PanelPreferences

  @State private var previewMode: PetPreviewMode = .auto
  @State private var assetStatus: [DesktopPetState: CustomPetAssetInfo] = [:]
  @State private var customFrames: [DesktopPetState: [CatSpriteFrame]] = [:]
  @State private var busy = false
  @State private var isVisibleInWindow = false
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var previewState: DesktopPetState {
    switch previewMode {
    case .auto: panel.summary.state
    case .fixed(let state): state
    }
  }

  var body: some View {
    Form {
      Section {
        VStack(spacing: 12) {
          Picker("预览状态", selection: $previewMode) {
            Text("自动跟随任务").tag(PetPreviewMode.auto)
            Text("预览：运行中").tag(PetPreviewMode.fixed(.running))
            Text("预览：休息中").tag(PetPreviewMode.fixed(.resting))
            Text("预览：等待交互").tag(PetPreviewMode.fixed(.waitingInteraction))
          }
          .pickerStyle(.segmented)
          .labelsHidden()

          HStack(spacing: 16) {
            ZStack {
              RoundedRectangle(cornerRadius: Theme.radiusMedium, style: .continuous)
                .fill(reduceTransparency ? Theme.canvasRaised : Theme.fill)
                .overlay(
                  RoundedRectangle(cornerRadius: Theme.radiusMedium, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1))
              previewArt
            }
            .frame(width: 112, height: 112)

            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 6) {
                GlowDot(color: previewState.accentColor, size: 8)
                Text(previewState.displayName)
                  .font(.headline.weight(.semibold))
              }
              Text(previewSubtitle)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
              if let info = assetStatus[previewState] {
                Tag(text: "\(info.sourceName) · \(info.frameCount) 帧", color: Theme.blue)
              } else {
                Tag(text: "默认猫咪", color: Theme.idle)
              }
            }
            Spacer(minLength: 0)
          }
        }
        .padding(.vertical, 4)
      } header: {
        Text("实时预览")
      }

      Section {
        SettingsRow(title: "显示桌面小组件", detail: "在桌面角落显示宠物与状态底座，点击可展开主面板") {
          Toggle("显示桌面小组件", isOn: $panel.visible).labelsHidden()
        }
        SettingsRow(title: "收起时显示状态底座", detail: "关闭后仅显示宠物，鼠标悬停时再显示状态与额度底座") {
          Toggle("收起时显示状态底座", isOn: $panel.showCollapsedDock).labelsHidden()
        }
        SettingsRow(title: "窗口层级", detail: "选择始终置顶或贴在桌面背景上（展开主面板时自动置顶）") {
          Picker("窗口层级", selection: $panel.pinnedToDesktop) {
            Text("置顶悬浮").tag(false)
            Text("贴在桌面").tag(true)
          }.labelsHidden()
        }
        SettingsRow(title: "宠物尺寸", detail: "调整收起状态下桌面宠物的显示大小") {
          Picker("宠物尺寸", selection: $panel.sizePreset) {
            ForEach(PetSizePreset.allCases) { preset in
              Text(preset.displayName).tag(preset)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
        }
      } header: {
        Text("基础设置")
      }

      Section {
        ForEach(DesktopPetState.allCases, id: \.self) { state in
          let info = assetStatus[state]
          SettingsRow(
            title: state.displayName,
            detail: info.map { "\($0.sourceName)（\($0.frameCount) 帧）" } ?? "默认猫咪",
            icon: (info == nil ? "cat.fill" : "photo.stack", state.accentColor)
          ) {
            HStack(spacing: 8) {
              Button("选择图片/GIF…") {
                chooseAsset(for: state)
              }
              .buttonStyle(.glassPillCompact)
              .disabled(busy)

              Button("恢复默认") {
                resetAsset(state)
              }
              .buttonStyle(.glassPillCompact)
              .disabled(busy || info == nil)
            }
          }
        }

        SettingsRow(title: "批量管理", detail: "从文件夹按状态名批量导入，或全部恢复为默认猫咪") {
          HStack(spacing: 8) {
            Button("导入宠物包文件夹…") {
              choosePackFolder()
            }
            .buttonStyle(.glassPillCompact)
            .disabled(busy)

            Button("全部恢复默认") {
              resetAsset(nil)
            }
            .buttonStyle(.destructivePill)
            .disabled(busy || assetStatus.isEmpty)
          }
        }
      } header: {
        Text("自定义外观")
      }

      Section {
        replacementRequirements
      } header: {
        Text("替换图片要求")
      }
    }
    .settingsPage()
    .onAppear { isVisibleInWindow = true }
    .onDisappear { isVisibleInWindow = false }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
      if (note.object as? NSWindow)?.title == "\(AppInfo.name) 设置" { isVisibleInWindow = false }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
      if (note.object as? NSWindow)?.title == "\(AppInfo.name) 设置" { isVisibleInWindow = true }
    }
    .task(id: panel.customRevision) {
      await reloadAssets()
    }
  }

  @ViewBuilder
  private var previewArt: some View {
    let paused = !isVisibleInWindow
    let allowRestingLoop = previewMode == .fixed(.resting)
    if let frames = customFrames[previewState], !frames.isEmpty {
      CustomPetSpriteView(
        frames: frames,
        pose: previewState.catPose,
        size: 88,
        paused: paused,
        allowRestingLoop: allowRestingLoop
      )
    } else {
      CatPetCanvasView(
        pose: previewState.catPose,
        size: 88,
        paused: paused,
        allowRestingLoop: allowRestingLoop
      )
    }
  }

  private var previewSubtitle: String {
    switch previewState {
    case .running: "有会话正在执行任务时展示，双击可跳转到运行中会话。"
    case .resting: "所有会话均处于空闲或已结束状态时展示。"
    case .waitingInteraction: "有会话需要授权或等待输入时优先展示，双击立即跳转。"
    }
  }

  private var replacementRequirements: some View {
    let rows: [(String, LocalizedStringKey)] = [
      (
        "支持格式",
        "单文件支持 `GIF`、`APNG`、`WebP`（含动图）、`PNG`、`JPEG`、`HEIC`；也支持选择包含序列帧图片的文件夹（`png`/`jpg`/`webp`/`gif`，按文件名如 `01.png`、`02.png` 自然排序播放）。"
      ),
      (
        "推荐尺寸与背景",
        "桌面窗口完全透明无边框，建议使用 **透明背景（Alpha 通道）**、`1:1` 正方形画布，推荐 **`192×192`～`256×256 px`**（非正方形会等比缩放居中，不拉伸变形）。"
      ),
      (
        "大小与帧数限制",
        "单个文件不超过 **`20 MB`**，动图或序列帧最多 **`120 帧`**（动图帧间隔最短 `0.04s`；序列帧默认 `0.12s/帧`；单张静图会自动附带轻微呼吸/跳动与状态角标）。"
      ),
      (
        "宠物包批量命名",
        "“导入宠物包文件夹…”按文件或子文件夹名前缀（不区分大小写）自动匹配：\n• 运行中：`running`、`working`、`work`（如 `running.gif` 或 `running/`）\n• 休息中：`resting`、`idle`、`sleep`（如 `resting.gif` 或 `idle.png`）\n• 等待交互：`waiting`、`interaction`、`attention`（如 `waiting.gif`）"
      ),
      (
        "存储位置",
        "导入后素材会拷贝至 `~/.session-monitor/pet/` 独立保存，移动或删除原文件不影响显示。"
      ),
    ]
    return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
      ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
        if index > 0 {
          Divider().gridCellUnsizedAxes(.horizontal)
        }
        GridRow {
          Text(row.0)
            .font(.callout.weight(.medium))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 96, alignment: .leading)
          Text(row.1)
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.vertical, 4)
  }

  private func reloadAssets() async {
    let status = await Task.detached(priority: .utility) {
      PetAssetStore.status()
    }.value
    let frames = await loadAllCustomPetFrames()
    assetStatus = status
    customFrames = frames
  }

  private func chooseAsset(for state: DesktopPetState) {
    let panel = NSOpenPanel()
    panel.title = "为「\(state.displayName)」选择图片、GIF 或帧文件夹"
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [.gif, .png, .jpeg, .webP, .heic, .folder]
      + [UTType(filenameExtension: "apng")].compactMap { $0 }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    performAssetWork(errorContext: "导入「\(state.displayName)」外观失败") {
      try PetAssetStore.install(from: url, for: state)
    }
  }

  private func choosePackFolder() {
    let panel = NSOpenPanel()
    panel.title = "选择宠物包文件夹"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    performAssetWork(errorContext: "导入宠物包失败") {
      try PetAssetStore.installPack(from: url)
    }
  }

  private func resetAsset(_ state: DesktopPetState?) {
    let context = state.map { "恢复「\($0.displayName)」默认外观失败" } ?? "恢复全部默认外观失败"
    performAssetWork(errorContext: context) {
      try PetAssetStore.reset(state)
    }
  }

  private func performAssetWork(
    errorContext: String,
    operation: @escaping @Sendable () throws -> Void
  ) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          try operation()
        }.value
        panel.customRevision += 1
      } catch {
        actions.report(error, errorContext)
      }
    }
  }
}

// MARK: - 关于

struct AboutSettings: View {
  var body: some View {
    VStack(spacing: 10) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
      Text(AppInfo.name).font(.title.weight(.semibold))
      Text("版本 \(AppInfo.version)").font(.callout).foregroundStyle(.secondary)
        .textSelection(.enabled)
      Text("集中查看 Claude Code / Codex / Pi / Antigravity 会话状态：哪个在工作、哪个已完成、哪个在等你。")
        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        .frame(maxWidth: 380)
    }
    .padding(.vertical, 32)
    .frame(width: settingsWidth)
  }
}
