import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import SMCore

@Suite struct DesktopPetTests {
  private func makeSession(
    id: String,
    state: SessionState,
    stateSince: TimeInterval
  ) -> Session {
    let at = Date(timeIntervalSince1970: stateSince)
    var session = Session(
      event: AgentEvent(
        kind: .claude,
        sessionId: id,
        agentPid: nil,
        cwd: "/tmp/\(id)",
        at: at,
        type: .sessionStart(reason: nil)
      )
    )
    session.state = state
    session.stateSince = at
    return session
  }

  private func makeSolidCGImage(width: Int = 8, height: Int = 8, red: UInt8) throws -> CGImage {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    for idx in stride(from: 0, to: pixels.count, by: 4) {
      pixels[idx] = red
      pixels[idx + 1] = 100
      pixels[idx + 2] = 200
      pixels[idx + 3] = 255
    }
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let data = Data(pixels)
    guard
      let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
      )
    else {
      throw MonitorError.invalid("Failed to construct test CGImage")
    }
    return image
  }

  private func writePNG(to url: URL, red: UInt8 = 200) throws {
    let image = try makeSolidCGImage(red: red)
    guard
      let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
      )
    else {
      throw MonitorError.invalid("Failed to create PNG destination")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw MonitorError.invalid("Failed to finalize PNG")
    }
  }

  private func writeAnimatedGIF(to url: URL, frameDelays: [Double]) throws {
    guard
      let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.gif.identifier as CFString, frameDelays.count, nil
      )
    else {
      throw MonitorError.invalid("Failed to create GIF destination")
    }
    let gifProps: [CFString: Any] = [
      kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
    ]
    CGImageDestinationSetProperties(destination, gifProps as CFDictionary)

    for (index, delay) in frameDelays.enumerated() {
      let image = try makeSolidCGImage(red: UInt8((index * 50 + 40) % 255))
      let frameProps: [CFString: Any] = [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]
      ]
      CGImageDestinationAddImage(destination, image, frameProps as CFDictionary)
    }
    guard CGImageDestinationFinalize(destination) else {
      throw MonitorError.invalid("Failed to finalize GIF")
    }
  }

  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("DesktopPetTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test func policyWaitingBeatsRunningAndRestingAndIgnoresEnded() {
    let endedWaiting = makeSession(id: "ended", state: .ended, stateSince: 10)
    let working = makeSession(id: "work", state: .working, stateSince: 20)
    let needsInput = makeSession(id: "input", state: .needsInput, stateSince: 30)
    let needsPerm = makeSession(id: "perm", state: .needsPermission, stateSince: 40)
    let done = makeSession(id: "done", state: .done, stateSince: 5)

    let summary = DesktopPetPolicy.evaluate(
      sessions: [endedWaiting, working, needsInput, needsPerm, done]
    )
    #expect(summary.state == .waitingInteraction)
    #expect(summary.waitingCount == 2)
    #expect(summary.runningCount == 1)
    #expect(summary.activeCount == 4)
    // needsPermission has sortRank 0 < needsInput sortRank 1
    #expect(summary.targetSessionID == "claude:sid:perm")
  }

  @Test func policyRunningBeatsRestingAndPicksEarliestOrdered() {
    let idle = makeSession(id: "idle", state: .idle, stateSince: 5)
    let workLater = makeSession(id: "b-later", state: .working, stateSince: 200)
    let workEarlier = makeSession(id: "a-earlier", state: .working, stateSince: 100)

    let summary = DesktopPetPolicy.evaluate(sessions: [idle, workLater, workEarlier])
    #expect(summary.state == .running)
    #expect(summary.waitingCount == 0)
    #expect(summary.runningCount == 2)
    #expect(summary.activeCount == 3)
    #expect(summary.targetSessionID == "claude:sid:a-earlier")
  }

  @Test func policyIdleDoneUnknownAndEndedOnlyYieldResting() {
    let sessions = [
      makeSession(id: "idle", state: .idle, stateSince: 10),
      makeSession(id: "done", state: .done, stateSince: 20),
      makeSession(id: "unknown", state: .unknown, stateSince: 30),
      makeSession(id: "ended", state: .ended, stateSince: 40),
    ]
    let summary = DesktopPetPolicy.evaluate(sessions: sessions)
    #expect(summary.state == .resting)
    #expect(summary.waitingCount == 0)
    #expect(summary.runningCount == 0)
    #expect(summary.activeCount == 3)
    #expect(summary.targetSessionID == nil)
  }

  @Test func stateDisplayNames() {
    #expect(DesktopPetState.running.displayName == "运行中")
    #expect(DesktopPetState.resting.displayName == "休息中")
    #expect(DesktopPetState.waitingInteraction.displayName == "等待交互")
  }

  @Test func installAndLoadStaticPNG() throws {
    let temp = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: temp) }
    let home = temp.appendingPathComponent("home", isDirectory: true)
    let pngURL = temp.appendingPathComponent("idle-cat.png")
    try writePNG(to: pngURL)

    let info = try PetAssetStore.install(from: pngURL, for: .resting, home: home)
    #expect(info.state == .resting)
    #expect(info.sourceName == "idle-cat.png")
    #expect(info.frameCount == 1)
    #expect(!info.isDirectory)

    let status = PetAssetStore.status(home: home)
    #expect(status[.resting] == info)
    #expect(status[.running] == nil)

    let frames = try #require(try PetAssetStore.loadFrames(for: .resting, home: home))
    #expect(frames.count == 1)
    #expect(frames[0].duration == 0.1)
    #expect(frames[0].image.width == 8)
    #expect(try PetAssetStore.loadFrames(for: .running, home: home) == nil)
  }

  @Test func installAndLoadAnimatedGIFClampsShortDelay() throws {
    let temp = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: temp) }
    let home = temp.appendingPathComponent("home", isDirectory: true)
    let gifURL = temp.appendingPathComponent("run.gif")
    try writeAnimatedGIF(to: gifURL, frameDelays: [0.01, 0.25, 0.08])

    let info = try PetAssetStore.install(from: gifURL, for: .running, home: home)
    #expect(info.frameCount == 3)
    #expect(!info.isDirectory)

    let frames = try #require(try PetAssetStore.loadFrames(for: .running, home: home))
    #expect(frames.count == 3)
    #expect(frames[0].duration >= 0.04)
    #expect(abs(frames[1].duration - 0.25) < 0.02)
    #expect(abs(frames[2].duration - 0.08) < 0.02)
  }

  @Test func installAndLoadFrameSequenceFolderSortedNaturally() throws {
    let temp = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: temp) }
    let home = temp.appendingPathComponent("home", isDirectory: true)
    let folder = temp.appendingPathComponent("frames", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    try writePNG(to: folder.appendingPathComponent("frame10.png"), red: 100)
    try writePNG(to: folder.appendingPathComponent("frame2.png"), red: 20)
    try writePNG(to: folder.appendingPathComponent("frame1.png"), red: 10)
    // Non-image file should be ignored when scanning folder.
    try Data("ignore".utf8).write(to: folder.appendingPathComponent("notes.txt"))

    let info = try PetAssetStore.install(from: folder, for: .waitingInteraction, home: home)
    #expect(info.isDirectory)
    #expect(info.frameCount == 3)
    #expect(info.sourceName == "frames")

    let frames = try #require(try PetAssetStore.loadFrames(for: .waitingInteraction, home: home))
    #expect(frames.count == 3)
    #expect(frames.allSatisfy { $0.duration == 0.12 })
  }

  @Test func installPackAndReset() throws {
    let temp = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: temp) }
    let home = temp.appendingPathComponent("home", isDirectory: true)
    let packDir = temp.appendingPathComponent("pack", isDirectory: true)
    try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)

    try writeAnimatedGIF(to: packDir.appendingPathComponent("work_loop.gif"), frameDelays: [0.1, 0.1])
    try writePNG(to: packDir.appendingPathComponent("idle.png"))
    let waitFolder = packDir.appendingPathComponent("attention-frames", isDirectory: true)
    try FileManager.default.createDirectory(at: waitFolder, withIntermediateDirectories: true)
    try writePNG(to: waitFolder.appendingPathComponent("01.png"))
    try writePNG(to: waitFolder.appendingPathComponent("02.png"))

    let installed = try PetAssetStore.installPack(from: packDir, home: home)
    #expect(installed.count == 3)
    #expect(installed[.running]?.frameCount == 2)
    #expect(installed[.resting]?.frameCount == 1)
    #expect(installed[.waitingInteraction]?.frameCount == 2)
    #expect(PetAssetStore.status(home: home).count == 3)

    try PetAssetStore.reset(.running, home: home)
    #expect(PetAssetStore.status(home: home)[.running] == nil)
    #expect(PetAssetStore.status(home: home).count == 2)

    try PetAssetStore.reset(nil, home: home)
    #expect(PetAssetStore.status(home: home).isEmpty)
  }

  @Test func rejectsCorruptAndEmptyInputs() throws {
    let temp = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: temp) }
    let home = temp.appendingPathComponent("home", isDirectory: true)

    let corrupt = temp.appendingPathComponent("broken.png")
    try Data("not-a-png".utf8).write(to: corrupt)
    #expect(throws: MonitorError.self) {
      try PetAssetStore.install(from: corrupt, for: .running, home: home)
    }

    let unsupported = temp.appendingPathComponent("readme.txt")
    try Data("hello".utf8).write(to: unsupported)
    #expect(throws: MonitorError.self) {
      try PetAssetStore.install(from: unsupported, for: .resting, home: home)
    }

    let emptyPack = temp.appendingPathComponent("empty-pack", isDirectory: true)
    try FileManager.default.createDirectory(at: emptyPack, withIntermediateDirectories: true)
    try writePNG(to: emptyPack.appendingPathComponent("unrelated.png"))
    #expect(throws: MonitorError.self) {
      try PetAssetStore.installPack(from: emptyPack, home: home)
    }
  }
}
