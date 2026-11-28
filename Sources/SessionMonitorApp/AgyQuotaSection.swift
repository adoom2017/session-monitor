import SMCore
import SwiftUI

private enum AgyQuotaDisplay {
  static func primaryBuckets(from buckets: [AgyQuotaBucket]) -> [AgyQuotaBucket] {
    let preferred = ["gemini-5h", "gemini-weekly"].compactMap { id in
      buckets.first { $0.id == id }
    }
    return preferred.isEmpty ? Array(buckets.prefix(2)) : preferred
  }

  static func healthColor(fraction: Double?) -> Color {
    guard let fraction else { return Theme.textSecondary }
    if fraction > 0.50 { return Theme.green }
    if fraction >= 0.20 { return Theme.orange }
    return Theme.pink
  }

  static func valueColor(fraction: Double?) -> Color {
    (fraction ?? 1) < 0.50 ? healthColor(fraction: fraction) : .primary
  }
}

/// Compact inline quota summary for the collapsed capsule dock.
struct CollapsedDockQuotaView: View {
  let agyQuota: AgyQuotaState

  var body: some View {
    let primary = AgyQuotaDisplay.primaryBuckets(from: agyQuota.snapshot?.activeBuckets ?? [])
    HStack(spacing: 6) {
      if primary.isEmpty {
        if agyQuota.refreshing {
          Text("…")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
        } else if agyQuota.lastError != nil {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.caption2)
            .foregroundStyle(Theme.pink)
          Text("—")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
        } else {
          Text("—")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
        }
      } else {
        ForEach(primary) { bucket in
          HStack(spacing: 3) {
            Text(bucket.shortName)
              .foregroundStyle(Theme.textSecondary)
            Text(bucket.valueText)
              .fontWeight(.semibold)
              .foregroundStyle(AgyQuotaDisplay.valueColor(fraction: bucket.remainingFraction))
          }
          .font(.caption2.monospacedDigit())
          .lineLimit(1)
          .fixedSize()
        }
        if agyQuota.refreshing {
          Text("…")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// Collapsible Antigravity quota section for the expanded 360pt Midnight Liquid Glass card.
struct ExpandedPanelQuotaSection: View {
  let agyQuota: AgyQuotaState
  @Binding var isExpanded: Bool
  let onRefresh: () -> Void

  @State private var hoveringHeader = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      headerBar

      if isExpanded {
        Rectangle()
          .fill(Theme.separator)
          .frame(height: 1)
          .padding(.horizontal, 10)

        TimelineView(.periodic(from: .now, by: 30)) { timeline in
          expandedBody(now: timeline.date)
        }
      }
    }
  }

  private var headerBar: some View {
    let primary = AgyQuotaDisplay.primaryBuckets(from: agyQuota.snapshot?.activeBuckets ?? [])
    return HStack(spacing: 6) {
      Button {
        withAnimation(Theme.motion) {
          isExpanded.toggle()
        }
      } label: {
        HStack(spacing: 6) {
          GlowDot(color: Theme.green, size: 7)
          Text("Antigravity 额度")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
          if isExpanded, let tier = agyQuota.snapshot?.planTier {
            Tag(text: tier, color: Theme.green)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      Spacer(minLength: 4)

      if !isExpanded {
        compactSummary(primary: primary)
      }

      HStack(spacing: 4) {
        Button(action: onRefresh) {
          if agyQuota.refreshing {
            ProgressView().controlSize(.mini)
          } else {
            Image(systemName: "arrow.clockwise")
              .accessibilityLabel("刷新额度")
          }
        }
        .buttonStyle(GlassCircleButtonStyle(size: 20))
        .disabled(agyQuota.refreshing)
        .opacity(isExpanded || hoveringHeader || agyQuota.refreshing ? 1 : 0.6)

        Button {
          withAnimation(Theme.motion) {
            isExpanded.toggle()
          }
        } label: {
          Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
            .accessibilityLabel(isExpanded ? "收起额度详情" : "展开额度详情")
        }
        .buttonStyle(GlassCircleButtonStyle(size: 20))
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(HoverReporter { hoveringHeader = $0 })
  }

  @ViewBuilder
  private func compactSummary(primary: [AgyQuotaBucket]) -> some View {
    if primary.isEmpty {
      if agyQuota.refreshing {
        Text("…")
          .font(.caption2.monospacedDigit())
          .foregroundStyle(Theme.textSecondary)
      } else if agyQuota.lastError != nil {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.caption2)
          .foregroundStyle(Theme.pink)
      } else {
        Text("—")
          .font(.caption2.monospacedDigit())
          .foregroundStyle(Theme.textSecondary)
      }
    } else {
      HStack(spacing: 6) {
        ForEach(primary) { bucket in
          HStack(spacing: 3) {
            Text(bucket.shortName)
              .foregroundStyle(Theme.textSecondary)
            Text(bucket.valueText)
              .fontWeight(.semibold)
              .foregroundStyle(AgyQuotaDisplay.valueColor(fraction: bucket.remainingFraction))
          }
          .font(.caption2.monospacedDigit())
          .lineLimit(1)
          .fixedSize()
        }
      }
    }
  }

  private func expandedBody(now: Date) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if let snapshot = agyQuota.snapshot, !snapshot.activeBuckets.isEmpty {
        VStack(spacing: 9) {
          ForEach(snapshot.activeBuckets) { bucket in
            bucketRow(bucket, now: now)
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
      } else {
        VStack(spacing: 8) {
          if agyQuota.refreshing {
            ProgressView().controlSize(.small)
            Text("正在获取额度…")
              .font(.caption)
              .foregroundStyle(Theme.textSecondary)
          } else {
            Text("暂无额度数据")
              .font(.caption.weight(.medium))
            Text("点刷新获取，或打开 agy 自动同步")
              .font(.caption2)
              .foregroundStyle(Theme.textSecondary)
              .multilineTextAlignment(.center)
            Button("获取额度", action: onRefresh)
              .buttonStyle(.glassPillCompact)
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
      }

      if let error = agyQuota.lastError {
        Rectangle()
          .fill(Theme.separator)
          .frame(height: 1)
          .padding(.horizontal, 10)
        HStack(spacing: 6) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.caption2)
            .foregroundStyle(Theme.pink)
          Text(error)
            .font(.caption2)
            .foregroundStyle(Theme.pink)
            .lineLimit(2)
          Spacer(minLength: 4)
          Button("重试", action: onRefresh)
            .buttonStyle(.glassPillCompact)
            .disabled(agyQuota.refreshing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
      }

      Rectangle()
        .fill(Theme.separator)
        .frame(height: 1)
        .padding(.horizontal, 10)
      HStack {
        if let updated = agyQuota.snapshot?.updatedAt {
          Text("更新于 \(updated.formatted(date: .omitted, time: .shortened))")
        } else {
          Text("等待同步")
        }
        Spacer()
        if let tier = agyQuota.snapshot?.planTier {
          Text(tier)
        }
      }
      .font(.caption2.monospacedDigit())
      .foregroundStyle(Theme.textSecondary)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
    }
  }

  private func bucketRow(_ bucket: AgyQuotaBucket, now: Date) -> some View {
    let rawFraction = bucket.remainingFraction ?? 0
    let clampedFraction = min(1, max(0, rawFraction))
    let tint = AgyQuotaDisplay.healthColor(fraction: bucket.remainingFraction)
    let valueTint = AgyQuotaDisplay.valueColor(fraction: bucket.remainingFraction)

    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(bucket.displayName)
          .font(.caption.weight(.medium))
          .lineLimit(1)
        Spacer(minLength: 4)
        Text(bucket.valueText)
          .font(.caption.weight(.semibold).monospacedDigit())
          .foregroundStyle(valueTint)
      }
      HStack(spacing: 8) {
        GeometryReader { geometry in
          ZStack(alignment: .leading) {
            Capsule().fill(Theme.fill)
            Capsule()
              .fill(tint)
              .frame(width: max(clampedFraction > 0 ? 4 : 0, geometry.size.width * clampedFraction))
              .animation(Theme.motion, value: clampedFraction)
          }
        }
        .frame(height: 5)
        Text(bucket.resetText(now: now))
          .font(.caption2.monospacedDigit())
          .foregroundStyle(Theme.textSecondary)
          .fixedSize()
      }
    }
  }
}
