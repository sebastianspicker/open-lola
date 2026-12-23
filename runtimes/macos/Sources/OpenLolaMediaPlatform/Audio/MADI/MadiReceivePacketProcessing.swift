// Applies received MADI packets to pending deadlines and selects playout or recovery blocks so sequence handling stays inside the receive engine.
import Foundation

extension MadiReceiveEngine {
    mutating func packetReception(
        _ packet: UdpPcmV2Packet,
        receivedAtHostTimeNanoseconds: UInt64
    ) throws -> MadiReceivePacketReception {
        let playoutFrame = try Self.targetPlayoutFrame(
            senderFrameIndex: packet.header.senderFrameIndex,
            targetFrames: currentTargetFrames
        )
        let clock = MadiReceivePacketClock(
            senderHostTimeNanoseconds: packet.header.senderHostTimeNanoseconds,
            receivedAtHostTimeNanoseconds: receivedAtHostTimeNanoseconds
        )
        recordPacketAge(
            senderHostTimeNanoseconds: packet.header.senderHostTimeNanoseconds,
            receivedAtHostTimeNanoseconds: receivedAtHostTimeNanoseconds
        )
        movePlayoutToStreamIfLost(packet.header, playoutFrame: playoutFrame)
        guard playoutFrame >= nextDueFrame else {
            recordLateDrop()
            observeAdaptiveRxBuffer(
                sequenceNumber: packet.header.sequenceNumber,
                clock: clock,
                pressure: true
            )
            return .finished(.droppedLate)
        }
        // Judged before a fragment can take a pending slot; far-future frames would never become due.
        guard readyBlocks.accepts(playoutFrame: playoutFrame, nextDueFrame: nextDueFrame) else {
            recordFutureDrop()
            return .finished(.droppedFull)
        }
        return .proceed(MadiReceivePacketTiming(playoutFrame: playoutFrame, clock: clock))
    }

    /// A late start, a stall or a restart of one host can leave the whole stream behind or ahead of playout for
    /// good. A few single blocks outside the window are dropped as before; a run of them moves playout.
    private mutating func movePlayoutToStreamIfLost(_ header: UdpPcmV2PacketHeader, playoutFrame: UInt64) {
        // The frame comes from the network. No host gets this far, and playout must not run into the end of the range.
        guard playoutFrame <= UInt64.max / 2 else { return }
        guard playoutFrame < nextDueFrame
                || !readyBlocks.accepts(playoutFrame: playoutFrame, nextDueFrame: nextDueFrame) else {
            missedBlocks = MadiReceiveMissedBlockRun()
            return
        }
        guard missedBlocks.streamIsLost(
            afterFragmentOf: playoutFrame,
            fragmentCount: Int(header.fragmentCount),
            framesPerBlock: UInt64(mode.framesPerPacket)
        ) else { return }
        missedBlocks = MadiReceiveMissedBlockRun()
        nextDueFrame = playoutFrame - UInt64(currentTargetFrames)
        readyBlocks.removeAll()
        pendingDeadlines.removeAll()
        // A restarted host counts its packets from the start again.
        highestReceivedSequenceNumber = nil
        metrics.playoutReanchors = (metrics.playoutReanchors ?? 0) + 1
    }

    mutating func recordPacketOrdering(_ packet: UdpPcmV2Packet) {
        if let highest = highestReceivedSequenceNumber,
           packet.header.sequenceNumber < highest {
            metrics.reorderedPackets += 1
            metrics.rxBuffer.reorderedPackets? += 1
        }
        highestReceivedSequenceNumber = max(
            highestReceivedSequenceNumber ?? packet.header.sequenceNumber,
            packet.header.sequenceNumber
        )
    }

    mutating func pendingPacketState(
        for packet: UdpPcmV2Packet
    ) throws -> MadiReceivePendingPacketState {
        let key = MadiReceiveDeadlineKey(
            streamID: packet.header.streamID,
            sequenceNumber: packet.header.sequenceNumber
        )
        var pending = try pendingDeadlines.pending(for: key)
            ?? MadiReceivePendingDeadline(
                reference: packet.header,
                playoutFrame: Self.targetPlayoutFrame(
                    senderFrameIndex: packet.header.senderFrameIndex,
                    targetFrames: currentTargetFrames
                )
            )
        let insertResult: MadiReceivePendingInsertResult
        do {
            insertResult = try pending.insert(packet)
        } catch let error as UdpPcmV2FragmentReassemblyError {
            throw MadiReceiveError.reassembly(error)
        }
        switch insertResult {
        case .duplicate:
            recordDuplicate()
            return .waiting(.droppedDuplicate)
        case .stored:
            break
        }
        guard pending.isComplete else {
            return storePendingPacket(pending, for: key)
        }
        _ = pendingDeadlines.remove(for: key)
        do {
            return .complete(
                MadiReceiveCompletedPendingPacket(
                    reassembled: try pending.reassemble(),
                    receivedFragmentCount: pending.receivedFragmentCount,
                    expectedFragmentCount: pending.expectedFragmentCount
                )
            )
        } catch let error as UdpPcmV2FragmentReassemblyError {
            throw MadiReceiveError.reassembly(error)
        }
    }

    mutating func storePendingPacket(
        _ pending: MadiReceivePendingDeadline,
        for key: MadiReceiveDeadlineKey
    ) -> MadiReceivePendingPacketState {
        if !pendingDeadlines.store(pending, for: key) {
            metrics.allocationWarnings += 1
            // What is already due goes first, else whatever lies farthest ahead, which may be the new one.
            switch pendingDeadlines.evict(dueBefore: nextDueFrame, fartherThan: pending.playoutFrame) {
            case .due:
                recordLateDrop()
            case .farthest:
                recordFutureDrop()
            case .nothing:
                recordFutureDrop()
                return .waiting(.droppedFull)
            }
            _ = pendingDeadlines.store(pending, for: key)
        }
        return .waiting(
            .waitingForFragments(
                receivedFragmentCount: pending.receivedFragmentCount,
                expectedFragmentCount: pending.expectedFragmentCount
            )
        )
    }

    func playoutBlock(
        packet: UdpPcmV2Packet,
        playoutFrame: UInt64,
        mixedPayload: Data
    ) -> MadiReceivePlayoutBlock {
        MadiReceivePlayoutBlock(
            streamID: packet.header.streamID,
            sequenceNumber: packet.header.sequenceNumber,
            startFrame: playoutFrame,
            senderFrameIndex: packet.header.senderFrameIndex,
            frameCount: Int(packet.header.framesPerPacket),
            inputChannelCount: Int(packet.header.totalChannelCount),
            outputChannelCount: outputChannelCount,
            sampleFormat: packet.header.sampleFormat,
            payload: mixedPayload,
            mixRevision: mixStore.revision,
            latency: currentLatency()
        )
    }

    mutating func storeReadyBlock(
        _ block: MadiReceivePlayoutBlock,
        sequenceNumber: UInt64,
        clock: MadiReceivePacketClock
    ) -> MadiReceivePacketResult? {
        switch readyBlocks.store(block, nextDueFrame: nextDueFrame, overrunPolicy: overrunPolicy) {
        case .stored:
            return nil
        case .droppedNewest:
            recordOverrun()
            observeAdaptiveRxBuffer(
                sequenceNumber: sequenceNumber,
                clock: clock,
                pressure: true
            )
            return .droppedFull
        case .droppedOldest(let droppedBlock):
            _ = droppedBlock.sequenceNumber
            recordOverrun()
            return nil
        case .droppedMisaligned:
            metrics.droppedNetworkFragments += 1
            return .droppedFull
        case .droppedFuture:
            recordFutureDrop()
            observeAdaptiveRxBuffer(
                sequenceNumber: sequenceNumber,
                clock: clock,
                pressure: true
            )
            return .droppedFull
        }
    }

    mutating func completeQueuedPacket(
        _ packet: UdpPcmV2Packet,
        timing: MadiReceivePacketTiming
    ) -> MadiReceivePacketResult {
        metrics.completedBlocks += 1
        updateMaximumBufferedBlocks()
        observeAdaptiveRxBuffer(
            sequenceNumber: packet.header.sequenceNumber,
            clock: timing.clock,
            pressure: false
        )
        return .queued
    }

    mutating func missingPayloadResult(
        _ completed: MadiReceiveCompletedPendingPacket
    ) -> MadiReceivePacketResult {
        recordFragmentLoss()
        return .waitingForFragments(
            receivedFragmentCount: completed.receivedFragmentCount,
            expectedFragmentCount: completed.expectedFragmentCount
        )
    }

    public mutating func renderCallback() -> MadiReceiveRenderResult {
        let dueFrame = nextDueFrame
        nextDueFrame &+= UInt64(mode.framesPerPacket)

        guard dueFrame >= UInt64(currentTargetFrames) else {
            return .silence(startFrame: dueFrame, frameCount: mode.framesPerPacket)
        }
        warmupComplete = true

        let evictionsBefore = readyBlocks.lateEvictionCount
        if let block = readyBlocks.remove(playoutFrame: dueFrame) {
            metrics.renderedBlocks += 1
            updateMaximumBufferedBlocks()
            return .played(block)
        }
        if readyBlocks.lateEvictionCount != evictionsBefore {
            recordLateDrop()
        }

        if let pending = removePendingDeadline(playoutFrame: dueFrame) {
            pending.appendMissingFragmentIndices(to: &missingFragmentScratch)
            let missing = missingFragmentScratch
            recordFragmentLoss()
            return .sameDeadlineRecovery(
                recoveryBlock(
                    sequenceNumber: pending.reference.sequenceNumber,
                    startFrame: dueFrame,
                    missingFragmentIndices: missing
                )
            )
        }

        recordUnderrun()
        recordSameDeadlineRecovery()
        return .sameDeadlineRecovery(
            recoveryBlock(
                sequenceNumber: missingSequenceNumber(dueFrame: dueFrame),
                startFrame: dueFrame,
                missingFragmentIndices: allMissingFragmentIndices
            )
        )
    }

}
