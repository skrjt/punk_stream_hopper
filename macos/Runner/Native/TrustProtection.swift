import CryptoKit
import Foundation
import Security

/// Protects installation trust records using a scoped Keychain key.
enum TrustProtection {
  /// Errors produced by trust storage and authentication.
  enum Failure: Error {
    /// Scope or payload outside the accepted bounds.
    case invalidInput

    /// Stored key material has the wrong length.
    case invalidKey

    /// Encrypted state cannot be opened.
    case invalidState

    /// Keychain operation failed with the supplied status.
    case keychain(OSStatus)
  }

  /// Keychain service namespace for trust records.
  private static let service = "dev.punk.punkStreamHopper.trust-state.v1"

  /// Encryption key size in bytes.
  private static let keyLength = 32

  /// Maximum encoded scope size in bytes.
  private static let maxScopeBytes = 4096

  /// Maximum plaintext size in bytes.
  private static let maxStateBytes = 64 * 1024

  /// Nonce and tag overhead in bytes.
  private static let sealedOverhead = 12 + 16

  /// Seals a record and binds it to the installation scope.
  static func protect(scope: String, data: Data) throws -> Data {
    guard data.count <= maxStateBytes else { throw Failure.invalidInput }
    let binding = try binding(scope: scope)
    let key = try key(for: binding.account, create: true)
    let sealed = try AES.GCM.seal(data, using: key, authenticating: binding.aad)
    guard let combined = sealed.combined else { throw Failure.invalidState }
    return combined
  }

  /// Authenticates and opens a record within its original scope.
  static func unprotect(scope: String, data: Data) throws -> Data {
    guard (sealedOverhead...(maxStateBytes + sealedOverhead)).contains(data.count) else {
      throw Failure.invalidInput
    }
    let binding = try binding(scope: scope)
    let key = try key(for: binding.account, create: false)
    let sealed = try AES.GCM.SealedBox(combined: data)
    return try AES.GCM.open(sealed, using: key, authenticating: binding.aad)
  }

  /// Derives a Keychain account and authenticated context for the scope.
  private static func binding(scope: String) throws -> (account: String, aad: Data) {
    guard (1...maxScopeBytes).contains(scope.utf8.count) else {
      throw Failure.invalidInput
    }
    let digest = SHA256.hash(data: Data(scope.utf8))
    let account = digest.map { String(format: "%02x", $0) }.joined()
    return (account, Data("\(service):\(account)".utf8))
  }

  /// Retrieves the account key and optionally creates a missing key.
  private static func key(for account: String, create: Bool) throws -> SymmetricKey {
    let identity: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      // The classic per-user Keychain supports locally signed builds.
      kSecUseDataProtectionKeychain as String: false,
    ]

    do {
      return try loadKey(identity: identity)
    } catch Failure.keychain(let status) where status == errSecItemNotFound && create {
      let key = SymmetricKey(size: .bits256)
      var item = identity
      item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
      let status = SecItemAdd(item as CFDictionary, nil)
      if status == errSecDuplicateItem {
        // Another instance of this installation may have created the key.
        return try loadKey(identity: identity)
      }
      guard status == errSecSuccess else { throw Failure.keychain(status) }
      return key
    }
  }

  /// Reads and validates key material for the given identity.
  private static func loadKey(identity: [String: Any]) throws -> SymmetricKey {
    var query = identity
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess else { throw Failure.keychain(status) }
    guard let data = result as? Data, data.count == keyLength else {
      throw Failure.invalidKey
    }
    return SymmetricKey(data: data)
  }
}
