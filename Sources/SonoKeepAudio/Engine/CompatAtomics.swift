import Darwin
import Foundation
import CSonoKeepAtomics

/// Memory ordering options mirroring `Synchronization` for macOS 14+ wait-free atomics.
internal enum CompatAtomicLoadOrdering {
    case relaxed
    case acquiring
}

internal enum CompatAtomicStoreOrdering {
    case relaxed
    case releasing
}

internal enum CompatAtomicUpdateOrdering {
    case acquiringAndReleasing
}

/// Wait-free atomic `Bool` backed by Clang/C11 hardware atomic builtins (macOS 14+ compatible).
/// Heap storage is allocated once at initialization so real-time audio threads perform zero allocations.
internal final class CompatAtomicBool: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<SKAtomicBool>

    init(_ initialValue: Bool) {
        storage = UnsafeMutablePointer<SKAtomicBool>.allocate(capacity: 1)
        sk_atomic_bool_init(storage, initialValue)
    }

    deinit {
        storage.deallocate()
    }

    @inline(__always)
    func load(ordering: CompatAtomicLoadOrdering) -> Bool {
        switch ordering {
        case .relaxed:
            return sk_atomic_bool_load_relaxed(storage)
        case .acquiring:
            return sk_atomic_bool_load_acquire(storage)
        }
    }

    @inline(__always)
    func store(_ value: Bool, ordering: CompatAtomicStoreOrdering) {
        switch ordering {
        case .relaxed:
            sk_atomic_bool_store_relaxed(storage, value)
        case .releasing:
            sk_atomic_bool_store_release(storage, value)
        }
    }

    @inline(__always)
    func exchange(_ value: Bool, ordering: CompatAtomicUpdateOrdering) -> Bool {
        switch ordering {
        case .acquiringAndReleasing:
            return sk_atomic_bool_exchange_acq_rel(storage, value)
        }
    }
}

/// Wait-free atomic `UInt32` backed by Clang/C11 hardware atomic builtins (macOS 14+ compatible).
internal final class CompatAtomicUInt32: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<SKAtomicUInt32>

    init(_ initialValue: UInt32) {
        storage = UnsafeMutablePointer<SKAtomicUInt32>.allocate(capacity: 1)
        sk_atomic_u32_init(storage, initialValue)
    }

    deinit {
        storage.deallocate()
    }

    @inline(__always)
    func load(ordering: CompatAtomicLoadOrdering) -> UInt32 {
        switch ordering {
        case .relaxed:
            return sk_atomic_u32_load_relaxed(storage)
        case .acquiring:
            return sk_atomic_u32_load_acquire(storage)
        }
    }

    @inline(__always)
    func store(_ value: UInt32, ordering: CompatAtomicStoreOrdering) {
        switch ordering {
        case .relaxed:
            sk_atomic_u32_store_relaxed(storage, value)
        case .releasing:
            sk_atomic_u32_store_release(storage, value)
        }
    }
}

/// Wait-free atomic `UInt64` backed by Clang/C11 hardware atomic builtins (macOS 14+ compatible).
internal final class CompatAtomicUInt64: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<SKAtomicUInt64>

    init(_ initialValue: UInt64) {
        storage = UnsafeMutablePointer<SKAtomicUInt64>.allocate(capacity: 1)
        sk_atomic_u64_init(storage, initialValue)
    }

    deinit {
        storage.deallocate()
    }

    @inline(__always)
    func load(ordering: CompatAtomicLoadOrdering) -> UInt64 {
        switch ordering {
        case .relaxed:
            return sk_atomic_u64_load_relaxed(storage)
        case .acquiring:
            return sk_atomic_u64_load_acquire(storage)
        }
    }

    @inline(__always)
    func store(_ value: UInt64, ordering: CompatAtomicStoreOrdering) {
        switch ordering {
        case .relaxed:
            sk_atomic_u64_store_relaxed(storage, value)
        case .releasing:
            sk_atomic_u64_store_release(storage, value)
        }
    }

    @inline(__always)
    @discardableResult
    func compareExchange(
        expected: UInt64,
        desired: UInt64,
        ordering: CompatAtomicUpdateOrdering
    ) -> Bool {
        switch ordering {
        case .acquiringAndReleasing:
            return UnsafeMutableRawPointer(storage).withMemoryRebound(to: Int64.self, capacity: 1) { ptr in
                OSAtomicCompareAndSwap64Barrier(
                    Int64(bitPattern: expected),
                    Int64(bitPattern: desired),
                    ptr
                )
            }
        }
    }
}
