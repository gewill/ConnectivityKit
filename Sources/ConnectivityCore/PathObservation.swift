import Dispatch
import Network

/// Retain for the duration of observation. Release to cancel. No network requests.
/// Callbacks run in order on a private serial queue. Capture the owner weakly.
/// The first callback supplies the initial state. Equal snapshots may recur.
public final class PathObservation {
  private let monitor = NWPathMonitor()

  public convenience init(onChange: @escaping @Sendable (NetworkSnapshot) -> Void) {
    self.init(onPath: { onChange(NetworkSnapshot(path: $0)) })
  }

  /// Capture transport-specific metadata here before crossing actor boundaries.
  public init(onPath: @escaping @Sendable (NWPath) -> Void) {
    monitor.pathUpdateHandler = onPath
    monitor.start(queue: DispatchQueue(label: "ConnectivityCore.path", qos: .utility))
  }

  deinit { monitor.cancel() }
}
