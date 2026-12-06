import CryptoKit
import Flutter
import Foundation
import LocalAuthentication
import Security

enum DeviceIdentity {
  private static let service = "symply_budget.device_identity"
  private static let queue = DispatchQueue(label: service)
  private static let emailLocale = Locale(identifier: "en_US_POSIX")

  static func handle(_ call: FlutterMethodCall, deviceModel: String, result: @escaping FlutterResult) {
    // All keychain/crypto work is serialized; Flutter replies always use the main queue.
    let reply: FlutterResult = { value in DispatchQueue.main.async { result(value) } }
    switch call.method {
    case "isSupported":
      queue.async { reply(SecureEnclave.isAvailable) }
    case "verify":
      let arguments = call.arguments as? [String: String]
      queue.async {
        do {
          guard let arguments, arguments.count == 3,
            let encodedPublic = arguments["publicKey"],
            let der = decode(encodedPublic, maxBytes: 91), isP256SPKI(der),
            let publicKey = try? P256.Signing.PublicKey(derRepresentation: der),
            let encodedMessage = arguments["message"],
            let message = decode(encodedMessage, maxBytes: 128 * 1024),
            let encodedSignature = arguments["signature"],
            let raw = decode(encodedSignature, maxBytes: 64), raw.count == 64
          else { throw Failure.invalidRequest }
          // Public-only verification does not require Secure Enclave or stored keys.
          guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw)
          else { reply(false); return }
          reply(publicKey.isValidSignature(signature, for: message))
        } catch let failure as Failure {
          reply(failure.channelError)
        } catch {
          reply(Failure.storage.channelError)
        }
      }
    case "deleteAll":
      // Local wipe (lib/data/local_wipe.dart): every account's keys on this device.
      queue.async {
        var removed = 0
        let query: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrSynchronizable as String: false,
          kSecMatchLimit as String: kSecMatchLimitAll,
          kSecReturnAttributes as String: true,
        ]
        var items: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess {
          removed = (items as? [[String: Any]])?.count ?? 0
        }
        let delete: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service,
          kSecAttrSynchronizable as String: false,
        ]
        switch SecItemDelete(delete as CFDictionary) {
        case errSecSuccess, errSecItemNotFound: reply(removed)
        default: reply(Failure.storage.channelError)
        }
      }
    case "loadOrCreate", "sign", "agree":
      let arguments = call.arguments as? [String: String]
      queue.async {
        do {
          guard SecureEnclave.isAvailable else { throw Failure.unsupported }
          guard let arguments, arguments.count == (call.method == "loadOrCreate" ? 2 : 3),
            let backend = arguments["backend"], let email = arguments["email"],
            isScopeComponent(backend), isScopeComponent(email)
          else { throw Failure.invalidRequest }
          switch call.method {
          case "sign":
            guard let encoded = arguments["message"],
              let message = decode(encoded, maxBytes: 128 * 1024)
            else { throw Failure.invalidRequest }
            let keys = try existing(backend: backend, email: email)
            // Data overload hashes exactly once. Do not pass a precomputed digest.
            reply(base64URL(try keys.signing.signature(for: message).rawRepresentation))
          case "agree":
            guard let encoded = arguments["peerPublicKey"],
              let der = decode(encoded, maxBytes: 91), isP256SPKI(der),
              let peer = try? P256.KeyAgreement.PublicKey(derRepresentation: der)
            else { throw Failure.invalidRequest }
            let keys = try existing(backend: backend, email: email)
            let secret = try keys.agreement.sharedSecretFromKeyAgreement(with: peer)
            let bytes = secret.withUnsafeBytes { Data($0) }
            guard bytes.count == 32 else { throw Failure.storage }
            reply(base64URL(bytes))
          default:
            let keys = try loadOrCreate(backend: backend, email: email)
            let model = deviceModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = model.isEmpty ? "iOS device" : String(model.unicodeScalars.prefix(60))
            reply([
              "name": name,
              "agreementPublicKey": base64URL(keys.agreement),
              "signingPublicKey": base64URL(keys.signing),
            ])
          }
        } catch let failure as Failure {
          reply(failure.channelError)
        } catch {
          reply(Failure.storage.channelError)
        }
      }
    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  private static let spkiPrefix = Data([
    0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48,
    0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a, 0x86, 0x48,
    0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04,
  ])

  private static func isP256SPKI(_ der: Data) -> Bool {
    der.count == 91 && der.starts(with: spkiPrefix)
  }

  private static func decode(_ encoded: String, maxBytes: Int) -> Data? {
    guard encoded.utf8.count <= (maxBytes * 8 + 5) / 6,
      encoded.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
        (48...57).contains($0) || $0 == 45 || $0 == 95 })
    else { return nil }
    var standard = encoded.replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
    guard let data = Data(base64Encoded: standard), data.count <= maxBytes,
      base64URL(data) == encoded else { return nil }
    return data
  }

  private static func isScopeComponent(_ value: String) -> Bool {
    !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !value.utf8.contains(0)
  }

  private static func loadOrCreate(backend: String, email: String) throws -> PublicKeys {
    let query = scopeQuery(backend: backend, email: email)
    let context = LAContext()
    context.interactionNotAllowed = true
    if let stored = try load(matching: query, context: context) {
      return try stored.publicKeys
    }

    guard let accessControl = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil
    ) else { throw Failure.storage }
    let agreement = try SecureEnclave.P256.KeyAgreement.PrivateKey(
      compactRepresentable: false, accessControl: accessControl, authenticationContext: context
    )
    let signing = try SecureEnclave.P256.Signing.PrivateKey(
      compactRepresentable: false, accessControl: accessControl, authenticationContext: context
    )
    let keys = try PublicKeys(
      agreement: agreement.publicKey.derRepresentation, signing: signing.publicKey.derRepresentation
    )
    let record = Record(
      version: Record.currentVersion,
      agreement: agreement.dataRepresentation,
      signing: signing.dataRepresentation
    )

    var item = query
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    item[kSecValueData as String] = try PropertyListEncoder().encode(record)
    // One add commits both opaque representations. Only the committed pair can be returned.
    switch SecItemAdd(item as CFDictionary, nil) {
    case errSecSuccess:
      return keys
    case errSecDuplicateItem:
      guard let winner = try load(matching: query, context: context) else { throw Failure.storage }
      return try winner.publicKeys
    default:
      throw Failure.storage
    }
  }

  private static func scopeQuery(backend: String, email: String) -> [String: Any] {
    // Match Android's SHA-256 scope over the exact backend, a NUL, and lowercased email.
    var scope = Data(backend.utf8)
    scope.append(0)
    scope.append(contentsOf: email.lowercased(with: emailLocale).utf8)
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: base64URL(Data(SHA256.hash(data: scope))),
      kSecAttrSynchronizable as String: false,
    ]
  }

  private static func existing(backend: String, email: String) throws -> PrivateKeys {
    let context = LAContext()
    context.interactionNotAllowed = true
    guard let keys = try load(matching: scopeQuery(backend: backend, email: email), context: context)
    else { throw Failure.identityIncomplete }
    return keys
  }

  private static func load(matching query: [String: Any], context: LAContext) throws -> PrivateKeys? {
    var lookup = query
    lookup[kSecUseAuthenticationContext as String] = context
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    lookup[kSecReturnData as String] = true
    var item: CFTypeRef?
    switch SecItemCopyMatching(lookup as CFDictionary, &item) {
    case errSecItemNotFound:
      return nil
    case errSecSuccess:
      break
    case errSecDecode:
      throw Failure.identityIncomplete
    default:
      throw Failure.storage
    }

    guard let data = item as? Data,
      let record = try? PropertyListDecoder().decode(Record.self, from: data),
      record.version == Record.currentVersion,
      !record.agreement.isEmpty, !record.signing.isEmpty,
      let agreement = try? SecureEnclave.P256.KeyAgreement.PrivateKey(
        dataRepresentation: record.agreement, authenticationContext: context
      ),
      let signing = try? SecureEnclave.P256.Signing.PrivateKey(
        dataRepresentation: record.signing, authenticationContext: context
      )
    else { throw Failure.identityIncomplete }
    let keys = PrivateKeys(agreement: agreement, signing: signing)
    _ = try keys.publicKeys
    return keys
  }

  private static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private struct Record: Codable {
    static let currentVersion = 1
    let version: Int
    let agreement: Data
    let signing: Data
  }

  private struct PrivateKeys {
    let agreement: SecureEnclave.P256.KeyAgreement.PrivateKey
    let signing: SecureEnclave.P256.Signing.PrivateKey
    var publicKeys: PublicKeys {
      get throws {
        try PublicKeys(agreement: agreement.publicKey.derRepresentation,
                       signing: signing.publicKey.derRepresentation)
      }
    }
  }

  private struct PublicKeys {
    let agreement: Data
    let signing: Data

    init(agreement: Data, signing: Data) throws {
      // CryptoKit exports P-256 SPKI DER with an uncompressed point.
      guard isP256SPKI(agreement), isP256SPKI(signing), agreement != signing else {
        throw Failure.identityIncomplete
      }
      self.agreement = agreement
      self.signing = signing
    }
  }

  private enum Failure: String, Error {
    case unsupported
    case invalidRequest = "invalid_request"
    case identityIncomplete = "identity_incomplete"
    case storage

    var channelError: FlutterError {
      let message: String
      switch self {
      case .unsupported: message = "Device identity requires Secure Enclave."
      case .invalidRequest: message = "Device identity request is invalid."
      case .identityIncomplete: message = "Device identity keys are incomplete."
      case .storage: message = "Device identity storage is unavailable."
      }
      return FlutterError(code: rawValue, message: message, details: nil)
    }
  }
}
