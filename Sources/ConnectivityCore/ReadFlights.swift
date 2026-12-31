import Foundation

/// One pending read per resource. Drive `setAvailable` from foreground and path
/// state. A failed attempt waits for another edge, never an unbounded retry loop.
/// Persist only the resource identity in the host, then enqueue it on relaunch.
@MainActor
public final class ReadRecovery<Key: Hashable & Sendable> {
  private struct Entry {
    let ticket: UUID
    let eligible: @MainActor () -> Bool
    let attempt: @MainActor () async -> Bool
  }
  private struct Run: Sendable {
    let id: UUID
    let task: Task<Void, Never>
  }
  private var pending: [Key: Entry] = [:]
  private var runs: [Key: Run] = [:]
  private var available = false

  public init() {}

  public func setAvailable(_ value: Bool) {
    guard value != available else { return }
    available = value
    if value {
      for key in Array(pending.keys) { start(key) }
    } else {
      for run in runs.values { run.task.cancel() }
      runs.removeAll()
    }
  }

  /// Reusing a ticket is idempotent. Supply a new ticket after a manual read.
  /// Return true on success or terminal failure. Check cancellation before writing.
  public func enqueue(_ key: Key, ticket: UUID, waitForReconnect: Bool = false, eligible: @escaping @MainActor () -> Bool,
                      attempt: @escaping @MainActor () async -> Bool) {
    guard pending[key]?.ticket != ticket else { return }
    cancel(key)
    pending[key] = Entry(ticket: ticket, eligible: eligible, attempt: attempt)
    if !waitForReconnect { start(key) }
  }

  public func cancel(_ key: Key) {
    pending[key] = nil
    runs.removeValue(forKey: key)?.task.cancel()
  }

  private func start(_ key: Key) {
    guard available, runs[key] == nil, let entry = pending[key] else { return }
    let id = UUID()
    let task = Task { @MainActor [weak self] in
      guard !Task.isCancelled else { return }
      let done: Bool
      if entry.eligible() { done = await entry.attempt() } else { done = true }
      guard let self, self.runs[key]?.id == id else { return }
      self.runs[key] = nil
      if done { self.pending[key] = nil }
    }
    runs[key] = Run(id: id, task: task)
  }

  deinit { for run in runs.values { run.task.cancel() } }
}

/// Concurrent readers of one generation share a single operation and its result.
/// The first caller owns cancellation. Deletion or replacement invalidates the run.
@MainActor
public final class ReadFlights<Key: Hashable & Sendable> {
  private struct Run: Sendable {
    let id = UUID()
    let generation: String
    let task: Task<Void, Error>
  }
  private var runs: [Key: Run] = [:]
  public init() {}

  public func cancel(_ key: Key) {
    runs.removeValue(forKey: key)?.task.cancel()
  }

  public func read(_ key: Key, generation: String,
                   operation: @escaping @MainActor () async throws -> Void) async throws {
    try Task.checkCancellation()
    if let run = runs[key], run.generation == generation, !run.task.isCancelled {
      try await run.task.value
      try Task.checkCancellation()
      return
    }
    cancel(key)
    let run = Run(generation: generation, task: Task { @MainActor in
      try Task.checkCancellation()
      try await operation()
      try Task.checkCancellation()
    })
    runs[key] = run
    defer { if runs[key]?.id == run.id { runs[key] = nil } }
    try await withTaskCancellationHandler {
      try await run.task.value
      try Task.checkCancellation()
    } onCancel: { run.task.cancel() }
  }
}
