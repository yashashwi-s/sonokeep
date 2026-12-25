import Foundation
open class BGTaskRequest: @unchecked Sendable { public let identifier: String; public var earliestBeginDate: Date?; init(identifier: String) { self.identifier = identifier } }
public final class BGProcessingTaskRequest: BGTaskRequest, @unchecked Sendable { public var requiresNetworkConnectivity = false; public var requiresExternalPower = false; public override init(identifier: String) { super.init(identifier: identifier) } }
open class BGTask: @unchecked Sendable { public let identifier = ""; public var expirationHandler: (() -> Void)?; public func setTaskCompleted(success: Bool) {} }
public final class BGProcessingTask: BGTask, @unchecked Sendable {}
public final class BGTaskScheduler: @unchecked Sendable { public static let shared = BGTaskScheduler(); public func submit(_ r: BGTaskRequest) throws {}; public func cancel(taskRequestWithIdentifier: String) {}; public func register(forTaskWithIdentifier: String, using: DispatchQueue?, launchHandler: @escaping (BGTask) -> Void) -> Bool { true } }
