public protocol ObservableObject: AnyObject {}
@propertyWrapper public struct Published<V> { public var wrappedValue: V; public init(wrappedValue: V) { self.wrappedValue = wrappedValue } }
