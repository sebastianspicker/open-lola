// Holds the key of one session, derived from the passphrase once, to seal and open its media.
import CryptoKit
import Foundation

/// The key exists only inside the two closures: it is in no property, so no description, report or error
/// can show it, and nothing compares or encodes it.
struct UltraGridMediaCipher: Sendable {
    var seal: @Sendable (_ plaintext: Data, _ aad: Data, _ iv: Data?) throws -> Data
    var open: @Sendable (_ ciphertext: Data, _ aad: Data) throws -> Data

    init(_ configuration: UltraGridEncryptionConfiguration) {
        let mode = configuration.mode
        let key = UltraGridOpenSSLEncryption.key(passphrase: configuration.passphrase)
        seal = { try UltraGridOpenSSLEncryption.seal($0, aad: $1, mode: mode, key: key, iv: $2) }
        open = { try UltraGridOpenSSLEncryption.open($0, aad: $1, mode: mode, key: key) }
    }
}
