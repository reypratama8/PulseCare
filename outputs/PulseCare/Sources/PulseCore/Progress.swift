import Foundation

/// What a long task is doing now. Work reports it through a task-local handler, so nothing is passed around when nobody listens.
public struct ScanProgress: Sendable {
    public var title: String
    public var step = 1, steps = 1
    /// Items finished in this step, and how many there are when that is known.
    public var done = 0, total: Int?
    /// The part of the whole bar that this step fills.
    var span = 0.0...1.0
    public init(title: String, done: Int = 0, total: Int? = nil) { self.title = title; self.done = done; self.total = total }

    @TaskLocal public static var handler: (@Sendable (ScanProgress) -> Void)?

    static func send(_ title: String, step: Int = 1, of steps: Int = 1, done: Int, total: Int? = nil) {
        guard let handler else { return }
        var value = ScanProgress(title: title, done: done, total: total)
        value.step = step; value.steps = steps
        value.span = Double(step - 1) / Double(steps)...Double(step) / Double(steps)
        handler(value)
    }
    /// Runs one step of a larger task. Reports from inside it count toward this step only.
    static func stage<T: Sendable>(_ title: String, step: Int, of steps: Int, span: ClosedRange<Double>, _ work: @Sendable () async throws -> T) async rethrows -> T {
        let outer = handler
        let inner: @Sendable (ScanProgress) -> Void = { value in
            var value = value
            value.title = title; value.step = step; value.steps = steps; value.span = span
            outer?(value)
        }
        inner(ScanProgress(title: title))
        return try await $handler.withValue(inner, operation: work)
    }
    /// How much of the whole task is finished. `expected` is the size of the first step when an earlier scan measured it.
    public func fraction(expected: Int?) -> Double? {
        guard let size = total ?? (step == 1 ? expected : nil), size > 0 else { return step == 1 ? nil : span.lowerBound }
        return span.lowerBound + min(1, Double(done) / Double(size)) * (span.upperBound - span.lowerBound)
    }
}
