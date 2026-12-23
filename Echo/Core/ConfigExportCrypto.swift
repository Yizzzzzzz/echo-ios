import CryptoKit
import Foundation

struct EchoConfigPackage: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var schemaVersion: Int = currentVersion
    var exportedAt: Date = Date()
    var includesCredentials: Bool = false
    var settings: [String: String] = [:]
    var credentials: [String: String]? = nil
}

struct EchoEncryptedEnvelope: Codable, Equatable, Sendable {
    static let expectedMagic = "ECHO_CFG_V1"

    var magic: String = expectedMagic
    var kdf: String = "HKDF-SHA256"
    var salt: Data
    var nonce: Data
    var ciphertext: Data
    var tag: Data
}

enum ConfigCryptoError: LocalizedError, Equatable {
    case emptyPassword
    case invalidFormat
    case unsupportedVersion
    case wrongPasswordOrCorrupted

    var errorDescription: String? {
        switch self {
        case .emptyPassword: return "请输入保护密码"
        case .invalidFormat: return "不是有效的 Echo 配置文件"
        case .unsupportedVersion: return "不支持此配置文件版本"
        case .wrongPasswordOrCorrupted: return "密码错误或配置文件已损坏"
        }
    }
}

enum ConfigExportCrypto {
    static func deriveKey(password: String, salt: Data) -> SymmetricKey {
        let ikm = SymmetricKey(data: Data(password.utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: Data("echo.config.v1".utf8),
            outputByteCount: 32
        )
    }

    static func encrypt(package: EchoConfigPackage, password: String) throws -> Data {
        guard !password.isEmpty else { throw ConfigCryptoError.emptyPassword }
        let plaintext = try JSONEncoder().encode(package)
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let key = deriveKey(password: password, salt: salt)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        let envelope = EchoEncryptedEnvelope(
            salt: salt,
            nonce: Data(nonce),
            ciphertext: sealed.ciphertext,
            tag: sealed.tag
        )
        return try JSONEncoder().encode(envelope)
    }

    static func decrypt(data: Data, password: String) throws -> EchoConfigPackage {
        guard !password.isEmpty else { throw ConfigCryptoError.emptyPassword }
        guard let envelope = try? JSONDecoder().decode(EchoEncryptedEnvelope.self, from: data),
              envelope.magic == EchoEncryptedEnvelope.expectedMagic else {
            throw ConfigCryptoError.invalidFormat
        }
        let key = deriveKey(password: password, salt: envelope.salt)
        do {
            let nonce = try AES.GCM.Nonce(data: envelope.nonce)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: envelope.ciphertext, tag: envelope.tag)
            let plaintext = try AES.GCM.open(box, using: key)
            let package = try JSONDecoder().decode(EchoConfigPackage.self, from: plaintext)
            guard package.schemaVersion == EchoConfigPackage.currentVersion else {
                throw ConfigCryptoError.unsupportedVersion
            }
            return package
        } catch let error as ConfigCryptoError {
            throw error
        } catch {
            throw ConfigCryptoError.wrongPasswordOrCorrupted
        }
    }
}

enum EchoConfigTransferService {
    private static let exportedPrefixes = [
        "echo.",
        "listenTogether."
    ]

    static func captureCurrentConfig(includeCredentials: Bool) -> EchoConfigPackage {
        let defaults = UserDefaults.standard.dictionaryRepresentation()
        var settings: [String: String] = [:]
        for (key, value) in defaults {
            guard exportedPrefixes.contains(where: { key.hasPrefix($0) }) else { continue }
            if let str = value as? String {
                settings[key] = "s:" + str
            } else if let boolVal = value as? Bool {
                settings[key] = "b:" + (boolVal ? "1" : "0")
            } else if let intVal = value as? Int {
                settings[key] = "i:\(intVal)"
            } else if let doubleVal = value as? Double {
                settings[key] = "d:\(doubleVal)"
            }
        }

        var creds: [String: String]? = nil
        if includeCredentials {
            var dict: [String: String] = [:]
            let gh = KeychainStore.load(account: "github.pat")
            if !gh.isEmpty { dict["github.pat"] = gh }
            let dav = KeychainStore.load(account: "webdav.password")
            if !dav.isEmpty { dict["webdav.password"] = dav }
            creds = dict
        }

        return EchoConfigPackage(
            schemaVersion: EchoConfigPackage.currentVersion,
            exportedAt: Date(),
            includesCredentials: includeCredentials,
            settings: settings,
            credentials: creds
        )
    }

    static func applyConfig(_ package: EchoConfigPackage) -> String {
        let defaults = UserDefaults.standard
        for (key, encoded) in package.settings {
            if encoded.hasPrefix("s:") {
                defaults.set(String(encoded.dropFirst(2)), forKey: key)
            } else if encoded.hasPrefix("b:") {
                defaults.set(encoded.dropFirst(2) == "1", forKey: key)
            } else if encoded.hasPrefix("i:"), let v = Int(encoded.dropFirst(2)) {
                defaults.set(v, forKey: key)
            } else if encoded.hasPrefix("d:"), let v = Double(encoded.dropFirst(2)) {
                defaults.set(v, forKey: key)
            }
        }
        var credCount = 0
        if package.includesCredentials, let creds = package.credentials {
            for (account, value) in creds where !value.isEmpty {
                KeychainStore.save(value, account: account)
                credCount += 1
            }
        }
        if credCount > 0 {
            return "已恢复 \(package.settings.count) 项设置与 \(credCount) 项凭据，部分外观或启动项重启后完全生效。"
        }
        return "已恢复 \(package.settings.count) 项设置（不含凭据），部分外观或启动项重启后完全生效。"
    }
}
