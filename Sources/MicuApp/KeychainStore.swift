// SPDX-License-Identifier: MIT

import Foundation
import Security

@MainActor
enum KeychainStore {
    private enum KeychainReadResult {
        case found(String)
        case notFound
        case failed(OSStatus)
    }

    private static let service = "dev.micu.gemini.app"
    private static let account = "gemini-api-key"

    private static var hasLoadedCache = false
    private static var cachedKey: String?
    private(set) static var lastLoadFailed = false

    static func save(apiKey: String) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try delete()
            return
        }

        guard let data = trimmed.data(using: .utf8) else {
            return
        }

        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        var status = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }

        if status != errSecSuccess {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Keychain への保存に失敗しました（コード: \(status)）。"]
            )
        }

        lastLoadFailed = false
        cachedKey = trimmed
        hasLoadedCache = true
    }

    static func load() -> String? {
        if hasLoadedCache {
            return cachedKey
        }

        switch loadFromKeychain(service: service) {
        case .found(let current):
            lastLoadFailed = false
            cachedKey = current
            hasLoadedCache = true
            return current

        case .failed:
            lastLoadFailed = true
            cachedKey = nil
            hasLoadedCache = false
            return nil

        case .notFound:
            lastLoadFailed = false
            break
        }

        cachedKey = nil
        hasLoadedCache = true
        return nil
    }

    static func delete() throws {
        try deleteFromKeychain(service: service)
        lastLoadFailed = false
        cachedKey = nil
        hasLoadedCache = true
    }

    private static func loadFromKeychain(service targetService: String) -> KeychainReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: targetService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return .notFound
        }
        guard status == errSecSuccess else {
            return .failed(status)
        }
        guard let data = item as? Data,
              let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return .notFound
        }
        return .found(value)
    }

    private static func deleteFromKeychain(service targetService: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: targetService,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Keychain からの削除に失敗しました（コード: \(status)）。"]
            )
        }
    }
}
