import Darwin
import Foundation
import SMProtocol

/// Keeps each row's `SessionUsage` current by reading its transcript's new lines (a few seconds
/// apart; transcripts are only appended to). A new thread or transcript starts a new count.
public actor UsageTracker {
  struct Meter {
    var thread: String
    var path: String
    var url: URL
    var reader: UsageReader
    var total = TokenUsage()
    var lastValue: SessionUsage?
  }

  private var meters: [String: Meter] = [:]
  private var agyContextCache: [Int32: (mtime: Date?, context: AgyContext?)] = [:]
  private let home: URL

  public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

  private func cachedAgyContext(for session: Session) -> AgyContext? {
    guard session.kind == .agy, let pid = session.pid else { return nil }
    let url = home.appendingPathComponent(".session-monitor/agy-context/\(pid).json")
    var st = stat()
    let mtime: Date? = stat(url.path, &st) == 0
      ? Date(
        timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)
          + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
      : nil
    let context: AgyContext?
    if let cached = agyContextCache[pid], cached.mtime == mtime {
      context = cached.context
    } else {
      let loaded = AgyContext.current(for: session, home: home)
      agyContextCache[pid] = (mtime, loaded)
      context = loaded
    }
    guard let context, context.conversationID == session.currentSessionId else { return nil }
    return context
  }

  /// Usage of each session whose transcript exists, keyed by session id.
  public func update(_ sessions: [Session]) -> [String: SessionUsage] {
    var result: [String: SessionUsage] = [:]
    meters = meters.filter { id, _ in sessions.contains { $0.id == id } }
    let activePIDs = Set(sessions.compactMap(\.pid))
    agyContextCache = agyContextCache.filter { activePIDs.contains($0.key) }
    for session in sessions {
      let context = cachedAgyContext(for: session)
      if let context {
        result[session.id] = SessionUsage(
          total: TokenUsage(), model: nil, contextTokens: context.tokens, contextWindow: context.window)
      }
      let existingMeter = meters[session.id]
      let located: URL?
      if let existingMeter, existingMeter.thread == session.currentSessionId,
        session.transcriptPath == nil || session.transcriptPath == existingMeter.path
      {
        located = existingMeter.url
      } else {
        switch session.kind {
        case .claude: located = try? ClaudeSource.transcript(of: session, home: home)
        case .codex: located = session.transcriptPath.map { URL(fileURLWithPath: $0) }
        case .pi: located = try? PiSource.transcript(of: session, home: home)
        case .agy: located = AgySource.transcript(of: session, home: home)
        }
      }
      var st = stat()
      guard let url = located, stat(url.path, &st) == 0 else {
        meters.removeValue(forKey: session.id)
        continue
      }
      let fileSize = UInt64(max(0, st.st_size))
      var meter = existingMeter
      if meter == nil || meter?.thread != session.currentSessionId || meter?.path != url.path {
        meter = Meter(
          thread: session.currentSessionId, path: url.path, url: url,
          reader: UsageReader(kind: session.kind))
      }
      guard var current = meter else { continue }
      if UInt64(fileSize) == current.reader.offset, let cached = current.lastValue {
        if let context {
          result[session.id] = SessionUsage(
            total: cached.total, model: cached.model, contextTokens: context.tokens,
            contextWindow: context.window)
        } else {
          result[session.id] = cached
        }
        continue
      }
      var added = TokenUsage()
      do {
        if try !current.reader.read(url, { added += $0.usage }) {
          current = Meter(
            thread: session.currentSessionId, path: url.path, url: url,
            reader: UsageReader(kind: session.kind))
          _ = try current.reader.read(url) { added += $0.usage }
        }
      } catch {
        continue  // unreadable for now; keep the previous count and try again next time
      }
      current.total += added
      let contextTokens = context?.tokens ?? current.reader.contextTokens
      if !current.total.isZero || contextTokens != nil {
        let value = SessionUsage(
          total: current.total, model: current.reader.model, contextTokens: contextTokens,
          contextWindow: context?.window ?? current.reader.contextWindow)
        current.lastValue = value
        result[session.id] = value
      }
      meters[session.id] = current
    }
    return result
  }
}
