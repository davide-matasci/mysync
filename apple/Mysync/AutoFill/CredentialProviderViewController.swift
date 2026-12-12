import AuthenticationServices
import MysyncCore
import SwiftUI
import UIKit

/// Fills in the vault's passwords in Safari and in other apps. iOS starts
/// this extension when the user picks myvault over the keyboard of a
/// sign-in form, or taps a login it suggests there; it never runs in the app.
///
/// It reads the logins the way the app does: the encrypted records from the
/// folder both share, opened with the key from the Keychain, on this device
/// and nowhere else. And it asks first, every time, as the app's lock does:
/// nothing is read before Face ID, Touch ID or the device's passcode has
/// said who is holding the phone. That is why a suggestion is never filled
/// in "without user interaction": iOS is told to show the extension, which
/// asks.
///
/// It signs in with the vault's passkeys the same way (iOS 17), and keeps
/// the passkey a site makes when the user picks myvault to save it in. That
/// passkey is the one thing written here; anything else is changed in myvault.
final class CredentialProviderViewController: ASCredentialProviderViewController {
    private let model = AutoFillModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let screen = UIHostingController(rootView: AutoFillView(model: model))
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
        screen.didMove(toParent: self)
    }

    // ------------------------------------------------------------ what iOS asks

    /// "Passwords…" over the keyboard: every login, those of this site first.
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        ask(.passwords(sites: serviceIdentifiers.map(siteOf)))
    }

    /// The same on a site that takes a passkey: its passkeys first, then the logins.
    @available(iOS 17.0, *)
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier], requestParameters: ASPasskeyCredentialRequestParameters) {
        ask(.passkeys(
            sites: serviceIdentifiers.map(siteOf), site: requestParameters.relyingPartyIdentifier,
            hash: requestParameters.clientDataHash, allowed: requestParameters.allowedCredentials
        ))
    }

    /// A site offers to make a passkey, and the user chose myvault to keep it.
    @available(iOS 17.0, *)
    override func prepareInterface(forPasskeyRegistration registrationRequest: any ASCredentialRequest) {
        guard let request = registrationRequest as? ASPasskeyCredentialRequest,
              let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity,
              // The kind of key the core makes (ES256) is the one every site takes.
              request.supportedAlgorithms.isEmpty || request.supportedAlgorithms.contains(.ES256)
        else {
            cancel(ASExtensionError.failed.rawValue)
            return
        }
        ask(.newPasskey(site: identity.relyingPartyIdentifier, user: identity.userName, handle: identity.userHandle, hash: request.clientDataHash))
    }

    /// The same for a field that wants a one-time code.
    @available(iOS 18.0, *)
    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        ask(.codes(sites: serviceIdentifiers.map(siteOf)))
    }

    /// A suggestion was tapped. Never without asking who is there.
    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        cancel(ASExtensionError.userInteractionRequired.rawValue)
    }

    @available(iOS 17.0, *)
    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        cancel(ASExtensionError.userInteractionRequired.rawValue)
    }

    /// And so iOS shows the extension for that suggestion: it asks, and fills in.
    override func prepareInterfaceToProvideCredential(for credentialIdentity: ASPasswordCredentialIdentity) {
        guard let id = credentialIdentity.recordIdentifier else {
            cancel(ASExtensionError.credentialIdentityNotFound.rawValue)
            return
        }
        ask(.password(id: id))
    }

    @available(iOS 17.0, *)
    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        guard let id = credentialRequest.credentialIdentity.recordIdentifier else {
            cancel(ASExtensionError.credentialIdentityNotFound.rawValue)
            return
        }
        if credentialRequest.type == .password {
            ask(.password(id: id))
        } else if #available(iOS 18.0, *), credentialRequest.type == .oneTimeCode {
            ask(.code(id: id))
        } else if credentialRequest.type == .passkeyAssertion, let request = credentialRequest as? ASPasskeyCredentialRequest {
            ask(.passkey(id: id, hash: request.clientDataHash))
        } else {
            cancel(ASExtensionError.failed.rawValue)
        }
    }

    /// myvault was just turned on under AutoFill & Passwords in Settings.
    override func prepareInterfaceForExtensionConfiguration() {
        ask(.setup)
    }

    // -------------------------------------------------------------- the answer

    private func ask(_ asked: Asked) {
        model.answer = { [weak self] in self?.answer($0) }
        model.asked = asked
    }

    private func answer(_ answer: Answer) {
        switch answer {
        case .setUp:
            extensionContext.completeExtensionConfigurationRequest()
        case .cancelled:
            cancel(ASExtensionError.userCanceled.rawValue)
        case .notFound:
            cancel(ASExtensionError.credentialIdentityNotFound.rawValue)
        case let .password(login):
            // What the login signs in with: its username, without one its email, without that its phone.
            let credential = ASPasswordCredential(user: login.account, password: login.password)
            extensionContext.completeRequest(withSelectedCredential: credential, completionHandler: nil)
        case let .code(login):
            // The code of this moment, worked out by the core as in the app.
            guard #available(iOS 18.0, *), let code = totpCode(key: login.totp, now: now()) else {
                cancel(ASExtensionError.failed.rawValue)
                return
            }
            extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code.code), completionHandler: nil)
        case let .signed(signed, hash):
            guard #available(iOS 17.0, *) else {
                cancel(ASExtensionError.failed.rawValue)
                return
            }
            let credential = ASPasskeyAssertionCredential(
                userHandle: signed.userHandle, relyingParty: signed.rpId, signature: signed.signature,
                clientDataHash: hash, authenticatorData: signed.authenticatorData, credentialID: signed.credentialId
            )
            extensionContext.completeAssertionRequest(using: credential, completionHandler: nil)
        case let .made(made, site, user, handle, hash):
            guard #available(iOS 17.0, *) else {
                cancel(ASExtensionError.failed.rawValue)
                return
            }
            // iOS may suggest it from now on; myvault hands over the whole
            // list again when it is next opened.
            let identity = ASPasskeyCredentialIdentity(relyingPartyIdentifier: site, userName: user, credentialID: made.credentialId, userHandle: handle, recordIdentifier: made.id)
            let identities: [any ASCredentialIdentity] = [identity]
            ASCredentialIdentityStore.shared.saveCredentialIdentities(identities) { _, _ in }
            let credential = ASPasskeyRegistrationCredential(
                relyingParty: site, clientDataHash: hash, credentialID: made.credentialId, attestationObject: made.attestationObject
            )
            extensionContext.completeRegistrationRequest(using: credential, completionHandler: nil)
        }
    }

    private func cancel(_ code: Int) {
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: code))
    }
}

/// The site iOS asks for, as the vault names sites: no scheme, no path, no
/// `www.`, small letters.
private func siteOf(_ service: ASCredentialServiceIdentifier) -> String {
    var site = service.identifier
    if service.type == .URL, let host = URL(string: site)?.host { site = host }
    site = site.lowercased()
    return site.hasPrefix("www.") ? String(site.dropFirst(4)) : site
}
