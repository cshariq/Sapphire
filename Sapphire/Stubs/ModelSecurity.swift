#if !SAPPHIRE_FULL_BUILD
import Foundation
import CryptoKit

enum ModelSecurity {
    static let encryptionKey = SymmetricKey(data: Data(count: 32))
}
#endif