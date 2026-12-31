import Foundation
import Security

/// API keys live ONLY here, in the iOS Keychain — the same
/// standard Blind Sight uses. Nothing sensitive is ever written
/// to UserDefaults or a file. The service is this app's own
/// bundle id, so the key belongs to Doppelganger alone.
enum KeychainStore {
  private static var service: String {
    Bundle.main.bundleIdentifier ?? "com.kita.doppelganger"
  }

  /// Saves (or, given an empty value, removes) a value, and
  /// reports whether the Keychain actually took it — build 4
  /// (audit design 17): the save used to ignore the SecItemAdd
  /// result, so a failed write was announced as saved.
  @discardableResult
  static func set(_ value: String, account: String) -> Bool {
    let data = Data(value.utf8)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    SecItemDelete(query as CFDictionary)
    guard !value.isEmpty else { return true }
    var attributes = query
    attributes[kSecValueData as String] = data
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
  }

  static func get(_ account: String) -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var result: AnyObject?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func has(_ account: String) -> Bool {
    guard let value = get(account) else { return false }
    return !value.isEmpty
  }
}

enum KeychainAccount {
  static let openRouterAPIKey = "openrouter.apiKey"
}
