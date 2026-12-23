import Foundation
import SMProtocol
import Testing

@testable import SMCore

/// Built from a real Codex CLI 0.163.0 session (docs/payload-samples/timelines/codex-probe*.jsonl).
@Suite struct CodexTests {
  private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  private static let rollout = root.appendingPathComponent(
    "docs/payload-samples/timelines/codex-probe-rollout.jsonl")

  private func timeline() throws -> [HookEnvelope] {
    let data = try Data(
      contentsOf: Self.root.appendingPathComponent("docs/payload-samples/timelines/codex-probe.jsonl"))
    return try data.split(separator: 10).map {
      try JSONDecoder().decode(HookEnvelope.self, from: Data($0))
    }
  }

  @Test @MainActor func realCodexTimeline() throws {
    let store = SessionStore()
    let events = try timeline()
    #expect(events.count == 19)
    var states: [(String, Session)] = []
    for envelope in events {
      let session = try store.apply(CodexSource().normalize(envelope))
      states.append((envelope.payload["hook_event_name"]?.string ?? "?", session))
    }
    // One row for the whole session, keyed by the TUI process.
    #expect(store.sessions.count == 1)
    #expect(store.sessions.first?.id == "codex:84234")
    #expect(store.sessions.first?.kind == .codex)
    // Turn 1: Stop carries last_assistant_message.
    #expect(states[2].0 == "Stop" && states[2].1.state == .done && states[2].1.unread)
    #expect(states[2].1.lastAssistantSnippet == "OK")
    // Tool turn: Bash summary, then back to working.
    #expect(states[4].1.currentTool == "Bash: touch /tmp/sm-codex-probe-outside.txt")
    // Sandbox denial: Stop with a null last_assistant_message keeps the previous snippet.
    #expect(states[10].0 == "Stop" && states[10].1.state == .done)
    // Escalation: PermissionRequest uses tool_input.description, then auto-approval resumes work.
    #expect(states[13].0 == "PermissionRequest" && states[13].1.state == .needsPermission)
    #expect(states[13].1.attentionMessage?.hasPrefix("May I create the requested empty file") == true)
    #expect(states[14].0 == "PostToolUse" && states[14].1.state == .working)
    // Interrupted turn: no hook after PreToolUse, so the session still looks busy...
    #expect(states[17].0 == "PreToolUse" && states[17].1.state == .working)
    #expect(states[18].0 == "SessionEnd" && states[18].1.state == .ended)
  }

  @Test @MainActor func interruptedTurnIsResolvedFromRollout() async throws {
    let store = SessionStore()
    // Mirrors the interrupted turn (last hook 09:56:39Z) with a live pid so liveness keeps it.
    let lastHook = Date(timeIntervalSince1970: 1_792_403_799)
    for (offset, type) in [EventType.promptSubmitted, .toolStart(name: "Bash", summary: "sleep 30")]
      .enumerated()
    {
      try store.apply(
        AgentEvent(
          kind: .codex, sessionId: "01a15393", agentPid: getpid(),
          transcriptPath: Self.rollout.path, at: lastHook.addingTimeInterval(Double(offset - 1)),
          type: type))
    }
    #expect(store.sessions.first?.state == .working)
    try await CodexSource(discover: { [] }).reconcile(store: store)
    #expect(store.sessions.count == 1)
    #expect(store.sessions.first?.state == .idle)
    #expect(store.sessions.first?.unread == false)
  }

  @Test func rolloutReader() throws {
    #expect(
      try CodexRolloutReader.lastTurnEnd(Self.rollout)?.aborted == true)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "sm-rollout-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func file(_ name: String, _ text: String) throws -> URL {
      let url = directory.appendingPathComponent(name)
      try Data(text.utf8).write(to: url)
      return url
    }
    let started = #"{"timestamp":"2026-10-19T09:56:36.000Z","type":"event_msg","payload":{"type":"task_started"}}"#
    let complete = #"{"timestamp":"2026-10-19T09:56:40.000Z","type":"event_msg","payload":{"type":"task_complete"}}"#
    #expect(try CodexRolloutReader.lastTurnEnd(file("running.jsonl", complete + "\n" + started + "\n")) == nil)
    let done = try CodexRolloutReader.lastTurnEnd(file("done.jsonl", started + "\n" + complete + "\n"))
    #expect(done?.aborted == false)
    // A partially written last line (no trailing newline) is skipped; a corrupt line that is
    // fully written (newline-terminated) is an error, not something to skip.
    #expect(
      try CodexRolloutReader.lastTurnEnd(file("partial.jsonl", complete + "\n" + #"{"type":"ev"#))?
        .aborted == false)
    #expect(throws: (any Error).self) {
      try CodexRolloutReader.lastTurnEnd(file("corrupt.jsonl", started + "\n" + "{broken\n"))
    }
  }

  @Test func desktopAppThreadsAreKeyedBySessionAndJumpToApp() throws {
    let payload = try JSONDecoder().decode(
      JSONValue.self,
      from: Data(#"{"session_id":"thread-1","hook_event_name":"UserPromptSubmit","cwd":"/w"}"#.utf8))
    let event = try CodexSource().normalize(
      HookEnvelope(source: "codex", agentPid: 38970, env: ["TTY": nil], payload: payload))
    #expect(event.agentPid == nil)
    #expect(event.key == "codex:sid:thread-1")
    #expect(event.terminal.termProgram == CodexSource.desktopProgram)
    #expect(
      try TerminalPolicy.activationBundle(
        program: event.terminal.termProgram, running: [CodexSource.desktopBundleID])
        == CodexSource.desktopBundleID)
  }

  @Test func claudeStopAlsoCarriesAssistantMessage() throws {
    let payload = try JSONDecoder().decode(
      JSONValue.self,
      from: Data(
        #"{"session_id":"s","hook_event_name":"Stop","last_assistant_message":"**已修复** `login`"}"#.utf8))
    let event = try ClaudeSource().normalize(
      HookEnvelope(source: "claude", agentPid: 7, env: ["TTY": "/dev/ttys001"], payload: payload))
    let session = try SessionReducer.reduce(nil, event)
    #expect(session.state == .done && session.lastAssistantSnippet == "已修复 login")
  }

  @Test func interruptedEventGoesIdle() throws {
    var s = try SessionReducer.reduce(
      nil, AgentEvent(kind: .codex, sessionId: "s", agentPid: 1, type: .promptSubmitted))
    s = try SessionReducer.reduce(
      s, AgentEvent(kind: .codex, sessionId: "s", agentPid: 1, type: .interrupted))
    #expect(s.state == .idle && !s.unread && s.currentTool == nil)
  }

  @Test func discoveryClassifiesRealArgvShapes() {
    func classify(_ args: [String]) -> CodexProcess? {
      CodexDiscovery.classify(pid: 1, tty: "/dev/ttys001", arguments: args, cwd: "/w", startTime: nil)
    }
    #expect(classify(["codex"])?.resumeID == nil)
    #expect(classify(["codex", "resume", "01a13e35-92f1"])?.resumeID == "01a13e35-92f1")
    #expect(classify(["codex", "-c", "model_reasoning_effort=low"]) != nil)
    #expect(classify(["codex", "exec", "fix the tests"]) != nil)
    #expect(classify(["/x/bin/codex", "app-server", "--listen", "unix://"]) == nil)
    #expect(classify(["codex", "agents"]) == nil)
    #expect(classify(["codex", "sandbox", "-c", "x"]) == nil)
  }

  @Test func rolloutIndexFindsByResumeIDThenDirectory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "sm-codex-index-\(UUID().uuidString.prefix(8))")
    let day = root.appendingPathComponent("2026/10/20")
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func rollout(_ id: String, cwd: String) throws -> URL {
      let url = day.appendingPathComponent("rollout-2026-10-20T09-00-00-\(id).jsonl")
      let meta = #"{"type":"session_meta","payload":{"id":"\#(id)","cwd":"\#(cwd)"}}"#
      try Data((meta + "\n").utf8).write(to: url)
      return url
    }
    let a = try rollout("aaaa", cwd: "/work/demucs")
    _ = try rollout("bbbb", cwd: "/work/meitu")
    let byResume = CodexProcess(pid: 1, tty: "/dev/ttys1", cwd: "/x", startTime: nil, resumeID: "aaaa")
    let found = CodexRolloutIndex.find(for: byResume, root: root)
    #expect(found?.sessionID == "aaaa")
    #expect(found.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath() } == a.resolvingSymlinksInPath())
    let byDirectory = CodexProcess(pid: 2, tty: "/dev/ttys2", cwd: "/work/meitu", startTime: nil)
    #expect(CodexRolloutIndex.find(for: byDirectory, root: root)?.sessionID == "bbbb")
    // A TUI started after the newest rollout has not had its first prompt yet.
    let fresh = CodexProcess(
      pid: 3, tty: "/dev/ttys3", cwd: "/work/meitu", startTime: Date().addingTimeInterval(60))
    #expect(CodexRolloutIndex.find(for: fresh, root: root) == nil)
    // A row waiting since after the newest rollout (after /new) does not re-adopt it.
    #expect(CodexRolloutIndex.find(for: byDirectory, after: Date().addingTimeInterval(60), root: root) == nil)
  }

  @Test func rolloutIndexFindsResumedRolloutInHistoricalDateDirectory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "sm-codex-resumed-\(UUID().uuidString.prefix(8))")
    let oldDay = root.appendingPathComponent("2025/01/01")
    let today = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    let todayPath = String(
      format: "%04d/%02d/%02d", today.year ?? 2026, today.month ?? 1, today.day ?? 1)
    let newDay = root.appendingPathComponent(todayPath)
    try FileManager.default.createDirectory(at: oldDay, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: newDay, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let resumedFile = oldDay.appendingPathComponent("rollout-resumed.jsonl")
    let staleFile = oldDay.appendingPathComponent("rollout-stale.jsonl")
    let newFile = newDay.appendingPathComponent("rollout-new.jsonl")
    try Data("{}".utf8).write(to: resumedFile)
    try Data("{}".utf8).write(to: staleFile)
    try Data("{}".utf8).write(to: newFile)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-172_800)], ofItemAtPath: staleFile.path)

    let since = Date().addingTimeInterval(-3600)
    let recent = CodexRolloutIndex.recentRollouts(root: root, since: since).map(\.lastPathComponent)
    #expect(recent.contains("rollout-resumed.jsonl"))
    #expect(recent.contains("rollout-new.jsonl"))
    #expect(!recent.contains("rollout-stale.jsonl"))
  }

  @Test @MainActor func scannedRowsStayUntilProcessExitsAndYieldToHooks() throws {
    let store = SessionStore()
    let process = CodexProcess(pid: getpid(), tty: "/dev/ttys023", cwd: "/work/p", startTime: nil)
    store.upsertScannedCodex(
      process, sessionID: nil, rolloutPath: nil, tmuxPane: "%12", running: nil, now: Date())
    var row = try #require(store.sessions.first)
    #expect(row.id == "codex:\(getpid())" && row.source == .processScan && row.state == .idle)
    #expect(row.terminal.tmuxPane == "%12" && row.terminal.tty == "/dev/ttys023")
    // Busy/idle from the rollout for scan-only rows.
    store.upsertScannedCodex(process, sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: true, now: Date())
    #expect(store.sessions.first?.state == .working)
    store.upsertScannedCodex(process, sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: false, now: Date())
    row = try #require(store.sessions.first)
    #expect(row.state == .done && row.unread)
    // The first hook event takes over the same row (pending id replaced by the real thread id).
    let hooked = try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a15393", agentPid: getpid(), at: Date().addingTimeInterval(1),
        type: .promptSubmitted))
    #expect(store.sessions.count == 1 && hooked.source == .hooks && hooked.state == .working)
    // Later scans never override hook-driven state.
    store.upsertScannedCodex(process, sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: false, now: Date())
    #expect(store.sessions.first?.state == .working)
    // Idle for hours: still listed (no 30-minute expiry for pid rows); gone only when pid dies.
    store.reconcile(files: [], liveness: [getpid(): true], now: Date().addingTimeInterval(7200))
    #expect(store.sessions.count == 1)
    store.reconcile(files: [], liveness: [getpid(): false], now: Date().addingTimeInterval(7200))
    #expect(store.sessions.first?.state == .ended)
  }

  /// Real case (meitu, 2026-10-20): `webrun` tool hooks run outside the codex process tree, so
  /// sm-hook finds no agent. They must not mark the terminal session as desktop-hosted.
  @Test @MainActor func hooksWithoutAgentKeepTheTerminalRow() throws {
    let store = SessionStore()
    func envelope(_ event: String, pid: Int32?, tty: String?, tool: String? = nil) throws -> HookEnvelope {
      let toolPart = tool.map { #","tool_name":"\#($0)","tool_input":{}"# } ?? ""
      let payload = try JSONDecoder().decode(
        JSONValue.self,
        from: Data(#"{"session_id":"meitu-1","hook_event_name":"\#(event)","cwd":"/work/meitu"\#(toolPart)}"#.utf8))
      return HookEnvelope(
        source: "codex", agentPid: pid, env: ["TTY": tty, "TERM_PROGRAM": tty == nil ? nil : "ghostty"],
        payload: payload)
    }
    try store.apply(CodexSource().normalize(envelope("UserPromptSubmit", pid: 96387, tty: "/dev/ttys014")))
    let toolEvent = try CodexSource().normalize(envelope("PreToolUse", pid: nil, tty: nil, tool: "webrun"))
    #expect(toolEvent.terminal.termProgram == nil)
    let row = try store.apply(toolEvent)
    #expect(store.sessions.count == 1 && row.id == "codex:96387")
    #expect(row.terminal.termProgram == "ghostty" && row.terminal.tty == "/dev/ttys014")
    #expect(try Jumper.target(for: row) == .local(cwd: "/work/meitu", tty: "/dev/ttys014", termProgram: "ghostty"))
  }

  /// Real case (libtv, 2026-10-20): hooks of a Codex TUI arrived without a usable pid before the
  /// process-scan row knew its session id, producing two rows for one session.
  @MainActor @Test func sessionIDRowsMergeIntoProcessRow() throws {
    let store = SessionStore()
    let base = Date()
    // Desktop-classified events (pid present, no tty) → keyed by session id.
    for (offset, type) in [EventType.sessionStart(reason: "resume"), .promptSubmitted].enumerated() {
      try store.apply(
        AgentEvent(
          kind: .codex, sessionId: "01a156ed", agentPid: nil, cwd: "/work/libtv",
          at: base.addingTimeInterval(Double(offset)), type: type,
          terminal: TerminalInfo(termProgram: CodexSource.desktopProgram)))
    }
    // The process scan finds the TUI and, via the rollout, the same session id.
    let process = CodexProcess(pid: getpid(), tty: "/dev/ttys006", cwd: "/work/libtv", startTime: nil)
    store.upsertScannedCodex(
      process, sessionID: "01a156ed", rolloutPath: nil, tmuxPane: nil, running: nil,
      now: base.addingTimeInterval(-10))
    #expect(store.sessions.count == 2)
    store.mergeSessionIDDuplicates()
    let row = try #require(store.sessions.first)
    #expect(store.sessions.count == 1 && row.id == "codex:\(getpid())")
    #expect(row.state == .working && row.source == .hooks)  // newer hook state wins
    #expect(row.terminal.tty == "/dev/ttys006" && row.terminal.termProgram == nil)
    // Later events without a pid attach by session id but cannot rewrite the terminal.
    let later = try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a156ed", agentPid: nil, at: base.addingTimeInterval(5),
        type: .toolStart(name: "webrun", summary: nil),
        terminal: TerminalInfo(termProgram: CodexSource.desktopProgram)))
    #expect(store.sessions.count == 1 && later.terminal.termProgram == nil)
    #expect(try Jumper.target(for: later) != .app(termProgram: CodexSource.desktopProgram))
  }

  /// Real case (linker-face-recognition, 2026-10-21): a fresh TUI was found before its first
  /// prompt (no rollout yet, pending id). Its daemon-run hooks carry no pid and built a second,
  /// "desktop" row without the outside-tmux badge.
  @MainActor @Test func pidlessHooksOfFreshTUIAttachToItsRow() throws {
    let store = SessionStore()
    let base = Date()
    let process = CodexProcess(pid: getpid(), tty: "/dev/ttys013", cwd: "/work/linker", startTime: nil)
    store.upsertScannedCodex(process, sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: nil, now: base)
    #expect(store.sessions.first?.currentSessionId.hasPrefix(SessionStore.pendingSessionPrefix) == true)
    let row = try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a15c5f", agentPid: nil, cwd: "/work/linker",
        at: base.addingTimeInterval(1), type: .promptSubmitted,
        terminal: TerminalInfo(termProgram: CodexSource.desktopProgram)))
    #expect(store.sessions.count == 1 && row.id == "codex:\(getpid())")
    #expect(row.currentSessionId == "01a15c5f" && row.state == .working)
    #expect(row.terminal.termProgram == nil && row.terminal.tmuxPane == nil && row.terminal.tty == "/dev/ttys013")
  }

  @MainActor @Test func pendingTUIMatchIsSkippedWhenAmbiguous() throws {
    let store = SessionStore()
    for (pid, tty) in [(Int32(101), "/dev/ttys1"), (Int32(102), "/dev/ttys2")] {
      store.upsertScannedCodex(
        CodexProcess(pid: pid, tty: tty, cwd: "/work/same", startTime: nil),
        sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: nil, now: Date())
    }
    let row = try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "t1", agentPid: nil, cwd: "/work/same",
        at: Date().addingTimeInterval(1), type: .promptSubmitted))
    #expect(store.sessions.count == 3 && row.id == "codex:sid:t1")
  }

  /// When the hooks came first, the rollout found on a later scan names the thread and the two
  /// rows merge.
  @MainActor @Test func laterRolloutAdoptsThreadAndMerges() throws {
    let store = SessionStore()
    let base = Date()
    let process = CodexProcess(pid: getpid(), tty: "/dev/ttys013", cwd: "/work/linker", startTime: nil)
    try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a15c5f", agentPid: nil, cwd: "/work/linker", at: base,
        type: .promptSubmitted, terminal: TerminalInfo(termProgram: CodexSource.desktopProgram)))
    store.upsertScannedCodex(process, sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: nil, now: base)
    store.mergeSessionIDDuplicates()
    #expect(store.sessions.count == 2)
    store.upsertScannedCodex(
      process, sessionID: "01a15c5f", rolloutPath: "/r.jsonl", tmuxPane: nil, running: nil, now: base)
    store.mergeSessionIDDuplicates()
    let row = try #require(store.sessions.first)
    #expect(store.sessions.count == 1 && row.id == "codex:\(getpid())" && row.terminal.termProgram == nil)
  }

  /// Real case (app-package, 2026-10-22): /new in a running TUI ended its thread (SessionEnd).
  /// The row was dropped after 30s, re-found with the old thread's rollout, and the new thread's
  /// pid-less hooks built a second row that could not jump.
  @MainActor @Test func newThreadInRunningTUIStaysOnItsRow() throws {
    let store = SessionStore()
    let base = Date()
    let process = CodexProcess(pid: getpid(), tty: "/dev/ttys011", cwd: "/work/app", startTime: nil)
    store.upsertScannedCodex(
      process, sessionID: "old", rolloutPath: "/old.jsonl", tmuxPane: "%6", running: nil, now: base)
    try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "old", agentPid: nil, cwd: "/work/app",
        at: base.addingTimeInterval(1), type: .sessionEnd(reason: "other")))
    #expect(store.sessions.first?.state == .ended)
    // The next scan still finds the process: the row waits for the next thread.
    store.upsertScannedCodex(
      process, sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: nil, now: base.addingTimeInterval(2))
    var row = try #require(store.sessions.first)
    #expect(row.state == .idle && row.endedAt == nil && row.transcriptPath == nil)
    #expect(row.currentSessionId.hasPrefix(SessionStore.pendingSessionPrefix))
    #expect(row.terminal.tmuxPane == "%6" && row.terminal.tty == "/dev/ttys011")
    // Not dropped by the 30s rule for ended rows.
    store.reconcile(files: [], liveness: [getpid(): true], now: base.addingTimeInterval(60))
    #expect(store.sessions.count == 1)
    row = try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "new", agentPid: nil, cwd: "/work/app",
        at: base.addingTimeInterval(120), type: .promptSubmitted,
        terminal: TerminalInfo(termProgram: CodexSource.desktopProgram)))
    #expect(store.sessions.count == 1 && row.id == "codex:\(getpid())" && row.currentSessionId == "new")
    #expect(row.terminal.tmuxPane == "%6" && row.terminal.termProgram == nil)
  }

  @MainActor @Test func staleEndedSessionIDRowIsDroppedNotMerged() throws {
    let store = SessionStore()
    try store.apply(
      AgentEvent(kind: .codex, sessionId: "s1", agentPid: nil, at: Date(), type: .sessionEnd(reason: "other")))
    let process = CodexProcess(pid: getpid(), tty: "/dev/ttys023", cwd: "/w", startTime: nil, resumeID: "s1")
    store.upsertScannedCodex(process, sessionID: "s1", rolloutPath: nil, tmuxPane: nil, running: nil, now: Date())
    store.mergeSessionIDDuplicates()
    #expect(store.sessions.count == 1 && store.sessions.first?.state == .idle)
  }

  /// Real case (libtv, 2026-10-20): the auto-review "guardian" sub-agent thread has its own
  /// session id and fired hooks that showed up as a second libtv row.
  @MainActor @Test func guardianSubagentThreadAttachesToParent() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "sm-guardian-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let rollout = directory.appendingPathComponent("rollout-guardian-sub-\(UUID().uuidString.prefix(4)).jsonl")
    let meta = #"{"type":"session_meta","payload":{"id":"sub-1","cwd":"/work/libtv","parent_thread_id":"main-1","source":{"subagent":{"other":"guardian"}}}}"#
    try Data((meta + "\n").utf8).write(to: rollout)
    let store = SessionStore()
    try store.apply(
      AgentEvent(kind: .codex, sessionId: "main-1", agentPid: getpid(), cwd: "/work/libtv",
                 at: Date(), type: .promptSubmitted, terminal: TerminalInfo(tty: "/dev/ttys006")))
    func hook(_ name: String, _ offset: Double) throws -> AgentEvent {
      let payload = try JSONDecoder().decode(
        JSONValue.self,
        from: Data(#"{"session_id":"sub-1","hook_event_name":"\#(name)","cwd":"/work/libtv","transcript_path":"\#(rollout.path)"}"#.utf8))
      return try CodexSource().normalize(
        HookEnvelope(
          source: "codex", receivedAt: (Date().timeIntervalSince1970 + offset) * 1000, agentPid: nil,
          env: ["TTY": nil], payload: payload))
    }
    for (index, name) in ["SessionStart", "UserPromptSubmit", "Stop"].enumerated() {
      let event = try hook(name, Double(index + 1))
      #expect(event.sessionId == "main-1" && event.agentId == "sub-1")
      try store.apply(event)
    }
    #expect(store.sessions.count == 1)
    let row = try #require(store.sessions.first)
    #expect(row.state == .working)  // the guardian's Stop does not end the main turn
    #expect(row.terminal.tty == "/dev/ttys006")
  }

  @Test @MainActor func daemonHooksDoNotFloodMissingPIDDiagnostics() throws {
    let store = SessionStore()
    let base = Date()
    let process = CodexProcess(pid: getpid(), tty: "/dev/ttys031", cwd: "/work/iknow", startTime: base)
    store.upsertScannedCodex(process, sessionID: nil, rolloutPath: nil, tmuxPane: "%4", running: nil, now: base)
    _ = store.drainDiagnostics()

    func daemonHook(_ name: String, offset: Double, tool: String? = nil) throws -> HookEnvelope {
      let toolPart = tool.map { #","tool_name":"\#($0)","tool_input":{"command":"echo hi"}"# } ?? ""
      let payload = try JSONDecoder().decode(
        JSONValue.self,
        from: Data(#"{"session_id":"01a1-daemon","hook_event_name":"\#(name)","cwd":"/work/iknow"\#(toolPart)}"#.utf8))
      return HookEnvelope(
        source: "codex", receivedAt: (base.timeIntervalSince1970 + offset) * 1000,
        agentPid: 44598, env: ["TTY": nil], payload: payload)
    }

    try store.apply(CodexSource().normalize(daemonHook("SessionStart", offset: 1)))
    try store.apply(CodexSource().normalize(daemonHook("UserPromptSubmit", offset: 2)))
    for i in 0..<5 {
      try store.apply(CodexSource().normalize(daemonHook("PreToolUse", offset: 3 + Double(i * 2), tool: "Bash")))
      try store.apply(CodexSource().normalize(daemonHook("PostToolUse", offset: 4 + Double(i * 2), tool: "Bash")))
    }
    try store.apply(CodexSource().normalize(daemonHook("Stop", offset: 20)))

    let diagnostics = store.drainDiagnostics()
    #expect(diagnostics.count == 1)
    #expect(diagnostics.first?.message.contains("已关联对话") == true)
    #expect(!diagnostics.contains { $0.message.contains("hook 缺少 PID") })
    let row = try #require(store.sessions.first)
    #expect(store.sessions.count == 1 && row.id == "codex:\(getpid())")
    #expect(row.state == .done && row.unread)
  }

  @Test @MainActor func resumingExitedSessionWithinThirtySecondsDoesNotCollide() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "sm-codex-resume-\(UUID().uuidString.prefix(8))")
    let day = root.appendingPathComponent("2026/11/24")
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let sid = "01a1ed85-3ac0-7131"
    let rollout = day.appendingPathComponent("rollout-2026-11-24T10-00-00-\(sid).jsonl")
    let meta = #"{"type":"session_meta","payload":{"id":"\#(sid)","cwd":"/work/ModelRelay"}}"#
    try Data((meta + "\n").utf8).write(to: rollout)
    let rolloutDate = Date(timeIntervalSinceNow: -600)
    try FileManager.default.setAttributes([.modificationDate: rolloutDate], ofItemAtPath: rollout.path)

    // Rollout index must find the resumed conversation even though the new TUI started later.
    let newProcess = CodexProcess(
      pid: 27234, tty: "/dev/ttys001", cwd: "/work/ModelRelay", startTime: Date(), resumeID: sid)
    let found = CodexRolloutIndex.find(for: newProcess, root: root)
    #expect(found?.sessionID == sid)

    // Case 1: old TUI (36071) ended within 30s, new TUI (27234) adopts sid via resume scan, then daemon hook arrives.
    let store1 = SessionStore()
    let t0 = Date()
    try store1.apply(AgentEvent(kind: .codex, sessionId: sid, agentPid: 36071, cwd: "/work/ModelRelay", at: t0, type: .sessionEnd(reason: "exit")))
    store1.upsertScannedCodex(newProcess, sessionID: found?.sessionID, rolloutPath: found?.path, tmuxPane: "%1", running: nil, now: t0.addingTimeInterval(2))
    #expect(store1.sessions.map(\.id) == ["codex:27234"])
    let payload = try JSONDecoder().decode(
      JSONValue.self,
      from: Data(#"{"session_id":"\#(sid)","hook_event_name":"UserPromptSubmit","cwd":"/work/ModelRelay"}"#.utf8))
    let daemonEvent = try CodexSource().normalize(
      HookEnvelope(source: "codex", receivedAt: t0.addingTimeInterval(3).timeIntervalSince1970 * 1000, agentPid: 44598, env: ["TTY": nil], payload: payload))
    let row1 = try store1.apply(daemonEvent)
    #expect(row1.id == "codex:27234" && row1.state == .working)
    #expect(store1.lastError == nil)

    // Case 2: daemon hook arrives while old TUI (36071) is .ended and new TUI (27234) is still pending-27234.
    let store2 = SessionStore()
    try store2.apply(AgentEvent(kind: .codex, sessionId: sid, agentPid: 36071, cwd: "/work/ModelRelay", at: t0, type: .sessionEnd(reason: "exit")))
    store2.upsertScannedCodex(newProcess, sessionID: nil, rolloutPath: nil, tmuxPane: "%1", running: nil, now: t0.addingTimeInterval(2))
    let row2 = try store2.apply(daemonEvent)
    #expect(row2.id == "codex:27234" && row2.state == .working)
    #expect(store2.sessions.count == 1)
    #expect(store2.lastError == nil)
  }

  @Test func rolloutIndexSkipsSubagentsSettingsOnlyAndAmbiguousCWDs() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "sm-codex-filter-\(UUID().uuidString.prefix(8))")
    let day = root.appendingPathComponent("2026/12/02")
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let subagent = day.appendingPathComponent("rollout-2026-12-02T10-00-00-sub.jsonl")
    try Data(
      (#"{"type":"session_meta","payload":{"id":"sub","cwd":"/work/ModelRelay","parent_thread_id":"main"}}"#
        + "\n").utf8
    ).write(to: subagent)

    let settingsOnly = day.appendingPathComponent("rollout-2026-12-02T10-00-01-empty.jsonl")
    try Data(
      (#"{"type":"session_meta","payload":{"id":"empty","cwd":"/work/ModelRelay"}}"# + "\n"
        + #"{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"empty"}}"#
        + "\n").utf8
    ).write(to: settingsOnly)

    let process = CodexProcess(pid: 99684, tty: "/dev/ttys001", cwd: "/work/ModelRelay", startTime: nil)
    #expect(CodexRolloutIndex.find(for: process, root: root) == nil)

    let real = day.appendingPathComponent("rollout-2026-12-02T10-00-02-real.jsonl")
    try Data(
      (#"{"type":"session_meta","payload":{"id":"real","cwd":"/work/ModelRelay"}}"# + "\n").utf8
    ).write(to: real)

    #expect(CodexRolloutIndex.find(for: process, root: root)?.sessionID == "real")
    #expect(CodexRolloutIndex.find(for: process, excluding: ["real"], root: root) == nil)

    let twoSameCwd = [
      CodexProcess(pid: 101, tty: "/dev/ttys001", cwd: "/work/ModelRelay", startTime: nil),
      CodexProcess(pid: 102, tty: "/dev/ttys002", cwd: "/work/ModelRelay", startTime: nil),
    ]
    #expect(CodexRolloutIndex.matches(for: twoSameCwd, after: [:], excluding: [], root: root).isEmpty)
  }

  @Test @MainActor func daemonRestartReassociatesSameDirectoryTUIsAndIgnoresStraySessionEnd() throws {
    let store = SessionStore()
    let base = Date()
    let procA = CodexProcess(
      pid: 99684, tty: "/dev/ttys001", cwd: "/work/ModelRelay", startTime: base,
      resumeID: "01a1ed85")
    let procB = CodexProcess(
      pid: 39540, tty: "/dev/ttys002", cwd: "/work/ModelRelay", startTime: base)

    store.upsertScannedCodex(
      procA, sessionID: "01a1ed85", rolloutPath: "/a.jsonl", tmuxPane: "%1", running: false,
      now: base)
    store.upsertScannedCodex(
      procB, sessionID: "01a22b98", rolloutPath: "/b.jsonl", tmuxPane: "%2", running: false,
      now: base)

    // Daemon restart sends SessionEnd to both running TUIs.
    try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a1ed85", agentPid: nil, cwd: "/work/ModelRelay",
        at: base.addingTimeInterval(10), type: .sessionEnd(reason: "other")))
    try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a22b98", agentPid: nil, cwd: "/work/ModelRelay",
        at: base.addingTimeInterval(10), type: .sessionEnd(reason: "other")))

    // Reconcile sees both processes still alive and resets them to pending, preserving previousSessionId.
    store.upsertScannedCodex(
      procA, sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: nil,
      now: base.addingTimeInterval(11))
    store.upsertScannedCodex(
      procB, sessionID: nil, rolloutPath: nil, tmuxPane: nil, running: nil,
      now: base.addingTimeInterval(11))
    #expect(store.byID["codex:99684"]?.previousSessionId == "01a1ed85")
    #expect(store.byID["codex:39540"]?.previousSessionId == "01a22b98")

    // A stray/duplicate SessionEnd must not attach to a pending TUI.
    try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a1ed85", agentPid: nil, cwd: "/work/ModelRelay",
        at: base.addingTimeInterval(12), type: .sessionEnd(reason: "other")))
    #expect(store.byID["codex:99684"]?.state == .idle)
    #expect(store.byID["codex:99684"]?.currentSessionId == "pending-99684")
    store.remove("codex:sid:01a1ed85")

    // Later daemon hooks for 01a1ed85 re-associate unambiguously with codex:99684.
    try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a1ed85", agentPid: nil, cwd: "/work/ModelRelay",
        at: base.addingTimeInterval(20), type: .sessionStart(reason: nil),
        terminal: TerminalInfo(termProgram: CodexSource.desktopProgram)))
    let rowA = try store.apply(
      AgentEvent(
        kind: .codex, sessionId: "01a1ed85", agentPid: nil, cwd: "/work/ModelRelay",
        at: base.addingTimeInterval(21), type: .promptSubmitted,
        terminal: TerminalInfo(termProgram: CodexSource.desktopProgram)))
    #expect(store.sessions.count == 2)
    #expect(rowA.id == "codex:99684" && rowA.currentSessionId == "01a1ed85" && rowA.state == .working)
    #expect(rowA.terminal.tty == "/dev/ttys001" && rowA.terminal.tmuxPane == "%1")
    #expect(rowA.terminal.termProgram == nil)
    #expect(store.byID["codex:39540"]?.currentSessionId == "pending-39540")
  }

  @Test @MainActor func previousSessionIdMergesExistingSessionIDRowIntoProcessScanRow() throws {
    let usage = SessionUsage(
      total: TokenUsage(input: 1000, output: 200), model: "gpt-6.2-astra",
      contextTokens: 36_000, contextWindow: 100_000)
    for guessedID in [nil, "wrong-empty-id"] {
      let store = SessionStore()
      let base = Date()
      try store.apply(
        AgentEvent(
          kind: .codex, sessionId: "01a1ed85", agentPid: nil, cwd: "/work/ModelRelay",
          at: base.addingTimeInterval(5), type: .promptSubmitted,
          terminal: TerminalInfo(termProgram: CodexSource.desktopProgram)))
      store.applyUsage(usage, id: "codex:sid:01a1ed85", sessionID: "01a1ed85")

      let proc = CodexProcess(
        pid: 99684, tty: "/dev/ttys001", cwd: "/work/ModelRelay", startTime: base,
        resumeID: "01a1ed85")
      store.upsertScannedCodex(
        proc, sessionID: guessedID, rolloutPath: nil, tmuxPane: "%1", running: false,
        now: base.addingTimeInterval(10))
      #expect(store.sessions.count == 2)

      store.mergeSessionIDDuplicates()
      let merged = try #require(store.sessions.first)
      #expect(store.sessions.count == 1)
      #expect(merged.id == "codex:99684")
      #expect(merged.currentSessionId == "01a1ed85")
      #expect(merged.state == .working && merged.source == .hooks)
      #expect(merged.usage == usage)
      #expect(merged.terminal.tty == "/dev/ttys001" && merged.terminal.tmuxPane == "%1")
      #expect(merged.terminal.termProgram == nil)
    }
  }

  @Test func bashPreToolUseAllowsEmptyOrMissingCommand() throws {
    let source = CodexSource()
    let inputs: [JSONValue] = [
      .object(["command": .string("")]),
      .object([:]),
      .object(["command": .string("   ")]),
      .null,
    ]
    for (index, toolInput) in inputs.enumerated() {
      let envelope = HookEnvelope(
        source: "codex", receivedAt: 1_000_000 + Double(index * 1000), agentPid: 4097,
        env: ["TTY": "/dev/ttys001"],
        payload: .object([
          "session_id": .string("codex-s1"),
          "hook_event_name": .string("PreToolUse"),
          "tool_name": .string("Bash"),
          "tool_input": toolInput,
        ]))
      let event = try source.normalize(envelope)
      #expect(event.type == .toolStart(name: "Bash", summary: nil))
      let session = try SessionReducer.reduce(nil, event)
      #expect(session.state == .working)
      #expect(session.currentTool == "Bash")
    }
  }
}
