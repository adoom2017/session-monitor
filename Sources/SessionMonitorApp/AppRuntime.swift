import Foundation
import SMCore
import SMProtocol

@MainActor @Observable final class AgyQuotaState {
  var snapshot: AgyQuotaSnapshot?
  var refreshing = false
  var lastError: String?
}

@MainActor final class AppRuntime {
  let store: SessionStore
  let directory: URL
  let sources: [String: any AgentSource]
  private var server: SocketServer?
  private var log: AppLog?
  private var intake: Task<Void, Never>?
  private var reconciler: Task<Void, Never>?
  private var enrichment: [String: Task<Void, Never>] = [:]
  private var enrichmentGeneration: [String: UUID] = [:]
  private var completionDeadline: [String: Task<Void, Never>] = [:]
  private let tracker: UsageTracker
  let ledger: UsageLedger
  let usage = UsageStats()
  let agyQuota = AgyQuotaState()
  private var agyQuotaMtime: Date?
  private var quotaProbeTask: Task<Void, Never>?
  private var usageTasks: [Task<Void, Never>] = []
  var isQuotaWidgetVisible: (() -> Bool)?
  var isPanelExpanded: (() -> Bool)?
  var isUsageActive: (() -> Bool)?
  var stateChanged: ((Session?, Session) -> Void)?
  var notifyDone: ((Session) -> Void)?

  private var home: URL { directory.deletingLastPathComponent() }

  init(store: SessionStore, directory: URL) {
    self.store = store
    self.directory = directory
    let home = directory.deletingLastPathComponent()
    sources = [
      "claude": ClaudeSource(home: home),
      "codex": CodexSource(),
      "pi": PiSource(home: home),
      "agy": AgySource(home: home),
    ]
    tracker = UsageTracker(home: home)
    ledger = UsageLedger(directory: directory, home: home)
    agyQuota.snapshot = AgyQuota.load(home: home)
    agyQuotaMtime = AgyQuota.modificationDate(home: home)
  }

  func refreshSessionUsageNow() async {
    let sessions = store.sessions
    let values = await tracker.update(sessions)
    for session in sessions {
      store.applyUsage(values[session.id], id: session.id, sessionID: session.currentSessionId)
    }
    reloadAgyQuotaFromDisk()
  }

  /// Session rows' usage every few seconds; the all-sessions ledger periodically (the first scan
  /// of all history takes a while and runs in the background).
  private func startUsage() {
    usageTasks.append(
      Task { [weak self] in
        while !Task.isCancelled {
          guard let self else { return }
          await refreshSessionUsageNow()
          let fast = isPanelExpanded?() == true || isUsageActive?() == true
          try? await Task.sleep(for: .seconds(fast ? 3 : 15))
        }
      })
    usage.rows = ledger.rows()
    usageTasks.append(
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(3))
        while !Task.isCancelled {
          guard let self else { return }
          let active = isUsageActive?() == true
          let stale = Date().timeIntervalSince(usage.updatedAt ?? .distantPast) >= 600
          if active || stale {
            await refreshLedger()
          }
          try? await Task.sleep(for: .seconds(60))
        }
      })
    quotaProbeTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      while !Task.isCancelled {
        guard let self else { return }
        if isQuotaWidgetVisible?() == true {
          let now = Date()
          let needsRefresh =
            agyQuota.snapshot.map {
              now.timeIntervalSince($0.updatedAt) >= 300 || $0.hasExpiredBucket(at: now)
            } ?? true
          if needsRefresh {
            await refreshAgyQuota(userInitiated: false)
          }
        }
        try? await Task.sleep(for: .seconds(600))
      }
    }
  }

  private func reloadAgyQuotaFromDisk() {
    let mtime = AgyQuota.modificationDate(home: home)
    guard mtime != agyQuotaMtime else { return }
    agyQuotaMtime = mtime
    if let snapshot = AgyQuota.load(home: home) {
      agyQuota.snapshot = snapshot
      agyQuota.lastError = nil
    }
  }

  func refreshAgyQuota(userInitiated: Bool) async {
    guard !agyQuota.refreshing else { return }
    agyQuota.refreshing = true
    if userInitiated { agyQuota.lastError = nil }
    defer { agyQuota.refreshing = false }
    do {
      let snapshot = try await AgyQuotaProbe.fetch(home: home)
      agyQuota.snapshot = snapshot
      agyQuotaMtime = AgyQuota.modificationDate(home: home)
      agyQuota.lastError = nil
    } catch {
      agyQuota.lastError = error.localizedDescription
      await diagnose(.warning, "Antigravity 额度刷新失败：\(error.localizedDescription)")
    }
  }

  func refreshLedger() async {
    guard !usage.scanning else { return }
    usage.scanning = true
    defer { usage.scanning = false }
    let ledger = ledger
    do {
      let rows = try await Task.detached(priority: .utility) { () throws -> [UsageRow]? in
        try ledger.refresh() ? ledger.rows() : nil
      }.value
      if let rows { usage.rows = rows }
      usage.updatedAt = Date()
    } catch { await report(error, context: "用量统计读取失败") }
  }

  func start() async {
    do {
      let directory = directory
      log = try await Task.detached { try AppLog(directory: directory) }.value
      let pair = AsyncStream<Result<Data, MonitorError>>.makeStream()
      let socket = SocketServer(directory: directory)
      try await Task.detached { try socket.start { pair.continuation.yield($0) } }.value
      server = socket
      intake = Task { [weak self] in
        for await result in pair.stream {
          guard let self, !Task.isCancelled else { break }
          do { try await ingest(JSONDecoder().decode(HookEnvelope.self, from: result.get())) } catch
          { await report(error, context: "事件接收失败") }
        }
      }
      let replayer = SpoolReplayer(directory: directory)
      do {
        try await replayer.replay { [weak self] envelope in
          guard let self else { throw CancellationError() }
          try await self.ingest(envelope)
        }
      } catch { await report(error, context: "spool 回放失败，未处理记录已保留") }
      reconciler = Task { [weak self] in
        while !Task.isCancelled {
          guard let self else { break }
          for source in sources.values {
            let before = Dictionary(uniqueKeysWithValues: store.sessions.map { ($0.id, $0) })
            do {
              let store = self.store
              try await Task.detached(priority: .utility) {
                try await source.reconcile(store: store)
              }.value
              for current in store.sessions {
                if before[current.id] == nil
                  || before[current.id]?.currentSessionId != current.currentSessionId
                {
                  enrich(current, delay: .zero, notify: false)
                }
                if let previous = before[current.id], previous.state != current.state {
                  stateChanged?(previous, current)
                  if current.state == .done {
                    enrich(current, delay: .milliseconds(300), notify: true)
                  }
                }
              }
              await flushDiagnostics()
            } catch { await report(error, context: "会话对账失败") }
          }
          let hasActive = store.sessions.contains {
            [.working, .needsPermission, .needsInput].contains($0.state)
          }
          do { try await Task.sleep(for: .seconds(hasActive ? 2 : 4)) } catch is CancellationError {
            break
          } catch {
            await report(error, context: "对账定时器失败")
            break
          }
        }
      }
      startUsage()
      await writeLog("SessionMonitor started")
    } catch { await report(error, context: "启动失败") }
  }

  func ingest(_ envelope: HookEnvelope) async throws {
    guard let source = sources[envelope.source] else {
      if envelope.source == AgentKind.codex.rawValue {
        // Hooks may be installed before CodexSource lands; receiving them is expected, not an error.
        await diagnose(
          .info, "Codex 事件已接收（\(envelope.payload["hook_event_name"]?.string ?? "?")），CodexSource 尚未启用")
        return
      }
      throw MonitorError.unsupported(
        "source \(singleLine(envelope.source, limit: 80)); Codex requires phase-two payload validation"
      )
    }
    let event = try store.resolveIdentity(source.normalize(envelope))
    await flushDiagnostics()
    for warning in envelope.diagnostics ?? [] {
      await diagnose(envelope.diagnosticLevel ?? .error, "hook 诊断：" + warning)
    }
    let previous = store.byID[event.key]
    let current: Session
    do { current = try store.apply(event) } catch let error as MonitorError {
      if case .staleEvent = error {
        await report(error, context: "旧事件已明确拒绝")
        return
      }
      throw error
    }
    await writeLog(
      "EVENT \(event.kind.rawValue) \(current.id) \(previous?.state.rawValue ?? "new") -> \(current.state.rawValue) [\(event.type.logLabel)]"
    )
    if previous?.state != current.state { stateChanged?(previous, current) }
    await flushDiagnostics()
    let stopped = event.type == .stop && event.agentId == nil
    if stopped || previous == nil || previous?.currentSessionId != current.currentSessionId {
      enrich(current, delay: stopped ? .milliseconds(300) : .zero, notify: stopped)
    }
    if stopped {
      completionDeadline[current.id]?.cancel()
      completionDeadline[current.id] = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(1)) } catch is CancellationError { return } catch {
          await self?.report(error, context: "完成通知定时器失败")
          return
        }
        guard let self else { return }
        if let latest = store.byID[current.id], latest.currentSessionId == current.currentSessionId,
          latest.state == .done
        {
          notifyDone?(latest)
        }
        completionDeadline.removeValue(forKey: current.id)
      }
    }
  }

  private func enrich(_ session: Session, delay: Duration, notify: Bool) {
    guard let source = sources[session.kind.rawValue] else { return }
    // Coalesce pending work by replacing it, so a new Stop always reads after its flush delay.
    enrichment[session.id]?.cancel()
    let token = UUID()
    enrichmentGeneration[session.id] = token
    enrichment[session.id] = Task { [weak self] in
      guard let self else { return }
      defer {
        if enrichmentGeneration[session.id] == token {
          enrichment.removeValue(forKey: session.id)
          enrichmentGeneration.removeValue(forKey: session.id)
        }
      }
      do {
        try await Task.sleep(for: delay)
        let info = try await Task.detached(priority: .utility) {
          try await source.enrich(session)
        }.value
        try Task.checkCancellation()
        if let info {
          store.applyEnrichment(info, id: session.id, sessionID: session.currentSessionId)
          await flushDiagnostics()
        }
      } catch is CancellationError { return } catch { await report(error, context: "会话摘要读取失败") }
      if notify, let latest = store.byID[session.id],
        latest.currentSessionId == session.currentSessionId, latest.state == .done
      {
        notifyDone?(latest)
      }
    }
  }

  func report(_ error: any Error, context: String) async {
    store.report(error, context: context)
    await flushDiagnostics()
  }

  func diagnose(_ level: DiagnosticLevel, _ message: String) async {
    store.record(Diagnostic(level, message))
    await flushDiagnostics()
  }

  private func flushDiagnostics() async {
    for diagnostic in store.drainDiagnostics() {
      await writeLog("DIAGNOSTIC " + diagnostic.logLine)
    }
  }

  func writeLog(_ text: String) async {
    guard let log else {
      FileHandle.standardError.write(Data((text + "\n").utf8))
      return
    }
    do { try await Task.detached { try log.write(text) }.value } catch {
      let text = "日志写入失败：\(error.localizedDescription)"
      store.report(error, context: "日志写入失败")
      FileHandle.standardError.write(Data((text + "\n").utf8))
    }
  }

  func stop() {
    intake?.cancel()
    reconciler?.cancel()
    for task in enrichment.values { task.cancel() }
    server?.stop()
    for task in completionDeadline.values { task.cancel() }
    for task in usageTasks { task.cancel() }
    quotaProbeTask?.cancel()
  }
}
