import AuthenticationServices
import CryptoKit
import Foundation
import Security
import SwiftUI

@MainActor
enum NativeSignIn {
    typealias SystemPasskey = (ASAuthorizationRequest) async throws -> ASAuthorizationResult

    private struct Start: Encodable {
        let state: String
        let codeChallenge: String
        let purpose: String?
        let invitation: String?
        let recovery: String?
    }

    private struct Authorization: Decodable {
        let authorizationPath: String
    }

    private struct Exchange: Encodable {
        let code: String
        let codeVerifier: String
        let state: String
    }

    private struct Session: Decodable {
        let token: String
        let account: NativeAccount
    }

    private struct PasskeyOptions: Decodable {
        let requestId: String
        let challenge: String
        let rpId: String
    }

    private struct PasskeyExchange: Encodable {
        struct Assertion: Encodable {
            struct Response: Encodable {
                let clientDataJSON: String
                let authenticatorData: String
                let signature: String
                let userHandle: String?
            }
            let id: String
            let rawId: String
            let response: Response
            let type = "public-key"
            let clientExtensionResults: [String: String] = [:]
        }
        let requestId: String
        let assertion: Assertion
    }

    static func canUseSystemPasskey(at installation: Installation) -> Bool {
        guard installation.origin.scheme == "https", installation.origin.port == nil,
              let host = installation.origin.host()?.lowercased(),
              let configured = Bundle.main.object(forInfoDictionaryKey: "WavecaseWebCredentialDomains") as? String
        else { return false }
        return configured.lowercased().split { $0 == "," || $0.isWhitespace }.contains(Substring(host))
    }

    static func authenticate(client: NativeClient, using systemPasskey: SystemPasskey) async throws -> (token: String, account: NativeAccount) {
        let options: PasskeyOptions = try await client.postJSON("auth/passkey-options", body: [String: String]())
        guard options.rpId == client.installation.origin.host()?.lowercased(),
              isSecret(options.requestId), isSecret(options.challenge),
              let challenge = Data(base64Encoded: options.challenge.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/") + "=")
        else { throw ConnectionError.invalidResponse }

        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: options.rpId)
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        request.userVerificationPreference = .required
        guard case let .passkeyAssertion(credential) = try await systemPasskey(request),
              let authenticatorData = credential.rawAuthenticatorData,
              let signature = credential.signature
        else { throw ConnectionError.invalidResponse }

        let id = base64URL(credential.credentialID)
        let userHandle: Data? = credential.userID
        let body = PasskeyExchange(requestId: options.requestId, assertion: .init(
            id: id, rawId: id,
            response: .init(
                clientDataJSON: base64URL(credential.rawClientDataJSON),
                authenticatorData: base64URL(authenticatorData),
                signature: base64URL(signature),
                userHandle: userHandle.flatMap { $0.isEmpty ? nil : base64URL($0) }
            )
        ))
        let session: Session = try await client.postJSON("auth/passkey-verify", body: body)
        guard isSecret(session.token) else { throw ConnectionError.invalidResponse }
        return (session.token, session.account)
    }

    static func authenticate(
        client: NativeClient,
        purpose: String? = nil,
        invitation: String? = nil,
        recovery: String? = nil,
        using browser: (URL) async throws -> URL
    ) async throws -> (token: String, account: NativeAccount) {
        let verifier = try randomSecret()
        let state = try randomSecret()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let authorization: Authorization = try await client.postJSON(
            "auth/start",
            body: Start(
                state: state,
                codeChallenge: challenge,
                purpose: purpose,
                invitation: invitation,
                recovery: recovery
            )
        )

        let prefix = "/native-auth/"
        guard authorization.authorizationPath.hasPrefix(prefix),
              isSecret(String(authorization.authorizationPath.dropFirst(prefix.count))),
              let authorizationURL = URL(
                string: authorization.authorizationPath,
                relativeTo: client.installation.origin
              )?.absoluteURL,
              client.installation.matches(authorizationURL)
        else { throw ConnectionError.invalidResponse }

        let callback = try await browser(authorizationURL)
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme == "wavecase", parts.host == "auth",
              parts.percentEncodedPath == "/callback",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
              let query = parts.queryItems, query.count == 2,
              query.first(where: { $0.name == "state" })?.value == state,
              let code = query.first(where: { $0.name == "code" })?.value,
              isSecret(code)
        else { throw ConnectionError.invalidCallback }

        let session: Session = try await client.postJSON(
            "auth/exchange", body: Exchange(code: code, codeVerifier: verifier, state: state)
        )
        guard isSecret(session.token) else { throw ConnectionError.invalidResponse }
        return (session.token, session.account)
    }

    private static func randomSecret() throws -> String {
        var bytes = Data(count: 32)
        let result = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard result == errSecSuccess else { throw ConnectionError.sessionStorage }
        return base64URL(bytes)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func isSecret(_ value: String) -> Bool {
        value.utf8.count == 43 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
