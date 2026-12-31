import Foundation
import os

public extension URLError {
  /// A connectivity hint, never evidence of a specific permission decision.
  var isConnectivityFailure: Bool {
    switch code {
    case .notConnectedToInternet, .dataNotAllowed, .networkConnectionLost, .timedOut,
         .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return true
    default: return false
    }
  }
}

/// Delays apply after an initial failed read. Does not own the caller's task.
public struct ReadRetryPolicy: Sendable {
  private let delays: [UInt64]

  public init(delaysNanoseconds: [UInt64]) { delays = delaysNanoseconds }

  /// Perform one idempotent read and retry only transient URL errors.
  /// HTTP status validation and side effects belong outside the read closure.
  @MainActor
  public func read<Value>(_ request: () async throws -> Value) async throws -> Value {
    var remaining = delays.makeIterator()
    while true {
      try Task.checkCancellation()
      do {
        let value = try await request()
        try Task.checkCancellation()
        return value
      } catch let error as URLError where error.isConnectivityFailure {
        try Task.checkCancellation()
        guard let delay = remaining.next() else { throw error }
        try await Task.sleep(nanoseconds: delay)
      }
    }
  }

  /// Recheck eligibility across each suspension, including cancellation and
  /// session invalidation. An attempt must update the caller's failure state.
  @MainActor
  public func retry(while eligible: () -> Bool, attempt: () async -> Void) async {
    for delay in delays {
      guard !Task.isCancelled, eligible() else { return }
      do { try await Task.sleep(nanoseconds: delay) } catch { return }
      guard !Task.isCancelled, eligible() else { return }
      await attempt()
    }
  }
}

/// One coordinator per read resource. Changing a ticket supersedes pending waits.
/// In-flight work must still validate its own session before publishing results.
@MainActor
public final class RecoveryCoordinator {
  private struct Run {
    let ticket: UUID
    let id = UUID()
    let cancelled = OSAllocatedUnfairLock(initialState: false)
  }
  private var active: Run?

  public init() {}

  /// Returns true only when the retry budget ran out and the read still needs recovery.
  @discardableResult
  public func recover(ticket: UUID, policy: ReadRetryPolicy, eligible: () -> Bool,
                      attempt: () async -> Void) async -> Bool {
    guard !Task.isCancelled, eligible() else { return false }
    if let active, active.ticket == ticket, !active.cancelled.withLock({ $0 }) { return false }
    let run = Run(ticket: ticket)
    active = run
    defer { if active?.id == run.id { active = nil } }
    // SwiftUI can restart the same ticket before the cancelled task unwinds.
    await withTaskCancellationHandler {
      await policy.retry(while: { self.active?.id == run.id && eligible() }, attempt: attempt)
    } onCancel: {
      run.cancelled.withLock { $0 = true }
    }
    return active?.id == run.id && !Task.isCancelled && eligible()
  }
}
