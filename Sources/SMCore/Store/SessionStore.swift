import Foundation
import SMProtocol
import Observation

@MainActor @Observable public final class SessionStore {
  public private(set) var byID: [String: Session] = [:]
  public private(set) var lastError: String?
  /// Whether ~/.claude/settings.json contains SessionMonitor's hooks (nil until first checked).
  /// File-only rows are normal right after launch even with hooks installed, so the
  /// "not connected" hint depends on this, not on the rows alone.
  public private(set) var claudeHooksInstalled: Bool?
  public func setClaudeHooksInstalled(_ installed: Bool) {
    if claudeHooksInstalled != installed { claudeHooksInstalled = installed }
  }
  public private(set) var failedJump: String?
  public private(set) var jumpFailureToken = UUID()
  @ObservationIgnored private var pendingDiagnostics: [Diagnostic] = []
  public var sessions: [Session] { byID.values.sorted(by: Session.ordered) }
  public init() {}

  public func resolveIdentity(_ original: AgentEvent) throws -> AgentEvent {
    var event = original
    if event.agentPid == nil {
      var matches = byID.values.filter {
        $0.kind == event.kind && $0.currentSessionId == event.sessionId && $0.pid != nil
      }
      if event.kind == .codex {
        let liveMatches = matches.filter { $0.state != .ended }
        if !liveMatches.isEmpty {
          for ended in matches where ended.state == .ended {
            byID.removeValue(forKey: ended.id)
          }
          matches = liveMatches
        } else if case .sessionEnd = event.type {
          // Allow duplicate SessionEnd on an already-ended row.
        } else if !matches.isEmpty, pendingTUI(for: event) != nil {
          for ended in matches where ended.state == .ended {
            byID.removeValue(forKey: ended.id)
          }
          matches = []
        }
      }
      guard matches.count <= 1 else {
        throw MonitorError.invalid("ambiguous session_id for missing agentPid")
      }
      let matchedBySessionID = !matches.isEmpty
      if let known = matches.first ?? pendingTUI(for: event) {
        event.agentPid = known.pid
        // The hook ran outside that session's process (daemon, browser host…): its terminal facts
        // describe some other process and must not overwrite the row's (it broke jumps before).
        event.terminal = TerminalInfo()
        if event.kind == .codex {
          if !matchedBySessionID {
            recordDiagnostic("Codex 会话 \(known.id) 已关联对话 \(event.sessionId)。")
          }
        } else {
          recordDiagnostic("hook 缺少 PID，已通过 sessionId 或工作目录关联到既有会话 \(known.id)。")
        }
      }
    } else if byID[event.key] == nil {
      let sidKey = Session.key(kind: event.kind, pid: nil, sessionId: event.sessionId)
      if var known = byID.removeValue(forKey: sidKey) {
        guard event.at >= known.lastEventAt.addingTimeInterval(-2) else {
          byID[sidKey] = known
          throw MonitorError.staleEvent(known.id)
        }
        known.id = event.key
        known.pid = event.agentPid
        byID[event.key] = known
        recordDiagnostic("sessionId 会话已获得真实 PID，合并为 \(event.key)。")
      }
    }
    return event
  }

  /// Codex 0.163 runs a TUI's hooks in the shared app-server daemon, so they carry no pid. A TUI
  /// found before its first prompt has no thread id yet; the first thread in its directory is its
  /// own. Only an unambiguous match (prior thread id, or one waiting TUI in that directory) is used.
  private func pendingTUI(for event: AgentEvent) -> Session? {
    guard event.kind == .codex, event.agentId == nil else { return nil }
    if case .sessionEnd = event.type { return nil }
    let byPrevious = byID.values.filter {
      $0.kind == .codex && $0.pid != nil && $0.state != .ended && $0.source == .processScan
        && $0.previousSessionId == event.sessionId
    }
    if byPrevious.count == 1 { return byPrevious.first }
    guard let cwd = event.cwd else { return nil }
    let waiting = byID.values.filter {
      $0.kind == .codex && $0.pid != nil && $0.state != .ended && $0.cwd == cwd
        && $0.currentSessionId.hasPrefix(Self.pendingSessionPrefix)
    }
    return waiting.count == 1 ? waiting.first : nil
  }

  /// Session id of a scanned Codex TUI whose thread is not known yet.
  public nonisolated static let pendingSessionPrefix = "pending-"

  @discardableResult public func apply(_ original: AgentEvent) throws -> Session {
    let event = try resolveIdentity(original)
    let previous = byID[event.key]
    let session = try SessionReducer.reduce(previous, event)
    if case .notification(kind: "permission_prompt", message: _) = event.type,
      event.agentId == nil, previous?.state != .needsPermission, previous?.state != .needsInput
    {
      recordDiagnostic("忽略迟到的 permission_prompt：会话当前不在等待授权或输入。")
    }
    byID[event.key] = session
    return session
  }

  public func report(_ error: any Error, context: String) {
    record(Diagnostic(.error, singleLine("\(context): \(error.localizedDescription)", limit: 240)))
  }
  private func recordDiagnostic(_ text: String) {
    record(Diagnostic(.info, text))
  }
  public func record(_ diagnostic: Diagnostic) {
    if diagnostic.level == .error { lastError = diagnostic.message }
    pendingDiagnostics.append(diagnostic)
  }
  public func drainDiagnostics() -> [Diagnostic] {
    let result = pendingDiagnostics
    pendingDiagnostics.removeAll(keepingCapacity: true)
    return result
  }
  private func updateSession(_ session: Session, forKey id: String) {
    if byID[id] != session { byID[id] = session }
  }

  public func clearError() { lastError = nil }
  public func markRead(_ id: String) {
    if byID[id]?.unread == true { byID[id]?.unread = false }
  }
  public func markAllRead() {
    for id in byID.keys where byID[id]?.unread == true { byID[id]?.unread = false }
  }
  public func remove(_ id: String) { byID.removeValue(forKey: id) }
  public func jumpFailed(_ id: String) {
    failedJump = id
    jumpFailureToken = UUID()
  }

  public func applyEnrichment(_ enrichment: SessionEnrichment, id: String, sessionID: String) {
    guard var s = byID[id], s.currentSessionId == sessionID else { return }  // A superseded async read is not current data.
    for diagnostic in enrichment.diagnostics { record(diagnostic) }
    guard enrichment.hasTranscript else { return }
    // Missing fields keep what events already provided (e.g. Stop.last_assistant_message).
    s.title = enrichment.title ?? s.title
    s.lastAssistantSnippet = enrichment.snippet ?? s.lastAssistantSnippet
    s.model = enrichment.model ?? s.model
    s.gitBranch = enrichment.gitBranch ?? s.gitBranch
    updateSession(s, forKey: id)
  }

  /// Usage read for thread `sessionID`; dropped when the row has moved on to another thread.
  public func applyUsage(_ usage: SessionUsage?, id: String, sessionID: String) {
    guard var s = byID[id], s.currentSessionId == sessionID, s.usage != usage else { return }
    s.usage = usage
    byID[id] = s
  }

  public func setRunningSubagents(_ count: Int, id: String, sessionID: String) {
    let clamped = max(0, count)
    guard var s = byID[id], s.currentSessionId == sessionID, s.runningSubagents != clamped else {
      return
    }
    s.runningSubagents = clamped
    byID[id] = s
  }

  /// Folds rows keyed by session id into the pid row of the same session. They arise when events
  /// without a usable pid arrive before the process row knows its session id (e.g. a Codex TUI
  /// whose hooks run in the shared app-server daemon). The newer state wins; terminal facts and
  /// identity always come from the pid row; a stale ended row (quit, then resume) is dropped.
  public func mergeSessionIDDuplicates() {
    for pidRow in byID.values where pidRow.pid != nil && pidRow.state != .ended {
      let directKey = Session.key(kind: pidRow.kind, pid: nil, sessionId: pidRow.currentSessionId)
      let sidKey: String
      if byID[directKey] != nil {
        sidKey = directKey
      } else if pidRow.kind == .codex, pidRow.source == .processScan,
        let prev = pidRow.previousSessionId
      {
        let prevKey = Session.key(kind: .codex, pid: nil, sessionId: prev)
        guard let prevSidRow = byID[prevKey], prevSidRow.state != .ended,
          !byID.values.contains(where: {
            $0.id != pidRow.id && $0.pid != nil && $0.state != .ended
              && $0.currentSessionId == prev
          })
        else { continue }
        sidKey = prevKey
      } else {
        continue
      }
      guard let sidRow = byID[sidKey], var merged = byID[pidRow.id] else { continue }
      byID.removeValue(forKey: sidKey)
      if sidRow.state != .ended,
        merged.source == .processScan || sidRow.lastEventAt > merged.lastEventAt
      {
        merged.currentSessionId = sidRow.currentSessionId
        merged.state = sidRow.state
        merged.stateSince = sidRow.stateSince
        merged.unread = sidRow.unread
        merged.currentTool = sidRow.currentTool
        merged.attentionMessage = sidRow.attentionMessage
        merged.lastAssistantSnippet = sidRow.lastAssistantSnippet ?? merged.lastAssistantSnippet
        merged.runningSubagents = sidRow.runningSubagents
        merged.lastEventAt = sidRow.lastEventAt
        merged.transcriptPath = sidRow.transcriptPath ?? merged.transcriptPath
        merged.usage = sidRow.usage ?? merged.usage
        merged.source = .hooks
      }
      byID[pidRow.id] = merged
      recordDiagnostic("合并重复会话：\(sidKey) 并入 \(pidRow.id)。")
    }
  }

  /// A running Codex TUI found by process scan. Hook-driven rows are authoritative: only missing
  /// terminal facts are filled in. Scan-only rows take their busy/idle state from the rollout.
  public func upsertScannedCodex(
    _ process: CodexProcess, sessionID: String?, rolloutPath: String?, tmuxPane: String?,
    running: Bool?, now: Date
  ) {
    let id = Session.key(kind: .codex, pid: process.pid, sessionId: "")
    if let sessionID {
      for other in byID.values
      where other.id != id && other.kind == .codex && other.state == .ended
        && other.currentSessionId == sessionID
      {
        byID.removeValue(forKey: other.id)
      }
    }
    @discardableResult
    func create(
      sessionID: String?, rolloutPath: String?, terminal: TerminalInfo, previousSessionId: String?
    ) -> Session {
      var created = Session(
        event: AgentEvent(
          kind: .codex, sessionId: sessionID ?? "\(Self.pendingSessionPrefix)\(process.pid)",
          agentPid: process.pid,
          cwd: process.cwd, transcriptPath: rolloutPath, at: now, type: .sessionStart(reason: nil),
          terminal: terminal))
      created.previousSessionId = previousSessionId
      created.source = .processScan
      created.state = running == true ? .working : .idle
      byID[id] = created
      return created
    }
    guard var s = byID[id] else {
      let created = create(
        sessionID: sessionID, rolloutPath: rolloutPath,
        terminal: TerminalInfo(tmuxPane: tmuxPane, tty: process.tty),
        previousSessionId: process.resumeID)
      recordDiagnostic("发现运行中的 Codex 会话 \(process.pid)（\(created.projectName)），等待其 hook 事件。")
      return
    }
    // The thread ended (SessionEnd) but the TUI still runs: /new or /clear started another thread,
    // which has no rollout until its first prompt. Wait for it like a fresh TUI (pending id), so
    // its pid-less hooks attach here; never re-adopt the ended thread, but keep its id as
    // previousSessionId in case SessionEnd came from a daemon restart rather than /new.
    if s.state == .ended {
      var terminal = s.terminal
      terminal.tty = process.tty
      if let tmuxPane { terminal.tmuxPane = tmuxPane }
      let prior =
        s.currentSessionId.hasPrefix(Self.pendingSessionPrefix)
        ? (s.previousSessionId ?? process.resumeID)
        : s.currentSessionId
      create(
        sessionID: nil, rolloutPath: nil, terminal: terminal, previousSessionId: prior)
      recordDiagnostic("Codex 会话 \(process.pid)（\(s.projectName)）结束了上一个对话但仍在运行，等待新对话的 hook 事件。")
      return
    }
    if s.terminal.tty == nil { s.terminal.tty = process.tty }
    if s.terminal.tmuxPane == nil, let tmuxPane { s.terminal.tmuxPane = tmuxPane }
    if s.previousSessionId == nil, let resumeID = process.resumeID {
      s.previousSessionId = resumeID
    }
    // The thread appeared after the TUI was found (first prompt): adopt it, so a row built from
    // its pid-less hooks merges into this one (mergeSessionIDDuplicates).
    if s.currentSessionId.hasPrefix(Self.pendingSessionPrefix), let sessionID {
      s.currentSessionId = sessionID
      s.transcriptPath = rolloutPath ?? s.transcriptPath
    }
    if s.source == .processScan, let running {
      if running, s.state != .working {
        s.state = .working
        s.stateSince = now
      } else if !running, s.state == .working {
        s.state = .done
        s.unread = true
        s.stateSince = now
      }
    }
    updateSession(s, forKey: id)
  }


  /// A running Pi TUI found by process scan. Same logic as upsertScannedCodex.
  public func upsertScannedPi(
    _ process: PiProcess, session: PiSessionIndex.Match?, tmuxPane: String?, now: Date
  ) {
    let id = Session.key(kind: .pi, pid: process.pid, sessionId: "")
    if byID[id] == nil {
      var created = Session(
        event: AgentEvent(
          kind: .pi, sessionId: session?.sessionID ?? "\(Self.pendingSessionPrefix)\(process.pid)",
          agentPid: process.pid, cwd: process.cwd, transcriptPath: session?.path, at: now,
          type: .sessionStart(reason: nil),
          terminal: TerminalInfo(tmuxPane: tmuxPane, tty: process.tty)))
      created.source = .processScan
      created.state = .idle
      byID[id] = created
      recordDiagnostic("发现运行中的 Pi 会话 \(process.pid)（\(created.projectName)），等待其 hook 事件。")
      return
    }
    guard var s = byID[id] else { return }
    if s.state == .ended {
      var terminal = s.terminal; terminal.tty = process.tty
      if let tmuxPane { terminal.tmuxPane = tmuxPane }
      var created = Session(
        event: AgentEvent(
          kind: .pi, sessionId: "\(Self.pendingSessionPrefix)\(process.pid)",
          agentPid: process.pid, cwd: process.cwd, at: now, type: .sessionStart(reason: nil),
          terminal: terminal))
      created.source = .processScan; created.state = .idle; byID[id] = created
      recordDiagnostic("Pi 会话 \(process.pid) 结束了上一个对话但仍在运行，等待新会话的 hook 事件。")
      return
    }
    if s.terminal.tty == nil { s.terminal.tty = process.tty }
    if s.terminal.tmuxPane == nil, let tmuxPane { s.terminal.tmuxPane = tmuxPane }
    if s.currentSessionId.hasPrefix(Self.pendingSessionPrefix), let session {
      s.currentSessionId = session.sessionID
      s.transcriptPath = session.path
    }
    updateSession(s, forKey: id)
  }

  public func upsertScannedAgy(pid: Int32, cwd: String?, terminal: TerminalInfo, now: Date) {
    let id = Session.key(kind: .agy, pid: pid, sessionId: "")
    func create(terminal: TerminalInfo) -> Session {
      var row = Session(
        event: AgentEvent(
          kind: .agy, sessionId: "\(Self.pendingSessionPrefix)\(pid)", agentPid: pid, cwd: cwd,
          at: now, type: .sessionStart(reason: nil), terminal: terminal))
      row.source = .processScan
      row.state = .idle
      byID[id] = row
      return row
    }
    guard var s = byID[id] else {
      let created = create(terminal: terminal)
      recordDiagnostic("发现运行中的 Antigravity CLI 会话 \(pid)（\(created.projectName)），等待其 hook 事件。")
      return
    }
    if s.state == .ended {
      var merged = s.terminal
      merged.merge(terminal)
      _ = create(terminal: merged)
      recordDiagnostic("Antigravity CLI 会话 \(pid)（\(s.projectName)）结束了上一个对话但仍在运行，等待新对话的 hook 事件。")
      return
    }
    if s.terminal.tty == nil { s.terminal.tty = terminal.tty }
    if s.terminal.tmuxPane == nil, let pane = terminal.tmuxPane { s.terminal.tmuxPane = pane }
    if s.cwd == nil, let cwd {
      s.cwd = cwd
      s.projectName = Session.projectName(cwd: cwd)
    }
    updateSession(s, forKey: id)
  }

  func adoptScannedAgyConversation(pid: Int32, conversationID: String) {
    let id = Session.key(kind: .agy, pid: pid, sessionId: conversationID)
    guard var row = byID[id], row.currentSessionId.hasPrefix(Self.pendingSessionPrefix) else { return }
    row.currentSessionId = conversationID
    updateSession(row, forKey: id)
  }

  /// A tool permission prompt appeared without a hook (Agy has no PermissionRequest hook).
  public func applyExternalPermission(id: String, message: String, at: Date) {
    guard let s = byID[id], s.state == .working else { return }
    let event = AgentEvent(
      kind: s.kind, sessionId: s.currentSessionId, agentPid: s.pid, at: at,
      type: .permissionRequested(tool: nil, message: message))
    do {
      byID[id] = try SessionReducer.reduce(s, event)
      recordDiagnostic("会话 \(id) 的终端正在等待权限确认，已按窗格内容更新状态。")
    } catch { report(error, context: "按窗格更新权限状态失败") }
  }

  /// The user approved a permission prompt (Agy fires no hook until PostToolUse completes).
  public func applyExternalPermissionApproved(id: String, at: Date) {
    guard var s = byID[id], s.state == .needsPermission else { return }
    s.state = .working
    s.stateSince = at
    s.lastEventAt = max(s.lastEventAt, at)
    s.attentionMessage = nil
    byID[id] = s
    recordDiagnostic("会话 \(id) 的权限提示已消失且仍在运行，已按终端窗格恢复为工作中。")
  }

  /// A turn ended without a hook (Codex/Agy Esc interrupt or permission deny) or its Stop was missed.
  public func applyExternalTurnEnd(id: String, aborted: Bool, at: Date, source: String? = nil) {
    guard let s = byID[id] else { return }
    let event = AgentEvent(
      kind: s.kind, sessionId: s.currentSessionId, agentPid: s.pid, at: at,
      type: aborted ? .interrupted : .stop)
    let label = source ?? (s.kind == .agy ? "终端窗格" : "rollout")
    do {
      byID[id] = try SessionReducer.reduce(s, event)
      recordDiagnostic("会话 \(id) 的回合已\(aborted ? "被中断" : "结束")但没有 hook 事件，已按 \(label) 修正。")
    } catch { report(error, context: "按 \(label) 修正会话状态失败") }
  }

  /// How long hooks must be quiet before the Claude session file may correct the state.
  static let hookQuietSeconds: TimeInterval = 3

  public func reconcile(files: [ClaudeSessionFile], liveness: [Int32: Bool], now: Date) {
    for file in files {
      guard liveness[file.pid] == true else { continue }
      let id = Session.key(kind: .claude, pid: file.pid, sessionId: file.sessionID)
      if byID[id] == nil {
        let event = AgentEvent(
          sessionId: file.sessionID, agentPid: file.pid, cwd: file.cwd, at: now,
          type: .sessionStart(reason: nil))
        var created = Session(event: event)
        created.source = .sessionFileOnly
        created.state = file.turnRunning.map { $0 ? .working : .idle } ?? .unknown
        byID[id] = created
        recordDiagnostic("会话 \(file.pid) 尚无 hook 事件，已使用会话文件补建；权限等待状态无法由文件判断。")
      }
      guard var s = byID[id] else { preconditionFailure("session must exist after creation") }
      if s.source == .sessionFileOnly, s.currentSessionId != file.sessionID {
        s.currentSessionId = file.sessionID
        s.usage = nil
        s.title = nil
        s.lastAssistantSnippet = nil
        s.currentTool = nil
        s.runningSubagents = 0
        s.transcriptPath = nil
        recordDiagnostic("文件补建会话 \(file.pid) 的 sessionId 已变化，已清除旧摘要。")
      }
      s.explicitName = file.name
      if let cwd = file.cwd {
        s.cwd = cwd
        s.projectName = Session.projectName(cwd: cwd)
      }
      if let tmux = file.tmux { s.terminal.tmuxPane = tmux }
      s.terminal.entrypoint = file.entrypoint
      s.rawStatus = file.status
      // Esc interrupts fire no hook, often within a second of the last one: any file status newer
      // than the last hook counts, once hooks have been quiet long enough to have caught up.
      if let updatedAt = file.statusUpdatedAt, updatedAt > s.lastEventAt,
        now.timeIntervalSince(s.lastEventAt) >= Self.hookQuietSeconds
      {
        if file.turnRunning == false, s.state == .working {
          s.state = .done
          s.unread = true
          s.stateSince = now
          s.currentTool = nil
          recordDiagnostic("会话 \(file.pid) 的 hook 状态已过期；根据较新的会话文件修正为完成。")
        } else if file.turnRunning == true, s.state == .idle || s.state == .done {
          s.state = .working
          s.stateSince = now
          s.attentionMessage = nil
          recordDiagnostic("会话 \(file.pid) 的 hook 状态已过期；根据较新的会话文件修正为工作中。")
        }
      }
      updateSession(s, forKey: id)
    }
    for (id, var s) in byID {
      if let pid = s.pid, liveness[pid] == false, s.state != .ended {
        s.state = .ended
        s.stateSince = now
        s.endedAt = now
        s.currentTool = nil
        s.attentionMessage = nil
        updateSession(s, forKey: id)
      }
      if let ended = s.endedAt, now.timeIntervalSince(ended) >= 30 {
        byID.removeValue(forKey: id)
      } else if s.pid == nil, s.state != .working, now.timeIntervalSince(s.lastEventAt) > 1800 {
        byID.removeValue(forKey: id)
      }
    }
  }
}
