import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Measures operations with a monotonic clock and summarizes warmup and percentile samples, keeping timing statistics consistent across benchmarks.
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import os

// swiftlint:disable:next type_name

/// Measures operations with a monotonic clock and summarizes warm-up and repeated samples.
public enum LatencyBenchmark {
    public static func measure<T>(_ operation: () throws -> T) rethrows -> (
        value: T,
        durationMicroseconds: Double
    ) {
        let start = monotonicNanoseconds()
        let value = try operation()
        let end = monotonicNanoseconds()
        precondition(end >= start, "LatencyBenchmark monotonic clock went backwards")
        let durationMicroseconds = Double(end - start) / 1_000
        return (value, durationMicroseconds)
    }

    private static func monotonicNanoseconds() -> UInt64 {
        #if canImport(Darwin)
        return clock_gettime_nsec_np(CLOCK_MONOTONIC)
        #else
        var timestamp = timespec()
        clock_gettime(CLOCK_MONOTONIC, &timestamp)
        return UInt64(timestamp.tv_sec) * 1_000_000_000 + UInt64(timestamp.tv_nsec)
        #endif
    }
}
