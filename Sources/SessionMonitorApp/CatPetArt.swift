import AppKit
import CoreGraphics
import SwiftUI

enum CatPetPose: String, CaseIterable, Sendable {
  case running
  case resting
  case waitingInteraction
}

struct CatSpriteFrame: Sendable {
  let image: CGImage
  let duration: TimeInterval
}

private struct RestingTaskKey: Equatable {
  let pose: CatPetPose
  let allowRestingLoop: Bool
  let paused: Bool
  let reduceMotion: Bool
}

private struct SpriteAnimationKey: Equatable {
  let pose: CatPetPose
  let count: Int
  let animating: Bool
}

struct CatPetCanvasView: View {
  let pose: CatPetPose
  let size: CGFloat
  var paused: Bool = false
  var allowRestingLoop: Bool = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var restingSettled = false

  private var isAnimating: Bool {
    !paused && !reduceMotion && !(pose == .resting && !allowRestingLoop && restingSettled)
  }

  var body: some View {
    Group {
      if isAnimating {
        TimelineView(.animation(minimumInterval: pose == .resting ? 0.25 : 0.125)) { context in
          canvas(at: context.date.timeIntervalSinceReferenceDate)
        }
      } else {
        canvas(at: frozenTime(for: pose))
      }
    }
    .frame(width: size, height: size)
    .task(
      id: RestingTaskKey(
        pose: pose, allowRestingLoop: allowRestingLoop, paused: paused, reduceMotion: reduceMotion)
    ) {
      restingSettled = false
      guard pose == .resting, !allowRestingLoop, !paused, !reduceMotion else { return }
      try? await Task.sleep(for: .seconds(2.4))
      if !Task.isCancelled { restingSettled = true }
    }
  }

  private func canvas(at time: TimeInterval) -> some View {
    Canvas { ctx, canvasSize in
      let side = min(canvasSize.width, canvasSize.height)
      guard side > 0 else { return }
      let scale = side / 100.0
      ctx.translateBy(
        x: (canvasSize.width - side) * 0.5,
        y: (canvasSize.height - side) * 0.5
      )
      ctx.scaleBy(x: scale, y: scale)

      switch pose {
      case .running:
        drawRunningCat(ctx: &ctx, time: time)
      case .resting:
        drawRestingCat(ctx: &ctx, time: time)
      case .waitingInteraction:
        drawWaitingCat(ctx: &ctx, time: time)
      }
    }
  }

  private func frozenTime(for pose: CatPetPose) -> TimeInterval {
    switch pose {
    case .running: 0.22
    case .resting: 0.0
    case .waitingInteraction: 0.30
    }
  }
}

struct CustomPetSpriteView: View {
  let frames: [CatSpriteFrame]
  let pose: CatPetPose
  let size: CGFloat
  var paused: Bool = false
  var allowRestingLoop: Bool = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var restingSettled = false
  @State private var frameIndex: Int = 0

  private var isAnimating: Bool {
    !paused && !reduceMotion && !(pose == .resting && !allowRestingLoop && restingSettled)
  }

  private var staticFrameIndex: Int {
    guard !frames.isEmpty else { return 0 }
    if pose == .resting {
      return frames.count >= 4 ? frames.count - 2 : frames.count - 1
    }
    return 0
  }

  var body: some View {
    Group {
      if frames.isEmpty {
        CatPetCanvasView(
          pose: pose, size: size, paused: paused, allowRestingLoop: allowRestingLoop)
      } else if frames.count == 1, let single = frames.first {
        if isAnimating {
          TimelineView(.animation(minimumInterval: pose == .resting ? 0.25 : 0.125)) { context in
            singleFrameView(single: single, time: context.date.timeIntervalSinceReferenceDate)
          }
        } else {
          singleFrameView(single: single, time: 0)
        }
      } else {
        let index = isAnimating ? min(frameIndex, frames.count - 1) : staticFrameIndex
        Image(decorative: frames[index].image, scale: 1.0)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fit)
          .frame(width: size, height: size)
          .task(id: SpriteAnimationKey(pose: pose, count: frames.count, animating: isAnimating)) {
            guard isAnimating, frames.count > 1 else {
              frameIndex = staticFrameIndex
              return
            }
            if frameIndex >= frames.count { frameIndex = 0 }
            while !Task.isCancelled {
              let delay = max(frames[frameIndex].duration, 0.12)
              try? await Task.sleep(for: .seconds(delay))
              if Task.isCancelled { break }
              frameIndex = (frameIndex + 1) % frames.count
            }
          }
      }
    }
    .task(
      id: RestingTaskKey(
        pose: pose, allowRestingLoop: allowRestingLoop, paused: paused, reduceMotion: reduceMotion)
    ) {
      restingSettled = false
      guard pose == .resting, !allowRestingLoop, !paused, !reduceMotion else { return }
      try? await Task.sleep(for: .seconds(2.4))
      if !Task.isCancelled { restingSettled = true }
    }
  }

  private func singleFrameView(single: CatSpriteFrame, time: TimeInterval) -> some View {
    let motion = isAnimating ? singleFrameMotion(time: time) : (scaleX: 1, scaleY: 1, offsetY: 0)
    return ZStack(alignment: .topTrailing) {
      Image(decorative: single.image, scale: 1.0)
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fit)
        .frame(width: size, height: size)
        .scaleEffect(x: motion.scaleX, y: motion.scaleY, anchor: .bottom)
        .offset(y: motion.offsetY)

      stateIndicator(time: time)
        .padding(max(2, size * 0.06))
    }
    .frame(width: size, height: size)
  }

  private func singleFrameMotion(time: TimeInterval) -> (scaleX: CGFloat, scaleY: CGFloat, offsetY: CGFloat) {
    guard !reduceMotion else { return (1, 1, 0) }
    switch pose {
    case .running:
      let bob = abs(sin(time * 6.5)) * (size * 0.045)
      return (1, 1, -bob)
    case .resting:
      let breath = sin(time * 1.6) * 0.025
      return (1 - breath * 0.5, 1 + breath, 0)
    case .waitingInteraction:
      let pulse = sin(time * 4.0) * (size * 0.02)
      return (1, 1, -abs(pulse))
    }
  }

  @ViewBuilder
  private func stateIndicator(time: TimeInterval) -> some View {
    let badgeSize = max(12, size * 0.24)
    switch pose {
    case .running:
      let pulse = !isAnimating ? 1.0 : (0.75 + 0.25 * sin(time * 6.0))
      Circle()
        .fill(Theme.green)
        .frame(width: badgeSize * 0.45, height: badgeSize * 0.45)
        .opacity(pulse)
    case .resting:
      Text("z")
        .font(.system(size: badgeSize * 0.72, weight: .bold, design: .rounded))
        .foregroundStyle(Theme.blue)
        .opacity(!isAnimating ? 0.85 : (0.55 + 0.45 * sin(time * 1.8)))
    case .waitingInteraction:
      let scale = !isAnimating ? 1.0 : (0.92 + 0.12 * sin(time * 4.5))
      Text("!")
        .font(.system(size: badgeSize * 0.68, weight: .heavy, design: .rounded))
        .foregroundStyle(Theme.orange)
        .frame(width: badgeSize, height: badgeSize)
        .background(Circle().fill(Theme.orange.opacity(0.18)))
        .overlay(Circle().strokeBorder(Theme.orange, lineWidth: 1))
        .scaleEffect(scale)
    }
  }
}

// MARK: - Cat Vector Palette & Drawing

private enum CatPalette {
  static let fur = Color(hex: 0xFAF8F4)
  static let furShade = Color(hex: 0xE3E7F0)
  static let outline = Color(hex: 0x2A3142)
  static let eye = Color(hex: 0x1E2433)
  static let whisker = Color(hex: 0x2A3142).opacity(0.65)
  static let innerEar = Theme.pink.opacity(0.45)
  static let nose = Theme.pink
  static let blush = Theme.pink.opacity(0.26)
  static let shadow = Theme.idle.opacity(0.20)
}

private let strokeStyle = StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round)

private func drawRunningCat(ctx: inout GraphicsContext, time: TimeInterval) {
  let phase = time * 7.0
  let bob = sin(phase * 2.0) * 2.2
  let tailWag = sin(phase) * 0.28
  let earBounce = sin(phase * 2.0 + 0.6) * 0.06
  let stride = sin(phase)

  // Ground shadow
  let shadowScale = 1.0 - (bob * 0.025)
  let shadowRect = CGRect(
    x: 47 - 22 * shadowScale,
    y: 83,
    width: 44 * shadowScale,
    height: 7
  )
  ctx.fill(Path(ellipseIn: shadowRect), with: .color(CatPalette.shadow))

  // Green speed lines & spark accents
  drawRunningAccents(ctx: &ctx, time: time, bob: bob)

  // Wagging tail
  var tailCtx = ctx
  tailCtx.translateBy(x: 29, y: 63 + bob)
  tailCtx.rotate(by: Angle(radians: tailWag))
  var tail = Path()
  tail.move(to: CGPoint(x: 0, y: 0))
  tail.addCurve(
    to: CGPoint(x: -13, y: -17),
    control1: CGPoint(x: -10, y: -2),
    control2: CGPoint(x: -17, y: -10)
  )
  tailCtx.stroke(
    tail,
    with: .color(CatPalette.outline),
    style: StrokeStyle(lineWidth: 6.4, lineCap: .round)
  )
  tailCtx.stroke(
    tail,
    with: .color(CatPalette.fur),
    style: StrokeStyle(lineWidth: 3.6, lineCap: .round)
  )

  // Far legs (back-left & front-right)
  drawRunningLeg(
    ctx: &ctx,
    hip: CGPoint(x: 34, y: 69 + bob),
    swing: stride * 6.5,
    lift: max(0, -stride) * 3.5,
    isFar: true
  )
  drawRunningLeg(
    ctx: &ctx,
    hip: CGPoint(x: 56, y: 69 + bob),
    swing: -stride * 6.5,
    lift: max(0, stride) * 3.5,
    isFar: true
  )

  // Body
  let bodyRect = CGRect(x: 27, y: 52 + bob, width: 36, height: 22)
  let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 11)
  ctx.fill(bodyPath, with: .color(CatPalette.fur))
  let bellyRect = CGRect(x: 34, y: 64 + bob, width: 23, height: 8)
  ctx.fill(Path(ellipseIn: bellyRect), with: .color(CatPalette.furShade.opacity(0.65)))
  ctx.stroke(bodyPath, with: .color(CatPalette.outline), style: strokeStyle)

  // Near legs (back-right & front-left)
  drawRunningLeg(
    ctx: &ctx,
    hip: CGPoint(x: 38, y: 70 + bob),
    swing: -stride * 6.5,
    lift: max(0, stride) * 3.5,
    isFar: false
  )
  drawRunningLeg(
    ctx: &ctx,
    hip: CGPoint(x: 59, y: 70 + bob),
    swing: stride * 6.5,
    lift: max(0, -stride) * 3.5,
    isFar: false
  )

  // Head
  drawCatHead(
    ctx: &ctx,
    center: CGPoint(x: 61, y: 42 + bob * 0.85),
    headTilt: 0.04,
    leftEarAngle: earBounce,
    rightEarAngle: -earBounce,
    eyesClosed: false,
    alertPupils: false
  )
}

private func drawRunningLeg(
  ctx: inout GraphicsContext,
  hip: CGPoint,
  swing: CGFloat,
  lift: CGFloat,
  isFar: Bool
) {
  let foot = CGPoint(x: hip.x + swing, y: hip.y + 13 - lift)
  var leg = Path()
  leg.move(to: hip)
  leg.addQuadCurve(
    to: foot,
    control: CGPoint(x: hip.x + swing * 0.45, y: hip.y + 7 - lift * 0.5)
  )
  ctx.stroke(
    leg,
    with: .color(CatPalette.outline),
    style: StrokeStyle(lineWidth: 6.2, lineCap: .round)
  )
  ctx.stroke(
    leg,
    with: .color(isFar ? CatPalette.furShade : CatPalette.fur),
    style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
  )
}

private func drawRunningAccents(ctx: inout GraphicsContext, time: TimeInterval, bob: CGFloat) {
  let pulse = 0.55 + 0.45 * sin(time * 6.0)
  let lineColor = Theme.green.opacity(0.75 * pulse)

  for i in 0..<2 {
    let y = 55.0 + Double(i) * 8.0 + bob * 0.4
    let shift = sin(time * 7.0 + Double(i)) * 2.0
    var dash = Path()
    dash.move(to: CGPoint(x: 8 + shift, y: y))
    dash.addLine(to: CGPoint(x: 17 + shift, y: y))
    ctx.stroke(
      dash,
      with: .color(lineColor),
      style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
    )
  }

  // Energetic 4-point spark
  let sparkScale = 0.75 + 0.30 * sin(time * 5.5)
  drawSparkle(
    ctx: &ctx,
    center: CGPoint(x: 86, y: 22),
    radius: 5.2 * sparkScale,
    color: Theme.green.opacity(0.9)
  )
}

private func drawRestingCat(ctx: inout GraphicsContext, time: TimeInterval) {
  let breath = sin(time * 1.6)
  let scaleY = 1.0 + breath * 0.025
  let scaleX = 1.0 - breath * 0.012
  let headBob = breath * 0.9

  // Ground shadow
  ctx.fill(
    Path(ellipseIn: CGRect(x: 19, y: 80, width: 62, height: 8)),
    with: .color(CatPalette.shadow)
  )

  // Breathing loaf body anchored at bottom
  var bodyCtx = ctx
  bodyCtx.translateBy(x: 50, y: 82)
  bodyCtx.scaleBy(x: scaleX, y: scaleY)
  bodyCtx.translateBy(x: -50, y: -82)

  let loafRect = CGRect(x: 22, y: 51, width: 56, height: 32)
  let loafPath = Path(roundedRect: loafRect, cornerRadius: 16)
  bodyCtx.fill(loafPath, with: .color(CatPalette.fur))
  bodyCtx.fill(
    Path(ellipseIn: CGRect(x: 42, y: 55, width: 30, height: 18)),
    with: .color(CatPalette.furShade.opacity(0.65))
  )
  bodyCtx.stroke(loafPath, with: .color(CatPalette.outline), style: strokeStyle)

  // Curled tail wrapping the front-right
  var tail = Path()
  tail.move(to: CGPoint(x: 75, y: 72))
  tail.addCurve(
    to: CGPoint(x: 46, y: 81),
    control1: CGPoint(x: 82, y: 78),
    control2: CGPoint(x: 68, y: 84)
  )
  bodyCtx.stroke(
    tail,
    with: .color(CatPalette.outline),
    style: StrokeStyle(lineWidth: 6.8, lineCap: .round)
  )
  bodyCtx.stroke(
    tail,
    with: .color(CatPalette.furShade),
    style: StrokeStyle(lineWidth: 4.0, lineCap: .round)
  )

  // Tucked front paws
  for pawX in [31.0, 41.0] {
    let paw = Path(roundedRect: CGRect(x: pawX, y: 76, width: 8, height: 6), cornerRadius: 3)
    bodyCtx.fill(paw, with: .color(CatPalette.fur))
    bodyCtx.stroke(paw, with: .color(CatPalette.outline), style: strokeStyle)
  }

  // Head resting low
  drawCatHead(
    ctx: &ctx,
    center: CGPoint(x: 37, y: 53 + headBob),
    headTilt: -0.07,
    leftEarAngle: -0.05,
    rightEarAngle: 0.05,
    eyesClosed: true,
    alertPupils: false
  )

  // Floating "z" / "Z" sleep bubbles
  drawSleepBubbles(ctx: &ctx, time: time)
}

private func drawSleepBubbles(ctx: inout GraphicsContext, time: TimeInterval) {
  let cycle = time * 0.65
  for index in 0..<2 {
    let phase = (cycle + Double(index) * 0.48).truncatingRemainder(dividingBy: 1.0)
    let normalized = phase < 0 ? phase + 1.0 : phase
    let x = 58.0 + normalized * 10.0 + Double(index) * 12.0
    let y = 41.0 - normalized * 15.0 - Double(index) * 9.0
    let alpha = sin(normalized * .pi)
    let letter = index == 0 ? "z" : "Z"
    let fontSize = index == 0 ? 11.0 : 14.0
    let color = (index == 0 ? Theme.idle : Theme.blue).opacity(0.95 * alpha)

    let text = Text(letter)
      .font(.system(size: fontSize, weight: .bold, design: .rounded))
      .foregroundStyle(color)
    ctx.draw(text, at: CGPoint(x: x, y: y))
  }
}

private func drawWaitingCat(ctx: inout GraphicsContext, time: TimeInterval) {
  let wave = sin(time * 5.2)
  let headTilt = sin(time * 2.0) * 0.03
  let twitchCycle = time.truncatingRemainder(dividingBy: 2.6)
  let normalizedTwitch = twitchCycle < 0 ? twitchCycle + 2.6 : twitchCycle
  let earTwitch = normalizedTwitch < 0.25 ? sin(normalizedTwitch / 0.25 * .pi * 2.0) * 0.18 : 0.0

  // Ground shadow
  ctx.fill(
    Path(ellipseIn: CGRect(x: 28, y: 82, width: 42, height: 7)),
    with: .color(CatPalette.shadow)
  )

  // Question-mark tail on the left
  var tail = Path()
  tail.move(to: CGPoint(x: 34, y: 74))
  tail.addCurve(
    to: CGPoint(x: 22, y: 49),
    control1: CGPoint(x: 20, y: 74),
    control2: CGPoint(x: 16, y: 58)
  )
  ctx.stroke(
    tail,
    with: .color(CatPalette.outline),
    style: StrokeStyle(lineWidth: 6.4, lineCap: .round)
  )
  ctx.stroke(
    tail,
    with: .color(CatPalette.fur),
    style: StrokeStyle(lineWidth: 3.6, lineCap: .round)
  )

  // Upright sitting body
  let bodyRect = CGRect(x: 33, y: 51, width: 32, height: 32)
  let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 15)
  ctx.fill(bodyPath, with: .color(CatPalette.fur))
  ctx.fill(
    Path(ellipseIn: CGRect(x: 41, y: 58, width: 16, height: 19)),
    with: .color(CatPalette.furShade.opacity(0.60))
  )
  ctx.stroke(bodyPath, with: .color(CatPalette.outline), style: strokeStyle)

  // Resting left paw & tucked back paws
  let leftPaw = Path(roundedRect: CGRect(x: 39, y: 77, width: 9, height: 6), cornerRadius: 3)
  ctx.fill(leftPaw, with: .color(CatPalette.fur))
  ctx.stroke(leftPaw, with: .color(CatPalette.outline), style: strokeStyle)

  // Waving right paw
  var pawCtx = ctx
  pawCtx.translateBy(x: 62, y: 63)
  pawCtx.rotate(by: Angle(radians: 0.48 + wave * 0.30))
  let armRect = CGRect(x: -4, y: -15, width: 8.5, height: 16)
  let armPath = Path(roundedRect: armRect, cornerRadius: 4.25)
  pawCtx.fill(armPath, with: .color(CatPalette.fur))
  pawCtx.stroke(armPath, with: .color(CatPalette.outline), style: strokeStyle)
  // Cute pink paw pad
  pawCtx.fill(
    Path(ellipseIn: CGRect(x: -2.2, y: -12.5, width: 4.4, height: 3.6)),
    with: .color(CatPalette.nose.opacity(0.65))
  )

  // Attentive head
  drawCatHead(
    ctx: &ctx,
    center: CGPoint(x: 49, y: 39),
    headTilt: headTilt,
    leftEarAngle: 0,
    rightEarAngle: earTwitch,
    eyesClosed: false,
    alertPupils: true
  )

  // Pulsing "!" speech bubble
  drawAlertBubble(ctx: &ctx, time: time)
}

private func drawAlertBubble(ctx: inout GraphicsContext, time: TimeInterval) {
  let pulse = 1.0 + sin(time * 4.2) * 0.08
  var bubbleCtx = ctx
  bubbleCtx.translateBy(x: 78, y: 19)
  bubbleCtx.scaleBy(x: pulse, y: pulse)

  let bubbleRect = CGRect(x: -10, y: -10, width: 20, height: 19)
  let bubblePath = Path(roundedRect: bubbleRect, cornerRadius: 7.5)
  bubbleCtx.fill(bubblePath, with: .color(Theme.orange.opacity(0.18)))
  bubbleCtx.stroke(
    bubblePath,
    with: .color(Theme.orange),
    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
  )

  // Small bubble pointer
  var pointer = Path()
  pointer.move(to: CGPoint(x: -5, y: 8.5))
  pointer.addLine(to: CGPoint(x: -9, y: 13))
  pointer.addLine(to: CGPoint(x: -1, y: 9))
  bubbleCtx.fill(pointer, with: .color(Theme.orange))

  let bang = Text("!")
    .font(.system(size: 13, weight: .heavy, design: .rounded))
    .foregroundStyle(Theme.orange)
  bubbleCtx.draw(bang, at: CGPoint(x: 0, y: -0.5))
}

// MARK: - Shared Cat Head & Details

private func drawCatHead(
  ctx: inout GraphicsContext,
  center: CGPoint,
  headTilt: Double,
  leftEarAngle: Double,
  rightEarAngle: Double,
  eyesClosed: Bool,
  alertPupils: Bool
) {
  var headCtx = ctx
  headCtx.translateBy(x: center.x, y: center.y)
  headCtx.rotate(by: Angle(radians: headTilt))

  // Ears
  drawEar(ctx: &headCtx, base: CGPoint(x: -10, y: -10), direction: -1, tilt: leftEarAngle)
  drawEar(ctx: &headCtx, base: CGPoint(x: 10, y: -10), direction: 1, tilt: rightEarAngle)

  // Head silhouette
  let headRect = CGRect(x: -17, y: -13.5, width: 34, height: 27)
  let headPath = Path(ellipseIn: headRect)
  headCtx.fill(headPath, with: .color(CatPalette.fur))
  headCtx.stroke(headPath, with: .color(CatPalette.outline), style: strokeStyle)

  // Forehead tabby tuft accents
  for offsetX in [-3.2, 0.0, 3.2] {
    var stripe = Path()
    stripe.move(to: CGPoint(x: offsetX, y: -12.5))
    stripe.addLine(to: CGPoint(x: offsetX, y: -8.8))
    headCtx.stroke(
      stripe,
      with: .color(CatPalette.furShade),
      style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
    )
  }

  // Rosy cheeks
  headCtx.fill(
    Path(ellipseIn: CGRect(x: -12.5, y: 1.5, width: 5.2, height: 3.4)),
    with: .color(CatPalette.blush)
  )
  headCtx.fill(
    Path(ellipseIn: CGRect(x: 7.3, y: 1.5, width: 5.2, height: 3.4)),
    with: .color(CatPalette.blush)
  )

  // Eyes
  if eyesClosed {
    for eyeX in [-6.5, 6.5] {
      var arc = Path()
      arc.addArc(
        center: CGPoint(x: eyeX, y: -1.5),
        radius: 3.0,
        startAngle: .degrees(15),
        endAngle: .degrees(165),
        clockwise: false
      )
      headCtx.stroke(
        arc,
        with: .color(CatPalette.eye),
        style: StrokeStyle(lineWidth: 1.9, lineCap: .round)
      )
    }
  } else {
    let eyeRadius: CGFloat = alertPupils ? 3.1 : 2.7
    for eyeX in [-6.5, 6.5] {
      let eyeRect = CGRect(
        x: eyeX - eyeRadius,
        y: -2.0 - eyeRadius,
        width: eyeRadius * 2,
        height: eyeRadius * 2.15
      )
      headCtx.fill(Path(ellipseIn: eyeRect), with: .color(CatPalette.eye))
      // Catchlight
      headCtx.fill(
        Path(ellipseIn: CGRect(x: eyeX - 1.3, y: -3.6, width: 2.0, height: 2.0)),
        with: .color(.white)
      )
    }
  }

  // Nose
  var nose = Path()
  nose.move(to: CGPoint(x: -2.2, y: 1.8))
  nose.addLine(to: CGPoint(x: 2.2, y: 1.8))
  nose.addLine(to: CGPoint(x: 0, y: 4.1))
  nose.closeSubpath()
  headCtx.fill(nose, with: .color(CatPalette.nose))

  // Mouth (:3)
  var mouth = Path()
  mouth.move(to: CGPoint(x: -3.5, y: 5.2))
  mouth.addQuadCurve(to: CGPoint(x: 0, y: 5.0), control: CGPoint(x: -1.8, y: 7.0))
  mouth.addQuadCurve(to: CGPoint(x: 3.5, y: 5.2), control: CGPoint(x: 1.8, y: 7.0))
  headCtx.stroke(
    mouth,
    with: .color(CatPalette.outline),
    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
  )

  // Whiskers
  for side in [-1.0, 1.0] {
    for row in [-1.0, 1.0] {
      var whisker = Path()
      whisker.move(to: CGPoint(x: side * 12.5, y: 2.0 + row * 1.8))
      whisker.addLine(to: CGPoint(x: side * 21.0, y: 1.2 + row * 3.0))
      headCtx.stroke(
        whisker,
        with: .color(CatPalette.whisker),
        style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
      )
    }
  }
}

private func drawEar(
  ctx: inout GraphicsContext,
  base: CGPoint,
  direction: CGFloat,
  tilt: Double
) {
  var earCtx = ctx
  earCtx.translateBy(x: base.x, y: base.y)
  earCtx.rotate(by: Angle(radians: tilt))

  var outer = Path()
  outer.move(to: CGPoint(x: -4.5 * direction, y: 2))
  outer.addLine(to: CGPoint(x: 2.8 * direction, y: -11.5))
  outer.addLine(to: CGPoint(x: 6.2 * direction, y: 3))
  outer.closeSubpath()
  earCtx.fill(outer, with: .color(CatPalette.fur))
  earCtx.stroke(outer, with: .color(CatPalette.outline), style: strokeStyle)

  var inner = Path()
  inner.move(to: CGPoint(x: -1.6 * direction, y: 1.2))
  inner.addLine(to: CGPoint(x: 2.4 * direction, y: -7.2))
  inner.addLine(to: CGPoint(x: 4.3 * direction, y: 1.6))
  inner.closeSubpath()
  earCtx.fill(inner, with: .color(CatPalette.innerEar))
}

private func drawSparkle(
  ctx: inout GraphicsContext,
  center: CGPoint,
  radius: CGFloat,
  color: Color
) {
  var spark = Path()
  let inner = radius * 0.32
  spark.move(to: CGPoint(x: center.x, y: center.y - radius))
  spark.addQuadCurve(
    to: CGPoint(x: center.x + radius, y: center.y),
    control: CGPoint(x: center.x + inner, y: center.y - inner)
  )
  spark.addQuadCurve(
    to: CGPoint(x: center.x, y: center.y + radius),
    control: CGPoint(x: center.x + inner, y: center.y + inner)
  )
  spark.addQuadCurve(
    to: CGPoint(x: center.x - radius, y: center.y),
    control: CGPoint(x: center.x - inner, y: center.y + inner)
  )
  spark.addQuadCurve(
    to: CGPoint(x: center.x, y: center.y - radius),
    control: CGPoint(x: center.x - inner, y: center.y - inner)
  )
  spark.closeSubpath()
  ctx.fill(spark, with: .color(color))
}
