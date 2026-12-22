import AppKit
import SwiftUI

func levelColor(_ left: Double) -> NSColor {
    left <= 5 ? .systemRed : left <= 20 ? .systemOrange : .labelColor
}

func barsIcon(_ levels: [Double?]) -> NSImage {
    let bar = NSSize(width: 4, height: 14), gap: CGFloat = 3
    let width = CGFloat(levels.count) * (bar.width + gap) - gap
    return NSImage(size: NSSize(width: width, height: bar.height), flipped: false) { _ in
        for (index, level) in levels.enumerated() {
            let frame = NSRect(origin: NSPoint(x: CGFloat(index) * (bar.width + gap), y: 0), size: bar)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: frame, xRadius: 1, yRadius: 1).addClip()
            NSColor.labelColor.withAlphaComponent(0.25).setFill()
            frame.fill()
            if let level {
                levelColor(level).setFill()
                NSRect(x: frame.minX, y: 0, width: bar.width, height: max(1, bar.height * level / 100)).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return true
    }
}

final class Store: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var configError: String?
    @Published var refreshing = false
}

struct UsageView: View {
    @ObservedObject var store: Store
    var refresh: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: 0) {
                if let error = store.configError {
                    Text(error)
                        .font(.system(size: 13))
                        .frame(width: 312, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 9)
                    Divider()
                } else {
                    ForEach(store.accounts, id: \.name) { account in
                        AccountRow(account: account, now: context.date)
                        Divider()
                    }
                }
                HStack {
                    Text(updated(context.date))
                    Spacer()
                    Button(store.refreshing ? "Refreshing…" : "Refresh", action: refresh)
                        .buttonStyle(.plain)
                        .disabled(store.refreshing)
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 10)
            }
        }
        .padding(EdgeInsets(top: 6, leading: 14, bottom: 12, trailing: 14))
        .frame(minWidth: 340)
        .fixedSize()
    }

    private func updated(_ now: Date) -> String {
        if store.configError != nil { return "" }
        guard let oldest = store.accounts.compactMap(\.checkedAt).min() else { return "Not updated yet" }
        let minutes = Int(now.timeIntervalSince(oldest) / 60)
        if minutes < 1 { return "Updated just now" }
        return minutes < 60 ? "Updated \(minutes) min ago" : "Updated \(minutes / 60)h \(minutes % 60)m ago"
    }
}

struct AccountRow: View {
    var account: Account
    var now: Date

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name).font(.system(size: 13, weight: .medium))
                if let error = account.error {
                    Text(error).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2)
                        .frame(width: 150, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            ForEach(account.limits, id: \.label) { limit in
                VStack(alignment: .trailing, spacing: 1) {
                    Text(percent(limit.left))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(nsColor: levelColor(limit.left)))
                    Text([limit.label, countdown(to: limit.resetsAt, now: now)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: 84, alignment: .trailing)
            }
        }
        .opacity(account.error == nil ? 1 : 0.6)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}
