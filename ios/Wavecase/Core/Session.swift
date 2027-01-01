import AuthenticationServices
import Foundation
import Security
import SwiftUI

enum SessionKeychain {
    private static let service = "Wavecase native sessions"

    private static func query(_ installation: Installation) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: installation.id,
         kSecAttrSynchronizable as String: false]
    }

    static func token(for installation: Installation) throws -> String? {
        var request = query(installation)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { throw ConnectionError.sessionStorage }
        return value
    }

    static func store(_ token: String, for installation: Installation) throws {
        let request = query(installation)
        let data = Data(token.utf8)
        let status = SecItemUpdate(request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw ConnectionError.sessionStorage }
        var item = request
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ConnectionError.sessionStorage }
    }

    static func remove(for installation: Installation) throws {
        let status = SecItemDelete(query(installation) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ConnectionError.sessionStorage }
    }
}

@MainActor @Observable
final class AppSession {
    private(set) var installation: Installation?
    private(set) var capabilities: NativeDiscovery?
    private(set) var client: NativeClient?
    private(set) var account: NativeAccount?
    var issue: String?
    var busy = false
    private var restored = false

    @ObservationIgnored private let defaults: UserDefaults = .standard
    @ObservationIgnored private var currentTokenIsStored = false
    private let installationKey = "activeInstallation"

    var canUseSystemPasskey: Bool {
        guard let installation, capabilities?.capabilities.contains("passkey-native") == true else { return false }
        return NativeSignIn.canUseSystemPasskey(at: installation)
    }

    private func authenticatedClient(_ server: Installation, token: String, maxUploadBytes: Int?) -> NativeClient {
        NativeClient(installation: server, token: token, maxUploadBytes: maxUploadBytes) { [weak self] in
            Task { @MainActor [weak self] in
                self?.expireSession(installation: server, token: token)
            }
        }
    }

    private func expireSession(installation: Installation, token: String) {
        guard let current = client, current.installation == installation,
              current.token == token else { return }
        if currentTokenIsStored { try? SessionKeychain.remove(for: installation) }
        currentTokenIsStored = false
        account = nil
        client = NativeClient(installation: installation, maxUploadBytes: current.maxUploadBytes)
        issue = "Your session has ended. Sign in again."
    }

    func restore() async {
        guard !restored else { return }
        restored = true
        guard let address = defaults.string(forKey: installationKey), let server = try? Installation(address: address) else { return }
        installation = server
        await connect(address)
    }

    func connect(_ address: String) async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let server = try Installation(address: address)
            let info = try await NativeClient(installation: server).discover()
            try Task.checkCancellation()
            let anonymous = NativeClient(installation: server, maxUploadBytes: info.maxUploadBytes)
            defaults.set(server.id, forKey: installationKey)
            installation = server
            capabilities = info
            account = nil
            client = anonymous
            currentTokenIsStored = false
            guard let token = try SessionKeychain.token(for: server) else { return }
            let candidate = authenticatedClient(server, token: token, maxUploadBytes: info.maxUploadBytes)
            do {
                let person: NativeAccount = try await candidate.get("me")
                try Task.checkCancellation()
                currentTokenIsStored = true
                client = candidate
                account = person
            } catch let error as ConnectionError where error.sessionExpired {
                try SessionKeychain.remove(for: server)
                issue = "Your session has ended. Sign in again."
            }
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func restoreForSimulatorTest(address: String, token: String) async {
        guard !restored, !busy else { return }
        restored = true
        busy = true
        defer { busy = false }
        do {
            let server = try Installation(address: address)
            guard ["localhost", "127.0.0.1", "::1"].contains(server.origin.host() ?? ""),
                  NativeSignIn.isSecret(token) else { throw ConnectionError.invalidAddress }
            let info = try await NativeClient(installation: server).discover()
            let candidate = authenticatedClient(server, token: token, maxUploadBytes: info.maxUploadBytes)
            let person: NativeAccount = try await candidate.get("me")
            try Task.checkCancellation()
            installation = server
            capabilities = info
            client = candidate
            account = person
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
    #endif

    func signIn(purpose: String? = nil, invitation: String? = nil, recovery: String? = nil,
                systemPasskey: NativeSignIn.SystemPasskey? = nil,
                browser: (URL) async throws -> URL) async {
        guard let current = client, !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            func authenticateInBrowser() async throws -> (token: String, account: NativeAccount) {
                try await NativeSignIn.authenticate(
                    client: current, purpose: purpose, invitation: invitation, recovery: recovery, using: browser
                )
            }
            let result: (token: String, account: NativeAccount)
            if purpose == nil, canUseSystemPasskey, let systemPasskey {
                do {
                    result = try await NativeSignIn.authenticate(client: current, using: systemPasskey)
                } catch let error as ASAuthorizationError where error.code != .canceled {
                    result = try await authenticateInBrowser()
                }
            } else {
                result = try await authenticateInBrowser()
            }

            let authenticated = authenticatedClient(current.installation, token: result.token,
                                                     maxUploadBytes: current.maxUploadBytes)
            do {
                try SessionKeychain.store(result.token, for: current.installation)
            } catch {
                try? await authenticated.signOut()
                throw error
            }
            currentTokenIsStored = true
            client = authenticated
            account = result.account
            if current.token != nil, purpose != "add-passkey", purpose != "recover" {
                try? await current.signOut()
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // The account and pending link stay as they were before the system sheet.
        } catch let error as ASAuthorizationError where error.code == .canceled {
            // The system credential picker can be dismissed without an error alert.
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }

    func signOut(changeServer: Bool = false) async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let previous = client
            if let previous, currentTokenIsStored { try SessionKeychain.remove(for: previous.installation) }
            currentTokenIsStored = false
            account = nil
            if changeServer {
                installation = nil
                client = nil
                capabilities = nil
                defaults.removeObject(forKey: installationKey)
            } else if let installation {
                client = NativeClient(installation: installation, maxUploadBytes: capabilities?.maxUploadBytes)
            }
            if let previous, previous.token != nil {
                do {
                    try await previous.signOut()
                } catch {
                    issue = "Signed out on this device. The server session couldn’t be ended."
                }
            }
        } catch {
            issue = error.localizedDescription
        }
    }

    func revalidate() async {
        guard let client, let token = client.token else { return }
        do {
            let result: NativeAccount = try await client.get("me")
            guard self.client === client else { return }
            account = result
        } catch let error as ConnectionError where error.sessionExpired {
            expireSession(installation: client.installation, token: token)
        } catch {
            // Access remains subject to each server request. A network failure is not a session reset.
        }
    }
}

struct MusicLink: Identifiable {
    enum Destination {
        case demo(String), artist(String), release(String, String), songwriter(String)
        case artistInvitation(String), registration(String?), recovery(String)
    }
    let id = UUID()
    let server: Installation
    let destination: Destination
    let demoVersion: String?

    init?(_ incoming: URL) {
        guard let source = URLComponents(url: incoming, resolvingAgainstBaseURL: false) else { return nil }
        let explicit = source.scheme?.lowercased() == "wavecase"
        let url: URL
        if explicit {
            guard source.host == "open", source.path.isEmpty, source.port == nil,
                  source.user == nil, source.password == nil, source.fragment == nil,
                  let items = source.queryItems, items.count == 1, items.first?.name == "url",
                  let value = items.first?.value, let target = URL(string: value)
            else { return nil }
            url = target
        } else {
            url = incoming
        }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }

        let path = parts.percentEncodedPath
        guard !path.contains("//") else { return nil }
        let segments = path.split(separator: "/")
        let route = segments.compactMap { $0.removingPercentEncoding }
        let query = parts.queryItems ?? []
        guard route.count == segments.count,
              !route.contains(where: { $0 == "." || $0 == ".." || $0.contains("/") || $0.contains("\\") }),
              !query.contains(where: { $0.name == "preview" && $0.value == "1" })
        else { return nil }
        parts.path = ""
        parts.query = nil
        guard let origin = parts.url,
              let installation = try? Installation(address: origin.absoluteString) else { return nil }
        server = installation

        var version: String?
        switch (route.first, route.count) {
        case ("s", 2):
            guard NativeSignIn.isSecret(route[1]) || UUID(uuidString: route[1]) != nil else { return nil }
            let candidates = query.filter { $0.name == "version" }
            if !candidates.isEmpty {
                guard candidates.count == 1, let value = candidates[0].value, UUID(uuidString: value) != nil else { return nil }
                version = value.lowercased()
            }
            destination = .demo(route[1])
        case ("artists", 2):
            guard Self.validSlug(route[1]) else { return nil }
            destination = .artist(route[1])
        case ("artists", 3):
            guard Self.validSlug(route[1]), Self.validSlug(route[2]) else { return nil }
            destination = .release(route[1], route[2])
        case ("songwriter", 2):
            guard route[1].utf8.count <= 256,
                  route[1].range(of: #"^[\p{L}\p{M}\p{N}]+(?:-[\p{L}\p{M}\p{N}]+)*$"#, options: .regularExpression) != nil
            else { return nil }
            destination = .songwriter(route[1])
        case ("artist-invitations", 2):
            guard !explicit, NativeSignIn.isSecret(route[1]) else { return nil }
            destination = .artistInvitation(route[1])
        case (nil, 0):
            let grants = query.filter { $0.name == "invitation" || $0.name == "recovery" }
            guard !explicit, grants.count == 1, let value = grants[0].value, NativeSignIn.isSecret(value) else { return nil }
            destination = grants[0].name == "recovery" ? .recovery(value) : .registration(value)
        default: return nil
        }
        demoVersion = version
    }

    private static func validSlug(_ value: String) -> Bool {
        value.utf8.count <= 100 && value.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#, options: .regularExpression) != nil
    }
}
