import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// High-level visual state of the desktop pet derived from active sessions.
public enum DesktopPetState: String, Codable, CaseIterable, Sendable {
  case running
  case resting
  case waitingInteraction

  public var displayName: String {
    switch self {
    case .running: "运行中"
    case .resting: "休息中"
    case .waitingInteraction: "等待交互"
    }
  }
}

/// Aggregated session counts and target session driving the desktop pet.
public struct DesktopPetSummary: Equatable, Sendable {
  public let state: DesktopPetState
  public let waitingCount: Int
  public let runningCount: Int
  public let activeCount: Int
  public let targetSessionID: String?

  public init(
    state: DesktopPetState, waitingCount: Int, runningCount: Int, activeCount: Int,
    targetSessionID: String?
  ) {
    self.state = state
    self.waitingCount = waitingCount
    self.runningCount = runningCount
    self.activeCount = activeCount
    self.targetSessionID = targetSessionID
  }
}

/// Evaluates active sessions to determine the desktop pet's current state and target session.
public enum DesktopPetPolicy {
  public static func evaluate(sessions: [Session]) -> DesktopPetSummary {
    let active = sessions.filter { $0.state != .ended }.sorted(by: Session.ordered)
    let waiting = active.filter { $0.state == .needsPermission || $0.state == .needsInput }
    let running = active.filter { $0.state == .working }

    if let target = waiting.first {
      return DesktopPetSummary(
        state: .waitingInteraction,
        waitingCount: waiting.count,
        runningCount: running.count,
        activeCount: active.count,
        targetSessionID: target.id
      )
    }
    if let target = running.first {
      return DesktopPetSummary(
        state: .running,
        waitingCount: 0,
        runningCount: running.count,
        activeCount: active.count,
        targetSessionID: target.id
      )
    }
    return DesktopPetSummary(
      state: .resting,
      waitingCount: 0,
      runningCount: 0,
      activeCount: active.count,
      targetSessionID: nil
    )
  }
}

/// Metadata describing an installed custom pet asset for a specific state.
public struct CustomPetAssetInfo: Equatable, Sendable {
  public let state: DesktopPetState
  public let url: URL
  public let sourceName: String
  public let frameCount: Int
  public let isDirectory: Bool

  public init(
    state: DesktopPetState, url: URL, sourceName: String, frameCount: Int, isDirectory: Bool
  ) {
    self.state = state
    self.url = url
    self.sourceName = sourceName
    self.frameCount = frameCount
    self.isDirectory = isDirectory
  }
}

/// A decoded animation frame and its display duration.
public struct PetAnimationFrame: Sendable {
  public let image: CGImage
  public let duration: TimeInterval

  public init(image: CGImage, duration: TimeInterval) {
    self.image = image
    self.duration = duration
  }
}

/// Manages custom per-state desktop pet assets stored under `~/.session-monitor/pet`.
public enum PetAssetStore {
  private static let maxFileBytes = 20 * 1024 * 1024
  private static let maxFrameCount = 120
  private static let minFrameDuration: TimeInterval = 0.04
  private static let defaultAnimatedDelay: TimeInterval = 0.1
  private static let defaultSequenceDelay: TimeInterval = 0.12
  private static let manifestFileName = "manifest.json"
  private static let framesDirectoryName = "frames"
  private static let singleFileExtensions: Set<String> = [
    "gif", "png", "apng", "jpg", "jpeg", "webp", "heic",
  ]
  private static let folderFrameExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif"]

  private struct Manifest: Codable {
    let sourceName: String
    let frameCount: Int
    let isDirectory: Bool
    let assetName: String
  }

  public static func directory(
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    home.appendingPathComponent(".session-monitor/pet", isDirectory: true)
  }

  public static func status(
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> [DesktopPetState: CustomPetAssetInfo] {
    let root = directory(home: home)
    var result: [DesktopPetState: CustomPetAssetInfo] = [:]
    for state in DesktopPetState.allCases {
      let stateDir = root.appendingPathComponent(state.rawValue, isDirectory: true)
      if let info = readManifestInfo(state: state, stateDir: stateDir) {
        result[state] = info
      }
    }
    return result
  }

  @discardableResult
  public static func install(
    from sourceURL: URL,
    for state: DesktopPetState,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) throws -> CustomPetAssetInfo {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
      throw MonitorError.invalid("Pet asset not found: \(sourceURL.path)")
    }

    let root = directory(home: home)
    try ensurePrivateDirectory(root)

    let stateDir = root.appendingPathComponent(state.rawValue, isDirectory: true)
    let stagingDir = root.appendingPathComponent(".\(state.rawValue)-\(UUID().uuidString)", isDirectory: true)
    try ensurePrivateDirectory(stagingDir)
    defer { try? fm.removeItem(at: stagingDir) }

    let manifest: Manifest
    if isDir.boolValue {
      let frameURLs = try validatedFolderFrames(at: sourceURL)
      let framesDir = stagingDir.appendingPathComponent(framesDirectoryName, isDirectory: true)
      try ensurePrivateDirectory(framesDir)
      for frameURL in frameURLs {
        try fm.copyItem(at: frameURL, to: framesDir.appendingPathComponent(frameURL.lastPathComponent))
      }
      manifest = Manifest(
        sourceName: sourceURL.lastPathComponent,
        frameCount: frameURLs.count,
        isDirectory: true,
        assetName: framesDirectoryName
      )
    } else {
      let frames = try validatedSingleFileFrames(at: sourceURL)
      let ext = sourceURL.pathExtension.lowercased()
      let assetName = "asset.\(ext)"
      try fm.copyItem(at: sourceURL, to: stagingDir.appendingPathComponent(assetName))
      manifest = Manifest(
        sourceName: sourceURL.lastPathComponent,
        frameCount: frames.count,
        isDirectory: false,
        assetName: assetName
      )
    }

    let manifestData = try JSONEncoder().encode(manifest)
    let manifestURL = stagingDir.appendingPathComponent(manifestFileName)
    try manifestData.write(to: manifestURL, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifestURL.path)

    if fm.fileExists(atPath: stateDir.path) {
      try fm.removeItem(at: stateDir)
    }
    try fm.moveItem(at: stagingDir, to: stateDir)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path)

    return CustomPetAssetInfo(
      state: state,
      url: stateDir.appendingPathComponent(manifest.assetName, isDirectory: manifest.isDirectory),
      sourceName: manifest.sourceName,
      frameCount: manifest.frameCount,
      isDirectory: manifest.isDirectory
    )
  }

  @discardableResult
  public static func installPack(
    from directoryURL: URL,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) throws -> [DesktopPetState: CustomPetAssetInfo] {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: directoryURL.path, isDirectory: &isDir), isDir.boolValue else {
      throw MonitorError.invalid("Pet pack directory not found: \(directoryURL.path)")
    }

    let entries = try fm.contentsOfDirectory(
      at: directoryURL,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

    var matched: [DesktopPetState: URL] = [:]
    for entry in entries {
      let isEntryDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
      let stem = (isEntryDir ? entry.lastPathComponent : entry.deletingPathExtension().lastPathComponent)
        .lowercased()
      guard let state = matchState(forStem: stem), matched[state] == nil else { continue }
      matched[state] = entry
    }

    guard !matched.isEmpty else {
      throw MonitorError.invalid("No matching pet assets found in pack: \(directoryURL.path)")
    }

    var installed: [DesktopPetState: CustomPetAssetInfo] = [:]
    for (state, entryURL) in matched {
      installed[state] = try install(from: entryURL, for: state, home: home)
    }
    return installed
  }

  public static func reset(
    _ state: DesktopPetState? = nil,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) throws {
    let fm = FileManager.default
    let root = directory(home: home)
    if let state {
      let stateDir = root.appendingPathComponent(state.rawValue, isDirectory: true)
      if fm.fileExists(atPath: stateDir.path) {
        try fm.removeItem(at: stateDir)
      }
      return
    }
    for candidate in DesktopPetState.allCases {
      let stateDir = root.appendingPathComponent(candidate.rawValue, isDirectory: true)
      if fm.fileExists(atPath: stateDir.path) {
        try fm.removeItem(at: stateDir)
      }
    }
  }

  public static func loadFrames(
    for state: DesktopPetState,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) throws -> [PetAnimationFrame]? {
    let stateDir = directory(home: home).appendingPathComponent(state.rawValue, isDirectory: true)
    guard let info = readManifestInfo(state: state, stateDir: stateDir) else {
      return nil
    }
    if info.isDirectory {
      let frameURLs = try validatedFolderFrames(at: info.url)
      return try frameURLs.map { url in
        let frames = try decodeFrames(from: url, singleFrameOnly: true)
        return PetAnimationFrame(image: frames[0].image, duration: defaultSequenceDelay)
      }
    }
    return try validatedSingleFileFrames(at: info.url)
  }

  // MARK: - Helpers

  private static func ensurePrivateDirectory(_ url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
  }

  private static func readManifestInfo(
    state: DesktopPetState, stateDir: URL
  ) -> CustomPetAssetInfo? {
    let manifestURL = stateDir.appendingPathComponent(manifestFileName)
    guard let data = try? Data(contentsOf: manifestURL),
      let manifest = try? JSONDecoder().decode(Manifest.self, from: data)
    else {
      return nil
    }
    let assetURL = stateDir.appendingPathComponent(
      manifest.assetName, isDirectory: manifest.isDirectory)
    guard FileManager.default.fileExists(atPath: assetURL.path) else { return nil }
    return CustomPetAssetInfo(
      state: state,
      url: assetURL,
      sourceName: manifest.sourceName,
      frameCount: manifest.frameCount,
      isDirectory: manifest.isDirectory
    )
  }

  private static func validatedFolderFrames(at directoryURL: URL) throws -> [URL] {
    let fm = FileManager.default
    let entries = try fm.contentsOfDirectory(
      at: directoryURL,
      includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
      options: [.skipsHiddenFiles]
    )
    let frameURLs = entries
      .filter { url in
        let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
        return isRegular && folderFrameExtensions.contains(url.pathExtension.lowercased())
      }
      .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

    guard !frameURLs.isEmpty else {
      throw MonitorError.invalid("No supported frame images in folder: \(directoryURL.path)")
    }
    guard frameURLs.count <= maxFrameCount else {
      throw MonitorError.invalid("Too many frames (\(frameURLs.count) > \(maxFrameCount))")
    }
    for frameURL in frameURLs {
      try validateFileSize(at: frameURL)
      _ = try decodeFrames(from: frameURL, singleFrameOnly: true)
    }
    return frameURLs
  }

  private static func validatedSingleFileFrames(at fileURL: URL) throws -> [PetAnimationFrame] {
    let ext = fileURL.pathExtension.lowercased()
    guard singleFileExtensions.contains(ext) else {
      throw MonitorError.invalid("Unsupported pet asset extension: .\(ext)")
    }
    try validateFileSize(at: fileURL)
    return try decodeFrames(from: fileURL, singleFrameOnly: false)
  }

  private static func validateFileSize(at fileURL: URL) throws {
    let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
    guard let size = values.fileSize, size > 0, size <= maxFileBytes else {
      throw MonitorError.invalid("Pet asset exceeds 20 MB limit or is empty: \(fileURL.lastPathComponent)")
    }
  }

  private static func decodeFrames(
    from fileURL: URL, singleFrameOnly: Bool
  ) throws -> [PetAnimationFrame] {
    guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
      throw MonitorError.invalid("Unable to open image: \(fileURL.lastPathComponent)")
    }
    let count = CGImageSourceGetCount(source)
    guard count > 0 else {
      throw MonitorError.invalid("Image contains no frames: \(fileURL.lastPathComponent)")
    }
    let targetCount = singleFrameOnly ? 1 : count
    guard targetCount <= maxFrameCount else {
      throw MonitorError.invalid("Image exceeds max \(maxFrameCount) frames: \(count)")
    }

    var frames: [PetAnimationFrame] = []
    frames.reserveCapacity(targetCount)
    for index in 0..<targetCount {
      guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, nil) else {
        throw MonitorError.invalid("Failed to decode frame \(index) of \(fileURL.lastPathComponent)")
      }
      let duration = singleFrameOnly ? defaultSequenceDelay : frameDuration(from: source, at: index)
      frames.append(PetAnimationFrame(image: cgImage, duration: duration))
    }
    return frames
  }

  private static func frameDuration(from source: CGImageSource, at index: Int) -> TimeInterval {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
    else {
      return defaultAnimatedDelay
    }
    let dictionaries: [(CFString, CFString, CFString)] = [
      (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
      (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
      (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
    ]
    for (dictKey, unclampedKey, clampedKey) in dictionaries {
      guard let dict = properties[dictKey] as? [CFString: Any] else { continue }
      let raw = (dict[unclampedKey] as? Double) ?? (dict[clampedKey] as? Double)
      if let raw, raw > 0 {
        return max(raw, minFrameDuration)
      }
    }
    return defaultAnimatedDelay
  }

  private static func matchState(forStem stem: String) -> DesktopPetState? {
    // Check waitingInteraction keywords before running/resting; prefixes are matched case-insensitively.
    let table: [(DesktopPetState, [String])] = [
      (.waitingInteraction, ["waitinginteraction", "waiting", "interaction", "attention"]),
      (.running, ["running", "working", "work"]),
      (.resting, ["resting", "idle", "sleep"]),
    ]
    for (state, keywords) in table {
      if keywords.contains(where: { stem == $0 || stem.hasPrefix($0) }) {
        return state
      }
    }
    return nil
  }
}
