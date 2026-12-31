import ConnectivityCore
import Foundation
import Testing

struct ConnectivityCoreTests {
  @Test func unknownIsNotAnOnlineSignal() {
    for status in [NetworkSnapshot.Status.unknown, .unavailable, .requiresConnection] {
      let path = NetworkSnapshot(status: status)
      #expect(!path.isAvailable)
      #expect(!path.allowsPrefetch)
    }
  }

  @Test func costAndDisplayAreIndependent() {
    let mixed = NetworkSnapshot(status: .available, interfaces: [.cellular, .wifi])
    #expect(mixed.displayInterface == .wifi)
    #expect(mixed.isAvailable && !mixed.allowsPrefetch)
    #expect(NetworkSnapshot(status: .available, interfaces: [.wired]).displayInterface == .wired)
    #expect(NetworkSnapshot(status: .available, interfaces: [.cellular]).displayInterface == .cellular)
    #expect(NetworkSnapshot(status: .available).displayInterface == .other)
    for flags in 0..<8 {
      let path = NetworkSnapshot(status: .available, interfaces: flags & 1 == 0 ? [.wifi] : [.cellular],
                                 isExpensive: flags & 2 != 0, isConstrained: flags & 4 != 0)
      #expect(path.allowsPrefetch == (flags == 0))
    }
  }

  @Test func errorClassification() {
    for code in [URLError.Code.notConnectedToInternet, .dataNotAllowed, .networkConnectionLost,
                 .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed] {
      #expect(URLError(code).isConnectivityFailure)
    }
    for code in [URLError.Code.cancelled, .userAuthenticationRequired, .badURL,
                 .serverCertificateUntrusted, .secureConnectionFailed, .badServerResponse] {
      #expect(!URLError(code).isConnectivityFailure)
    }
  }

  @Test @MainActor func retryBudgetAndEarlyExit() async {
    var calls = 0
    let policy = ReadRetryPolicy(delaysNanoseconds: [0, 0, 0])
    await policy.retry(while: { calls < 1 }) { calls += 1 }
    #expect(calls == 1)
    await policy.retry(while: { true }) { calls += 1 }
    #expect(calls == 4)
    await ReadRetryPolicy(delaysNanoseconds: []).retry(while: { true }) { calls += 1 }
    #expect(calls == 4)
  }

  @Test @MainActor func cancellationStopsFurtherReads() async {
    let task = Task { @MainActor in
      var calls = 0
      await ReadRetryPolicy(delaysNanoseconds: [0, 0]).retry(while: { true }) {
        calls += 1
        withUnsafeCurrentTask { $0?.cancel() }
      }
      return calls
    }
    #expect(await task.value == 1)
  }

  @Test @MainActor func staleAfterSuspension() async {
    var checks = 0
    await ReadRetryPolicy(delaysNanoseconds: [0]).retry(while: {
      checks += 1
      return checks == 1
    }) { Issue.record("Executed a stale read") }
    #expect(checks == 2)
  }

  @Test @MainActor func coalescesDuplicatesAndSupersedesOldTicket() async {
    let coordinator = RecoveryCoordinator()
    let ticket = UUID()
    let policy = ReadRetryPolicy(delaysNanoseconds: [0, 0])
    var events = [String]()
    await coordinator.recover(ticket: ticket, policy: policy, eligible: { true }) {
      events.append("original")
      await coordinator.recover(ticket: ticket, policy: policy, eligible: { true }) {
        events.append("duplicate")
      }
      await coordinator.recover(ticket: UUID(), policy: policy, eligible: { true }) {
        events.append("replacement")
      }
    }
    #expect(events == ["original", "replacement", "replacement"])
    await coordinator.recover(ticket: ticket, policy: policy, eligible: { events.count == 3 }) {
      events.append("next")
    }
    #expect(events.last == "next")
  }
}

extension ConnectivityCoreTests {
  @Test @MainActor func transientReadRetriesWithoutReplayingOtherErrors() async throws {
    let policy = ReadRetryPolicy(delaysNanoseconds: [0, 0])
    var calls = 0
    let result: Int = try await policy.read {
      calls += 1
      if calls == 1 { throw URLError(.notConnectedToInternet) }
      return 42
    }
    #expect(result == 42 && calls == 2)
    do {
      try await policy.read {
        calls += 1
        throw URLError(.serverCertificateUntrusted)
      }
    } catch let error as URLError {
      #expect(error.code == .serverCertificateUntrusted)
    }
    #expect(calls == 3)
  }

  @Test @MainActor func cancelledTicketCanImmediatelyResume() async {
    let coordinator = RecoveryCoordinator()
    let ticket = UUID()
    let policy = ReadRetryPolicy(delaysNanoseconds: [0])
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (gate, release) = AsyncStream<Void>.makeStream()
    let pending = Task { @MainActor in
      await coordinator.recover(ticket: ticket, policy: policy, eligible: { true }) {
        signal.finish()
        for await _ in gate {}
      }
    }
    for await _ in started {}
    pending.cancel()
    var resumed = false
    let exhausted = await coordinator.recover(ticket: ticket, policy: policy, eligible: { true }) {
      resumed = true
    }
    release.finish()
    #expect(await pending.value == false)
    #expect(resumed && exhausted)
  }

  @Test func receivesInitialSystemPathWithoutSendingTraffic() async {
    let (events, signal) = AsyncStream<NetworkSnapshot>.makeStream()
    let observation = PathObservation(onChange: { signal.yield($0) })
    defer { withExtendedLifetime(observation) { signal.finish() } }
    let received = await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await _ in events { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(5))
        return false
      }
      let result = await group.next()
      group.cancelAll()
      return result
    }
    #expect(received == true)
  }
}
