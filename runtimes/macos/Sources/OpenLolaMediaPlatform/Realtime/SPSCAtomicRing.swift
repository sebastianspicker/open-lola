// Implements SPSCAtomicRing bounded buffering, isolating real-time ownership rules from audio and network loops.
import COpenLolaAtomics
import Darwin
import Foundation

/// Defines the finite operation result values recorded by single-producer single-consumer ring artifacts for deterministic validation and report interpretation.
public enum SPSCAtomicRingResult: Equatable, Sendable {
    case stored
    case empty
    case full
    case invalid
}

/// The end of a ring that a Core Audio IOProc serves; its thread may be replaced by the HAL.
enum SPSCAtomicRingEnd: Sendable {
    case producer
    case consumer
}

/// Shares the lock-free cursor publication and single-owner validation used by SPSC rings.
final class SPSCAtomicRingState: @unchecked Sendable {
    let capacity: Int

    // Correctness depends on COpenLolaAtomics implementing release stores and acquire loads:
    // open_lola_atomic_u64_store with memory_order_release and
    // open_lola_atomic_u64_load with memory_order_acquire.
    private var readIndex = OpenLolaAtomicUInt64()
    private var writeIndex = OpenLolaAtomicUInt64()
    private var producerThreadID = OpenLolaAtomicUInt64()
    private var consumerThreadID = OpenLolaAtomicUInt64()
    private var ownerViolationCountStorage = OpenLolaAtomicUInt64()
    private var ownerChangeCountStorage = OpenLolaAtomicUInt64()
    private let callbackEnd: SPSCAtomicRingEnd?

    init(capacity: Int, callbackEnd: SPSCAtomicRingEnd? = nil) {
        precondition(capacity > 0, "capacity must be positive")
        precondition(UInt64(capacity) <= UInt64.max / 2, "capacity must preserve SPSC wrap-distance ordering")
        self.capacity = capacity
        self.callbackEnd = callbackEnd
        open_lola_atomic_u64_init(&readIndex, 0)
        open_lola_atomic_u64_init(&writeIndex, 0)
        open_lola_atomic_u64_init(&producerThreadID, 0)
        open_lola_atomic_u64_init(&consumerThreadID, 0)
        open_lola_atomic_u64_init(&ownerViolationCountStorage, 0)
        open_lola_atomic_u64_init(&ownerChangeCountStorage, 0)
    }

    /// Times the callback end was taken over by another thread.
    var ownerChangeCount: UInt64 {
        open_lola_atomic_u64_load(&ownerChangeCountStorage)
    }

    /// Forgets both owners. Only while no thread is inside either end.
    func resetOwners() {
        open_lola_atomic_u64_store(&producerThreadID, 0)
        open_lola_atomic_u64_store(&consumerThreadID, 0)
    }

    @inline(__always)
    func validateProducer() -> Bool {
        validateSingleOwner(&producerThreadID, mayMove: callbackEnd == .producer)
    }

    @inline(__always)
    func validateConsumer() -> Bool {
        validateSingleOwner(&consumerThreadID, mayMove: callbackEnd == .consumer)
    }

    @inline(__always)
    func reservePushSlot() -> (slot: Int, nextWriteIndex: UInt64)? {
        let write = open_lola_atomic_u64_load(&writeIndex)
        let read = open_lola_atomic_u64_load(&readIndex)
        // This load-check-store sequence is safe only for SPSC ownership: the producer
        // is the sole writer of writeIndex and the consumer is the sole writer of readIndex.
        // Release/acquire atomics publish storage writes before writeIndex advances and
        // publish consumed slots before readIndex advances.
        // Unsigned subtraction is intentional: capacity is bounded to less than half the UInt64 range,
        // so write-read distinguishes full from empty even as indices wrap.
        guard write - read < UInt64(capacity) else {
            return nil
        }
        return (Int(write % UInt64(capacity)), write &+ 1)
    }

    @inline(__always)
    func reservePopSlot() -> (slot: Int, readIndex: UInt64)? {
        let read = open_lola_atomic_u64_load(&readIndex)
        let write = open_lola_atomic_u64_load(&writeIndex)
        // The producer cannot mutate readIndex and the consumer cannot mutate writeIndex;
        // changing that ownership model would make the check/use sequence a TOCTOU race.
        guard read < write else {
            return nil
        }
        return (Int(read % UInt64(capacity)), read)
    }

    @inline(__always)
    func publishWriteIndex(_ nextWriteIndex: UInt64) {
        open_lola_atomic_u64_store(&writeIndex, nextWriteIndex)
    }

    @inline(__always)
    func publishReadIndex(_ nextReadIndex: UInt64) {
        open_lola_atomic_u64_store(&readIndex, nextReadIndex)
    }

    @inline(__always)
    func readIndexValue() -> UInt64 {
        open_lola_atomic_u64_load(&readIndex)
    }

    @inline(__always)
    func writeIndexValue() -> UInt64 {
        open_lola_atomic_u64_load(&writeIndex)
    }

    private func validateSingleOwner(_ owner: inout OpenLolaAtomicUInt64, mayMove: Bool) -> Bool {
        let currentThreadID = currentSPSCThreadID()
        var expected: UInt64 = 0
        if open_lola_atomic_u64_compare_exchange(&owner, &expected, currentThreadID) {
            return true
        }
        let registeredThreadID = open_lola_atomic_u64_load(&owner)
        if registeredThreadID == currentThreadID {
            return true
        }
        guard mayMove else {
            _ = open_lola_atomic_u64_fetch_add(&ownerViolationCountStorage, 1)
            return false
        }
        // The HAL never runs one IOProc on two threads at once, so the earlier owner has left this end and
        // cannot touch it at the same time. What it wrote is published by its release stores of the cursor
        // and the slot flags, which the new thread reads with acquire loads before using them.
        open_lola_atomic_u64_store(&owner, currentThreadID)
        _ = open_lola_atomic_u64_fetch_add(&ownerChangeCountStorage, 1)
        return true
    }
}

private func currentSPSCThreadID() -> UInt64 {
    var threadID: UInt64 = 0
    pthread_threadid_np(nil, &threadID)
    return max(threadID, 1)
}
