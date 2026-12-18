import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

extension LocalAIAuthService {
    // MARK: - ASWebAuthenticationSession Runners

    private final class CustomSchemeWebAuthGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?
        private var session: ASWebAuthenticationSession?
        private var pendingResult: Result<URL, Error>?
        private var isFinished = false

        func attach(continuation: CheckedContinuation<URL, Error>, session: ASWebAuthenticationSession) -> Bool {
            lock.lock()
            if isFinished {
                let result = pendingResult ?? .failure(LocalOAuthError.cancelled)
                pendingResult = nil
                lock.unlock()
                continuation.resume(with: result)
                return false
            }
            if Task.isCancelled {
                isFinished = true
                lock.unlock()
                continuation.resume(throwing: LocalOAuthError.cancelled)
                return false
            }
            self.continuation = continuation
            self.session = session
            lock.unlock()
            return true
        }

        func resume(returning value: URL) {
            finish(.success(value), cancelSession: false)
        }

        func resume(throwing error: Error) {
            finish(.failure(error), cancelSession: false)
        }

        func cancel() {
            finish(.failure(LocalOAuthError.cancelled), cancelSession: true)
        }

        private struct UncheckedSendableSessionBox: @unchecked Sendable {
            let session: ASWebAuthenticationSession
        }

        private func finish(_ result: Result<URL, Error>, cancelSession: Bool) {
            lock.lock()
            guard !isFinished else {
                lock.unlock()
                return
            }
            isFinished = true
            let cont = continuation
            continuation = nil
            let activeSession = session
            session = nil
            if cont == nil {
                pendingResult = result
            }
            lock.unlock()

            if cancelSession, let activeSession {
                let sessionBox = UncheckedSendableSessionBox(session: activeSession)
                if Thread.isMainThread {
                    sessionBox.session.cancel()
                } else {
                    DispatchQueue.main.async {
                        sessionBox.session.cancel()
                    }
                }
            }
            cont?.resume(with: result)
        }
    }

    func runCustomSchemeWebAuth(
        authorizeURL: URL,
        callbackScheme: String,
        ephemeral: Bool
    ) async throws -> URL {
        let gate = CustomSchemeWebAuthGate()
        defer {
            activeWebSession = nil
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let session = ASWebAuthenticationSession(
                    url: authorizeURL,
                    callbackURLScheme: callbackScheme
                ) { callbackURL, error in
                    if let callbackURL {
                        gate.resume(returning: callbackURL)
                        return
                    }
                    if let authError = error as? ASWebAuthenticationSessionError,
                       authError.code == .canceledLogin {
                        gate.resume(throwing: LocalOAuthError.cancelled)
                        return
                    }
                    gate.resume(throwing: error ?? LocalOAuthError.invalidCallbackURL)
                }
                session.presentationContextProvider = anchor
                session.prefersEphemeralWebBrowserSession = ephemeral
                guard gate.attach(continuation: continuation, session: session) else {
                    return
                }
                activeWebSession = session
                if !session.start() {
                    activeWebSession = nil
                    gate.resume(throwing: LocalOAuthError.tokenExchangeFailed("Không thể mở cửa sổ đăng nhập hệ thống (ASWebAuthenticationSession)."))
                }
            }
        } onCancel: {
            gate.cancel()
        }
    }

    func runLoopbackWebAuth(
        authorizeURL: URL,
        server: LoopbackOAuthServer,
        ephemeral: Bool
    ) async throws -> URL {
        let session = ASWebAuthenticationSession(
            url: authorizeURL,
            callbackURLScheme: LocalOAuthEndpoints.customURLScheme
        ) { [weak server] _, error in
            if let authError = error as? ASWebAuthenticationSessionError,
               authError.code == .canceledLogin {
                server?.cancel(with: LocalOAuthError.cancelled)
            } else if let error {
                server?.cancel(with: error)
            }
        }
        session.presentationContextProvider = anchor
        session.prefersEphemeralWebBrowserSession = ephemeral
        activeWebSession = session
        guard session.start() else {
            activeWebSession = nil
            server.stop()
            throw LocalOAuthError.tokenExchangeFailed("Không thể mở cửa sổ đăng nhập hệ thống (ASWebAuthenticationSession).")
        }
        defer {
            session.cancel()
            activeWebSession = nil
        }
        return try await server.waitForCallback(timeoutSeconds: 180)
    }

    func formEncodedBody(_ pairs: [(String, String)]) -> Data? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let joined = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return joined.data(using: .utf8)
    }
}
