import CoreGraphics
import Testing

@testable import SMCore

@Suite struct PetPanelGeometryTests {
  private let visibleFrame = CGRect(x: 100, y: 50, width: 1000, height: 800)
  private let collapsedSize = CGSize(width: 80, height: 80)
  private let expandedSize = CGSize(width: 320, height: 420)

  @Test func anchorDetectsAllFourQuadrantsAndMidlineTieBreakers() {
    // Top-leading: midX < visibleFrame.midX (600), midY >= visibleFrame.midY (450)
    let topLeading = PetPanelGeometry.anchor(
      for: CGRect(x: 120, y: 750, width: 80, height: 80),
      in: visibleFrame
    )
    #expect(topLeading.horizontalEdge == .leading)
    #expect(topLeading.verticalEdge == .top)
    #expect(topLeading.collapsedOrigin == CGPoint(x: 120, y: 750))

    // Top-trailing: midX >= 600, midY >= 450
    let topTrailing = PetPanelGeometry.anchor(
      for: CGRect(x: 1000, y: 750, width: 80, height: 80),
      in: visibleFrame
    )
    #expect(topTrailing.horizontalEdge == .trailing)
    #expect(topTrailing.verticalEdge == .top)

    // Bottom-leading: midX < 600, midY < 450
    let bottomLeading = PetPanelGeometry.anchor(
      for: CGRect(x: 120, y: 70, width: 80, height: 80),
      in: visibleFrame
    )
    #expect(bottomLeading.horizontalEdge == .leading)
    #expect(bottomLeading.verticalEdge == .bottom)

    // Bottom-trailing: midX >= 600, midY < 450
    let bottomTrailing = PetPanelGeometry.anchor(
      for: CGRect(x: 1000, y: 70, width: 80, height: 80),
      in: visibleFrame
    )
    #expect(bottomTrailing.horizontalEdge == .trailing)
    #expect(bottomTrailing.verticalEdge == .bottom)

    // Exact midline tie-breakers: midX == 600 -> .trailing, midY == 450 -> .top
    let exactCenter = PetPanelGeometry.anchor(
      for: CGRect(x: 560, y: 410, width: 80, height: 80),
      in: visibleFrame
    )
    #expect(exactCenter.horizontalEdge == .trailing)
    #expect(exactCenter.verticalEdge == .top)
  }

  @Test func expandedFrameGrowsInwardFromAllFourQuadrants() {
    // Top-trailing: keeps maxX and maxY aligned (grows left & down)
    let topTrailingFrame = CGRect(x: 1000, y: 750, width: 80, height: 80)
    let topTrailingAnchor = PetPanelGeometry.anchor(for: topTrailingFrame, in: visibleFrame)
    let topTrailingExpanded = PetPanelGeometry.expandedFrame(
      from: topTrailingAnchor,
      collapsedSize: collapsedSize,
      expandedSize: expandedSize,
      in: visibleFrame
    )
    #expect(topTrailingExpanded.maxX == topTrailingFrame.maxX)
    #expect(topTrailingExpanded.maxY == topTrailingFrame.maxY)
    #expect(topTrailingExpanded.size == expandedSize)

    // Top-leading: keeps minX and maxY aligned (grows right & down)
    let topLeadingFrame = CGRect(x: 120, y: 750, width: 80, height: 80)
    let topLeadingAnchor = PetPanelGeometry.anchor(for: topLeadingFrame, in: visibleFrame)
    let topLeadingExpanded = PetPanelGeometry.expandedFrame(
      from: topLeadingAnchor,
      collapsedSize: collapsedSize,
      expandedSize: expandedSize,
      in: visibleFrame
    )
    #expect(topLeadingExpanded.minX == topLeadingFrame.minX)
    #expect(topLeadingExpanded.maxY == topLeadingFrame.maxY)
    #expect(topLeadingExpanded.size == expandedSize)

    // Bottom-leading: keeps minX and minY aligned (grows right & up)
    let bottomLeadingFrame = CGRect(x: 120, y: 70, width: 80, height: 80)
    let bottomLeadingAnchor = PetPanelGeometry.anchor(for: bottomLeadingFrame, in: visibleFrame)
    let bottomLeadingExpanded = PetPanelGeometry.expandedFrame(
      from: bottomLeadingAnchor,
      collapsedSize: collapsedSize,
      expandedSize: expandedSize,
      in: visibleFrame
    )
    #expect(bottomLeadingExpanded.minX == bottomLeadingFrame.minX)
    #expect(bottomLeadingExpanded.minY == bottomLeadingFrame.minY)
    #expect(bottomLeadingExpanded.size == expandedSize)

    // Bottom-trailing: keeps maxX and minY aligned (grows left & up)
    let bottomTrailingFrame = CGRect(x: 1000, y: 70, width: 80, height: 80)
    let bottomTrailingAnchor = PetPanelGeometry.anchor(for: bottomTrailingFrame, in: visibleFrame)
    let bottomTrailingExpanded = PetPanelGeometry.expandedFrame(
      from: bottomTrailingAnchor,
      collapsedSize: collapsedSize,
      expandedSize: expandedSize,
      in: visibleFrame
    )
    #expect(bottomTrailingExpanded.maxX == bottomTrailingFrame.maxX)
    #expect(bottomTrailingExpanded.minY == bottomTrailingFrame.minY)
    #expect(bottomTrailingExpanded.size == expandedSize)
  }

  @Test func collapsedFrameClampsOriginWithOptionalMargin() {
    let clampedTopRight = PetPanelGeometry.collapsedFrame(
      origin: CGPoint(x: 1200, y: 900),
      size: collapsedSize,
      in: visibleFrame,
      margin: 12
    )
    #expect(clampedTopRight == CGRect(x: 1008, y: 758, width: 80, height: 80))

    let clampedBottomLeft = PetPanelGeometry.collapsedFrame(
      origin: CGPoint(x: 0, y: 0),
      size: collapsedSize,
      in: visibleFrame,
      margin: 12
    )
    #expect(clampedBottomLeft == CGRect(x: 112, y: 62, width: 80, height: 80))
  }

  @Test func edgeClampedExpansionStillRestoresExactCollapsedOriginWithZeroDrift() {
    // Positioned just right of midX (.trailing) and just above midY (.top),
    // so a wide/tall expansion clamps against visibleFrame.minX and visibleFrame.minY.
    let initialCollapsed = CGRect(x: 580, y: 420, width: 80, height: 80)
    let anchor = PetPanelGeometry.anchor(for: initialCollapsed, in: visibleFrame)
    let hugeExpandedSize = CGSize(width: 700, height: 550)

    for _ in 0..<5 {
      let expanded = PetPanelGeometry.expandedFrame(
        from: anchor,
        collapsedSize: collapsedSize,
        expandedSize: hugeExpandedSize,
        in: visibleFrame
      )
      #expect(visibleFrame.contains(expanded))
      #expect(expanded.minX == visibleFrame.minX)
      #expect(expanded.minY == visibleFrame.minY)

      let restored = PetPanelGeometry.collapsedFrame(
        restoring: anchor,
        size: collapsedSize,
        in: visibleFrame
      )
      #expect(restored == initialCollapsed)
      #expect(restored.origin == initialCollapsed.origin)
    }
  }

  @Test func perchAlignmentMatchesHorizontalAnchorEdge() {
    let leadingAnchor = PetPanelGeometry.anchor(
      for: CGRect(x: 150, y: 700, width: 80, height: 80),
      in: visibleFrame
    )
    let trailingAnchor = PetPanelGeometry.anchor(
      for: CGRect(x: 950, y: 100, width: 80, height: 80),
      in: visibleFrame
    )

    #expect(PetPanelGeometry.perchAlignment(for: leadingAnchor) == .leading)
    #expect(PetPanelGeometry.perchAlignment(for: trailingAnchor) == .trailing)
  }
}
