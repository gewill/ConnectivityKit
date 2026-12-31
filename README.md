# ConnectivityKit

面向 iOS 16+ 和 macOS 13+ 的 Swift 6 独立包。提供 `ConnectivityCore`，仅使用系统框架。它不发起连通性探测，不保存请求数据，也不提供弹窗、缓存或业务授权逻辑。

## 安装 0.2.0

在 Xcode 的 Package Dependencies 中添加 https://github.com/gewill/ConnectivityKit.git，选择 Exact Version 0.2.0，将 `ConnectivityCore` 加到应用目标。

在 Swift Package 的 `dependencies` 中添加以下依赖。

```swift
.package(url: "https://github.com/gewill/ConnectivityKit.git", exact: "0.2.0")
```

在使用该库的目标中添加 `.product(name: "ConnectivityCore", package: "ConnectivityKit")`。使用 [MIT 许可](LICENSE)。

## 监听路径

```swift
import ConnectivityCore
import Foundation

@MainActor
final class NetworkState {
  private(set) var path = NetworkSnapshot(status: .unknown)
  private var observation: PathObservation?

  init() {
    observation = PathObservation(onChange: { [weak self] snapshot in
      DispatchQueue.main.async { [weak self] in
        self?.path = snapshot
      }
    })
  }
}
```

持有观察对象期间，回调在私有串行队列执行。释放时取消监听，已排队的回调可能仍会执行。首次值是初态，相同值可能重复。需要原始路由信息时可改用 `init(onPath:)`。

- `isAvailable` 表示系统当前有可用路径。目标服务的响应仍以实际请求为准。
- `displayInterface` 仅供显示。混合路径的费用判断使用全部接口。
- `allowsPrefetch` 是保守的流量条件。应用另行判断电量、用户偏好和刷新时机，用户主动读取不受该属性限制。

## 恢复读取

```swift
import ConnectivityCore
import Foundation

@MainActor
func download(_ url: URL) async throws -> Data {
  let policy = ReadRetryPolicy(delaysNanoseconds: [500_000_000, 1_500_000_000])
  let (data, response) = try await policy.read {
    try await URLSession.shared.data(from: url)
  }
  guard (response as? HTTPURLResponse)?.statusCode == 200 else {
    throw URLError(.badServerResponse)
  }
  return data
}
```

`read` 执行首次读取，再按延迟数组为指定的 `URLError` 补试。上例最多三次请求。取消、证书错误和 HTTP 响应不触发此策略。不要包裹支付、删除、上传、数据库写入等操作。解析、写缓存和检查会话归属放在成功读取之后。

已有失败状态的页面使用 `retry(while:attempt:)` 或每个资源持有一个 `RecoveryCoordinator`，避免同一请求叠加重试。两者从第一次等待开始。业务层提供当前失败的 UUID 和有效性检查，手动重试或切换账户后使旧 UUID 失效。协调器合并并发的相同 UUID，新的 UUID 会阻止旧任务继续重试。已经发出的读取仍由调用方取消或忽略过期结果。返回 true 表示预算用尽且当前失败仍有效。

重试 API 运行于 MainActor，适用于应用的异步读取协调。耗时解码或磁盘操作由调用方安排。SDK 特有的包装错误需要先解包，再检查 `URLError.isConnectivityFailure`。

## 验证

运行 `swift test --filter ConnectivityCoreTests`。用例覆盖路径初态、接口与费用、错误分类、重试次数、过期任务、取消和并发合并。系统路径冒烟测试不要求公网可达。

## 断网后的读取（0.2.0）

在主线程为业务范围保留一个 `ReadRecovery<String>`。将前台状态和路径可用性合并后传入 `setAvailable`。断网读取失败时调用 `enqueue`，同一资源沿用同一个 UUID。默认已在线时立即尝试一次，短重试预算耗尽时传入 `waitForReconnect: true` 等待下一次恢复，返回 false 会等下一次恢复事件。传入的闭包应弱引用所有者，检查账户、资源与取消状态，成功或永久失败返回 true。手动刷新、切换账户或删除资源时调用 `cancel`。跨启动由应用保存待刷新标记，不保存认证信息。

手动和自动读取可共享 `ReadFlights<String>.read(_:generation:operation:)`。相同资源及版本的并发调用共享结果。版本变化或显式取消会取消旧任务。发起者取消时会取消共享任务，其他等待者不会取消它。取消是协作式的，提交缓存前仍须检查取消和业务身份。仅用于幂等读取。
