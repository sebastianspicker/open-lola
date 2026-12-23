import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Extends 16-bit sequence numbers past their wrap-around.
import Foundation

extension UltraGridCompatibilityRunner {
    static func extendSequenceNumber(_ sequenceNumber: UInt16, highest highestExtendedSequence: inout Int64) -> Int64 {
        let sequenceSpace: Int64 = 1 << 16
        let halfSequenceSpace = sequenceSpace / 2
        var extendedSequence = (highestExtendedSequence / sequenceSpace) * sequenceSpace
            + Int64(sequenceNumber)
        if extendedSequence - highestExtendedSequence > halfSequenceSpace {
            extendedSequence -= sequenceSpace
        } else if highestExtendedSequence - extendedSequence > halfSequenceSpace {
            extendedSequence += sequenceSpace
        }
        highestExtendedSequence = max(highestExtendedSequence, extendedSequence)
        return extendedSequence
    }
}
