import CryptoKit
import Foundation
import Security

enum TrustProtection {
  enum Failure: Error {
    case invalidInput
    case invalidKey
    case invalidState
    case keychain(OSStatus)
  }

  private static let service = "dev.punk.punkStreamHopper.trust-state.v1"
  private static let keyLength = 32
  private static let maxScopeBytes = 4096
  private static let maxStateBytes = 64 * 1024
  private static let sealedOverhead = 12 + 16

  static func protect(scope: String, data: Data) throws -> Data {
    guard data.count <= maxStateBytes else { throw Failure.invalidInput }
    let binding = try binding(scope: scope)
    let key = try key(for: binding.account, create: true)
    let sealed = try AES.GCM.seal(data, using: key, authenticating: binding.aad)
    guard let combined = sealed.combined else { throw Failure.invalidState }
    return combined
  }

  static func unprotect(scope: String, data: Data) throws -> Data {
    guard (sealedOverhead...(maxStateBytes + sealedOverhead)).contains(data.count) else {
      throw Failure.invalidInput
    }
    let binding = try binding(scope: scope)
    let key = try key(for: binding.account, create: false)
    let sealed = try AES.GCM.SealedBox(combined: data)
    return try AES.GCM.open(sealed, using: key, authenticating: binding.aad)
  }

  private static func binding(scope: String) throws -> (account: String, aad: Data) {
    guard (1...maxScopeBytes).contains(scope.utf8.count) else {
      throw Failure.invalidInput
    }
    let digest = SHA256.hash(data: Data(scope.utf8))
    let account = digest.map { String(format: "%02x", $0) }.joined()
    return (account, Data("\(service):\(account)".utf8))
  }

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
