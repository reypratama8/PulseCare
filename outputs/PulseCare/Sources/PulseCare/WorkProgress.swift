import SwiftUI
import PulseCore

/// The one progress view for long tasks: what is happening, how far along it is and how long is left.
struct WorkProgress {
    private(set) var latest: ScanProgress
    private(set) var fraction: Double?
    private(set) var changed: Date
    let started: Date
    /// Files an earlier scan of the same place examined, so this one can estimate its time.
    let expected: Int?
    /// Files examined in the first step, remembered for the next scan.
    private(set) var walked = 0

    init(_ first: ScanProgress, expected: Int? = nil, now: Date = Date()) { latest = first; started = now; changed = now; self.expected = expected; fraction = first.fraction(expected: expected) }
    mutating func update(_ next: ScanProgress, now: Date = Date()) {
        latest = next; changed = now
        if next.step == 1, next.total == nil { walked = max(walked, next.done) }
        // The bar never moves backwards, even when this scan finds more files than the last one.
        if let value = next.fraction(expected: expected) { fraction = max(fraction ?? 0, value) }
    }
    func timeLeft(now: Date) -> String? {
        let elapsed = now.timeIntervalSince(started)
        guard let fraction, fraction >= 0.05, elapsed >= 2 else { return nil }
        let left = elapsed * (1 - fraction) / fraction
        if fraction >= 0.99 || left < 5 { return "Almost done" }
        return left < 90 ? "About \(Int((left / 5).rounded(.up)) * 5) seconds left" : "About \(Int((left / 60).rounded(.up))) minutes left"
    }
    /// macOS pauses the task while it waits for an answer to a permission prompt.
    func mayBeWaiting(now: Date) -> Bool { now.timeIntervalSince(changed) >= 6 }
}

struct WorkStrip: View {
    @ObservedObject var model: CareModel
    var body: some View {
        if let work = model.work {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(work.latest.title).font(.callout.weight(.medium))
                        if work.latest.steps > 1 { Text("Step \(work.latest.step) of \(work.latest.steps)").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Text(status(work, now: context.date)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if model.canStop { Button(model.stopping ? "Stopping…" : "Stop") { model.stop() }.disabled(model.stopping).help("Finishes the current item, then stops. Items already moved stay listed in Recovery.") }
                    }
                    if let fraction = work.fraction { ProgressView(value: fraction).accessibilityLabel(work.latest.title) }
                    else { ProgressView().progressViewStyle(.linear).accessibilityLabel(work.latest.title) }
                    if work.mayBeWaiting(now: context.date) {
                        Label("Still working. If macOS is asking for access to a folder, answer it to continue.", systemImage: "hand.raised").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
    private func status(_ work: WorkProgress, now: Date) -> String {
        let latest = work.latest
        let count = latest.total.map { "\(latest.done.formatted()) of \($0.formatted())" } ?? (latest.done > 0 ? "\(latest.done.formatted()) checked" : nil)
        return [count, work.timeLeft(now: now)].compactMap { $0 }.joined(separator: " • ")
    }
}
