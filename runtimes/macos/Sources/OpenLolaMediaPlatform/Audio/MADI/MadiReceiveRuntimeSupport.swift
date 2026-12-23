// Handles MADI receiver runtime bookkeeping around deadlines, mixing, and output callback work.
import Foundation

extension MadiReceiveEngine {
    func currentLatency() -> MadiReceiveBufferLatency {
        let packets = currentTargetFrames / mode.framesPerPacket
        return MadiReceiveBufferLatency(
            frames: currentTargetFrames,
            packets: packets,
            microseconds: RxBufferPolicy.microseconds(
                frames: currentTargetFrames,
                sampleRateHertz: rxBufferPolicy.sampleRateHertz
            )
        )
    }

    mutating func removePendingDeadline(
        playoutFrame: UInt64
    ) -> MadiReceivePendingDeadline? {
        pendingDeadlines.remove { $0.playoutFrame == playoutFrame }
    }

    static func targetPlayoutFrame(senderFrameIndex: UInt64, targetFrames: Int) throws -> UInt64 {
        let target = UInt64(targetFrames)
        let result = senderFrameIndex.addingReportingOverflow(target)
        guard !result.overflow else {
            throw MadiReceiveError.playoutFrameOverflow(
                senderFrameIndex: senderFrameIndex,
                targetFrames: targetFrames
            )
        }
        return result.partialValue
    }

    func recoveryBlock(
        sequenceNumber: UInt64,
        startFrame: UInt64,
        missingFragmentIndices: [UInt16]
    ) -> MadiReceiveRecoveryBlock {
        MadiReceiveRecoveryBlock(
            sequenceNumber: sequenceNumber,
            startFrame: startFrame,
            frameCount: mode.framesPerPacket,
            missingFragmentIndices: missingFragmentIndices,
            payloadByteCount: mode.framesPerPacket
                * outputChannelCount
                * mode.sampleFormat.bytesPerSample
        )
    }

    func missingSequenceNumber(dueFrame: UInt64) -> UInt64 {
        guard dueFrame >= UInt64(currentTargetFrames) else {
            return 0
        }
        return (dueFrame - UInt64(currentTargetFrames)) / UInt64(mode.framesPerPacket)
    }

    mutating func recordLateDrop() {
        metrics.latePackets += 1
        metrics.droppedNetworkFragments += 1
        metrics.lostPackets += 1
        metrics.rxBuffer.latePackets? += 1
        metrics.rxBuffer.lostPackets? += 1
    }

    mutating func recordDuplicate() {
        metrics.duplicatePackets += 1
        metrics.droppedNetworkFragments += 1
        metrics.rxBuffer.duplicatePackets? += 1
    }

    mutating func recordFragmentLoss() {
        metrics.lostPackets += 1
        metrics.fragmentLostPackets += 1
        metrics.sameDeadlineRecoveries += 1
        metrics.rxBuffer.lostPackets? += 1
        metrics.rxBuffer.fragmentLostPackets? += 1
        metrics.rxBuffer.plcEvents? += 1
    }

    mutating func recordUnderrun() {
        guard warmupComplete else {
            return
        }
        metrics.underruns += 1
        metrics.rxBuffer.underruns? += 1
    }

    mutating func recordOverrun() {
        metrics.overruns += 1
        metrics.droppedNetworkFragments += 1
        metrics.rxBuffer.overruns? += 1
    }

    mutating func recordFutureDrop() {
        metrics.futurePackets += 1
        metrics.droppedNetworkFragments += 1
        metrics.rxBuffer.futurePackets? += 1
    }

    mutating func recordSameDeadlineRecovery() {
        metrics.sameDeadlineRecoveries += 1
        metrics.rxBuffer.plcEvents? += 1
    }

    mutating func updateMaximumBufferedBlocks() {
        metrics.maximumBufferedBlocks = max(metrics.maximumBufferedBlocks, readyBlocks.count)
        metrics.rxBuffer.recordBufferedPacketCount(readyBlocks.count)
    }

    mutating func recordPacketAge(
        senderHostTimeNanoseconds: UInt64,
        receivedAtHostTimeNanoseconds: UInt64
    ) {
        guard receivedAtHostTimeNanoseconds >= senderHostTimeNanoseconds else {
            return
        }
        let age = Double(receivedAtHostTimeNanoseconds - senderHostTimeNanoseconds) / 1_000
        metrics.lastPacketAgeMicroseconds = age
        metrics.maximumPacketAgeMicroseconds = max(metrics.maximumPacketAgeMicroseconds ?? age, age)
    }

    mutating func observeAdaptiveRxBuffer(
        sequenceNumber: UInt64,
        clock: MadiReceivePacketClock,
        pressure: Bool
    ) {
        guard adaptiveRxBufferController != nil else {
            return
        }
        // Only the change of the transit time is used, so the offset between the hosts' clocks cancels.
        // A receive time of zero means the caller measured none.
        let jitterMicroseconds = clock.receivedAtHostTimeNanoseconds == 0 ? 0 : interarrivalJitter.observe(
            senderHostTimeNanoseconds: clock.senderHostTimeNanoseconds,
            arrivalNanoseconds: clock.receivedAtHostTimeNanoseconds
        )
        guard let decision = adaptiveRxBufferController?.observe(
            RxBufferAdaptationSample(
                sequenceNumber: sequenceNumber,
                jitterP99Microseconds: jitterMicroseconds,
                latePackets: pressure ? 1 : 0
            )
        ), decision.changed else {
            return
        }
        currentTargetFrames = decision.targetFrames
        metrics.rxBuffer.recordTargetFrames(decision.targetFrames)
        if let event = adaptiveRxBufferController?.targetChangeEvents.last {
            metrics.rxBuffer.recordTargetChange(event)
        }
    }
}
