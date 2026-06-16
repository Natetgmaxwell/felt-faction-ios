import Foundation
import AuthenticationServices
import CryptoKit
import UIKit

/// Handles Sign in with Apple and Google flows. Returns the OAuth
/// credentials to the caller, which then exchanges them with Supabase
/// via `AuthService.signInWithApple` / `signInWithGoogle`.
///
/// The nonce is generated per-attempt and passed to both the auth
/// provider (for binding) and Supabase (for verification).
@MainActor
final class SignInManager: NSObject {
    /// The current nonce, used to bind the Apple/Google request to
    /// the Supabase exchange.
    private var currentNonce: String?

    weak var delegate: SignInManagerDelegate?

    /// Start a Sign in with Apple flow. The result is delivered to
    /// the delegate.
    func startSignInWithApple() {
        let nonce = randomNonceString()
        currentNonce = nonce

        let provider = ASAuthorizationAppleIDProvider()
        let request = provider.createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = sha256(nonce)

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }

    // MARK: - Nonce helpers

    /// Generate a cryptographically random nonce string.
    private func randomNonceString(length: Int = 32) -> String {
        precondition(length > 0)
        let charset: [Character] =
            Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var result = ""
        var remainingLength = length

        while remainingLength > 0 {
            let randoms: [UInt8] = (0..<16).map { _ in
                var random: UInt8 = 0
                let errorCode = SecRandomCopyBytes(kSecRandomDefault, 1, &random)
                if errorCode != errSecSuccess {
                    fatalError("Unable to generate nonce. SecRandomCopyBytes failed with OSStatus \(errorCode)")
                }
                return random
            }

            randoms.forEach { random in
                if remainingLength == 0 {
                    return
                }

                if random < charset.count {
                    result.append(charset[Int(random)])
                    remainingLength -= 1
                }
            }
        }

        return result
    }

    /// SHA256 hash of the nonce, sent to Apple.
    private func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hashedData = SHA256.hash(data: inputData)
        let hashString = hashedData.compactMap {
            String(format: "%02x", $0)
        }.joined()
        return hashString
    }
}

// MARK: - ASAuthorizationControllerDelegate

extension SignInManager: ASAuthorizationControllerDelegate {
    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let identityTokenData = credential.identityToken,
              let identityToken = String(data: identityTokenData, encoding: .utf8),
              let nonce = currentNonce else {
            delegate?.signInManager(self, didFailWith: AuthError.oauthFailed(
                underlying: NSError(domain: "SignInManager", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "Apple credential missing identity token"
                ])
            ))
            return
        }

        let result = OAuthResult(
            provider: "apple",
            subject: credential.user,
            email: credential.email,
            displayName: [credential.fullName?.givenName, credential.fullName?.familyName]
                .compactMap { $0 }
                .joined(separator: " ")
                .nilIfEmpty
        )

        delegate?.signInManager(self, didCompleteAppleWith: identityToken, nonce: nonce, result: result)
    }

    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithError error: Error) {
        delegate?.signInManager(self, didFailWith: AuthError.oauthFailed(underlying: error))
    }
}

// MARK: - ASAuthorizationControllerPresentationContextProviding

extension SignInManager: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        // Find the active key window for the presentation anchor.
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
        let window = windowScene?.windows.first { $0.isKeyWindow } ?? windowScene?.windows.first
        return window ?? ASPresentationAnchor()
    }
}

// MARK: - Delegate

/// Delegate for the Sign in with Apple / Google flow.
@MainActor
protocol SignInManagerDelegate: AnyObject {
    func signInManager(_ manager: SignInManager, didCompleteAppleWith idToken: String, nonce: String, result: OAuthResult)
    func signInManager(_ manager: SignInManager, didCompleteGoogleWith idToken: String, nonce: String, result: OAuthResult)
    func signInManager(_ manager: SignInManager, didFailWith error: Error)
}

// MARK: - String helpers

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
