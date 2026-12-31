import Network

/// A path observation, independent of authentication and endpoint availability.
public struct NetworkSnapshot: Equatable, Sendable {
  public enum Status: Sendable { case unknown, unavailable, requiresConnection, available }
  public enum Interface: Sendable { case wifi, cellular, wired, other }

  public let status: Status
  public let interfaces: Set<Interface>
  public let isExpensive: Bool
  public let isConstrained: Bool

  public init(status: Status, interfaces: Set<Interface> = [],
              isExpensive: Bool = false, isConstrained: Bool = false) {
    self.status = status
    self.interfaces = interfaces
    self.isExpensive = isExpensive
    self.isConstrained = isConstrained
  }

  public init(path: NWPath) {
    let status: Status
    switch path.status {
    case .satisfied: status = .available
    case .unsatisfied: status = .unavailable
    case .requiresConnection: status = .requiresConnection
    @unknown default: status = .unknown
    }
    var types = Set<Interface>()
    if path.usesInterfaceType(.wifi) { types.insert(.wifi) }
    if path.usesInterfaceType(.cellular) { types.insert(.cellular) }
    if path.usesInterfaceType(.wiredEthernet) { types.insert(.wired) }
    if path.usesInterfaceType(.other) || path.usesInterfaceType(.loopback) { types.insert(.other) }
    self.init(status: status, interfaces: types,
              isExpensive: path.isExpensive, isConstrained: path.isConstrained)
  }

  public var isAvailable: Bool { status == .available }

  /// Display preference only. Cost decisions consider all interfaces.
  public var displayInterface: Interface {
    if interfaces.contains(.wifi) { return .wifi }
    if interfaces.contains(.cellular) { return .cellular }
    if interfaces.contains(.wired) { return .wired }
    return .other
  }

  /// Conservative default for optional transfers. User-initiated reads stay independent.
  public var allowsPrefetch: Bool {
    isAvailable && !isExpensive && !isConstrained && !interfaces.contains(.cellular)
  }
}
