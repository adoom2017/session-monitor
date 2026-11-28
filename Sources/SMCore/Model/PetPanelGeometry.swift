import CoreGraphics
import Foundation

/// Horizontal screen-quadrant edge to which the floating pet panel is anchored.
public enum HorizontalEdge: String, Sendable, Equatable, CaseIterable {
  case leading
  case trailing
}

/// Vertical screen-quadrant edge to which the floating pet panel is anchored (AppKit +Y up).
public enum VerticalEdge: String, Sendable, Equatable, CaseIterable {
  case top
  case bottom
}

/// Captures the collapsed panel's screen quadrant and exact origin so expand/collapse cycles
/// restore the original position without drift.
public struct PetPanelAnchor: Sendable, Equatable {
  public let horizontalEdge: HorizontalEdge
  public let verticalEdge: VerticalEdge
  public let collapsedOrigin: CGPoint

  public init(
    horizontalEdge: HorizontalEdge,
    verticalEdge: VerticalEdge,
    collapsedOrigin: CGPoint
  ) {
    self.horizontalEdge = horizontalEdge
    self.verticalEdge = verticalEdge
    self.collapsedOrigin = collapsedOrigin
  }
}

/// Pure, deterministic 4-quadrant window geometry math for the floating pet panel.
public enum PetPanelGeometry {
  /// Determines the anchor quadrant and saves the collapsed origin for `collapsedFrame` within `visibleFrame`.
  public static func anchor(for collapsedFrame: CGRect, in visibleFrame: CGRect) -> PetPanelAnchor {
    let horizontalEdge: HorizontalEdge =
      collapsedFrame.midX < visibleFrame.midX ? .leading : .trailing
    let verticalEdge: VerticalEdge =
      collapsedFrame.midY >= visibleFrame.midY ? .top : .bottom
    return PetPanelAnchor(
      horizontalEdge: horizontalEdge,
      verticalEdge: verticalEdge,
      collapsedOrigin: collapsedFrame.origin
    )
  }

  /// Returns a collapsed frame at `origin` with `size`, clamped inside `visibleFrame` with optional `margin`.
  public static func collapsedFrame(
    origin: CGPoint,
    size: CGSize,
    in visibleFrame: CGRect,
    margin: CGFloat = 0
  ) -> CGRect {
    clampedRect(origin: origin, size: size, in: visibleFrame, margin: margin)
  }

  /// Expands inward from `anchor` toward the screen center while keeping the anchored corner aligned,
  /// clamping the result inside `visibleFrame` when `expandedSize` fits.
  public static func expandedFrame(
    from anchor: PetPanelAnchor,
    collapsedSize: CGSize,
    expandedSize: CGSize,
    in visibleFrame: CGRect,
    margin: CGFloat = 0
  ) -> CGRect {
    let collapsed = collapsedFrame(
      restoring: anchor,
      size: collapsedSize,
      in: visibleFrame,
      margin: margin
    )

    let originX: CGFloat = switch anchor.horizontalEdge {
    case .leading: collapsed.minX
    case .trailing: collapsed.maxX - expandedSize.width
    }

    let originY: CGFloat = switch anchor.verticalEdge {
    case .top: collapsed.maxY - expandedSize.height
    case .bottom: collapsed.minY
    }

    return clampedRect(
      origin: CGPoint(x: originX, y: originY),
      size: expandedSize,
      in: visibleFrame,
      margin: margin
    )
  }

  /// Restores the exact saved `collapsedOrigin` from `anchor`, clamped inside `visibleFrame`.
  public static func collapsedFrame(
    restoring anchor: PetPanelAnchor,
    size: CGSize,
    in visibleFrame: CGRect,
    margin: CGFloat = 0
  ) -> CGRect {
    clampedRect(origin: anchor.collapsedOrigin, size: size, in: visibleFrame, margin: margin)
  }

  /// Returns the side on which the perched pet should sit so it stays on the anchored side.
  public static func perchAlignment(for anchor: PetPanelAnchor) -> HorizontalEdge {
    anchor.horizontalEdge
  }

  private static func clampedRect(
    origin: CGPoint,
    size: CGSize,
    in bounds: CGRect,
    margin: CGFloat
  ) -> CGRect {
    let safeMargin = max(0, margin)
    let minX = min(bounds.minX + safeMargin, bounds.maxX)
    let maxX = max(minX, bounds.maxX - safeMargin - size.width)
    let minY = min(bounds.minY + safeMargin, bounds.maxY)
    let maxY = max(minY, bounds.maxY - safeMargin - size.height)

    let clampedX = min(max(origin.x, minX), maxX)
    let clampedY = min(max(origin.y, minY), maxY)
    return CGRect(origin: CGPoint(x: clampedX, y: clampedY), size: size)
  }
}
