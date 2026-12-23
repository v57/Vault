import Foundation

#if canImport(AuthenticationServices) && (os(macOS) || os(iOS))
  import AuthenticationServices
#endif

/// AutoFill: which logins fit a website or app, and the list of them the system keeps so it can offer them in
/// password fields. The matching is plain Swift; publishing the list uses the platform's credential store (Apple:
/// `ASCredentialIdentityStore`, read by Vault's credential provider extension).
public enum VaultAutoFill {
  /// How well a login fits a website: its exact host, a subdomain of its site, the site of a subdomain.
  public enum Match: Int, Comparable, Sendable {
    case parentDomain = 1
    case subdomain = 2
    case exact = 3

    public static func < (a: Match, b: Match) -> Bool { a.rawValue < b.rawValue }
  }

  /// The host a service identifier names: a URL ("https://www.github.com/login"), a bare domain, or nil for an app's
  /// bundle id and anything without a host.
  public static func host(of identifier: String) -> String? {
    let text = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !text.isEmpty else { return nil }
    let url = URL(string: text.contains("://") ? text : "https://" + text)
    guard var host = url?.host, host.contains(".") else { return nil }
    if host.hasPrefix("www.") { host.removeFirst(4) }
    return host
  }

  /// How well a login whose site is `domain` fits `host`: the same host, `host` inside `domain`
  /// (accounts.github.com for github.com), or `domain` inside `host`'s site; nil when they're different sites.
  /// A bare top-level domain never matches (`com` isn't a site).
  public static func match(domain: String, host: String) -> Match? {
    let domain = domain.lowercased()
    let host = host.lowercased()
    if domain == host { return .exact }
    if host.hasSuffix("." + domain), domain.contains(".") { return .subdomain }
    if domain.hasSuffix("." + host), host.contains(".") { return .parentDomain }
    return nil
  }

  /// The logins that fit any of the service identifiers, best first (then by title).
  public static func logins(for identifiers: [String], in logins: [VaultLogin]) -> [VaultLogin] {
    let hosts = identifiers.compactMap(host(of:))
    let scored: [(VaultLogin, Match)] = logins.compactMap { login in
      guard let domain = login.domain else { return nil }
      let best = hosts.compactMap { match(domain: domain, host: $0) }.max()
      return best.map { (login, $0) }
    }
    return scored.sorted {
      $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.displayName.localizedStandardCompare($1.0.displayName) == .orderedAscending
    }.map(\.0)
  }

  /// Whether this platform fills Vault's logins into other apps (the AutoFill extension on macOS and iOS, the autofill
  /// service on Android). Elsewhere a password is copied and pasted, so the screens don't promise filling.
  public static var isSupported: Bool {
    #if canImport(AuthenticationServices) && (os(macOS) || os(iOS)) || os(Android)
      true
    #else
      false
    #endif
  }

  /// Whether payment cards fill too: Android's service hands over logins and one-time codes only.
  public static var fillsCards: Bool {
    #if canImport(AuthenticationServices)
      isSupported
    #else
      false
    #endif
  }

  #if canImport(AuthenticationServices) && (os(macOS) || os(iOS))
    /// Whether the system offers Vault in password fields: the person turned it on in the system's AutoFill settings.
    public static var isEnabled: Bool {
      get async { await ASCredentialIdentityStore.shared.state().isEnabled }
    }

    /// Whether `openSettings()` can take the person to the system's AutoFill settings.
    public static let canOpenSettings = true

    /// Opens the system's AutoFill settings (AutoFill & Passwords), where the person turns Vault on.
    public static func openSettings() async {
      try? await ASSettingsHelper.openCredentialProviderAppSettings()
    }

    /// Replaces what the system offers in password fields with these logins and passkeys (each by its site and
    /// username; the password or private key stays in the keychain until the person picks one). Does nothing
    /// unless Vault is turned on in the system's AutoFill settings.
    public static func publish(_ logins: [VaultLogin], passkeys: [VaultPasskey] = []) async {
      let store = ASCredentialIdentityStore.shared
      guard await store.state().isEnabled else { return }
      var identities: [any ASCredentialIdentity] = logins.compactMap { login in
        guard let domain = login.domain, !login.username.isEmpty else { return nil }
        return ASPasswordCredentialIdentity(
          serviceIdentifier: ASCredentialServiceIdentifier(identifier: domain, type: .domain), user: login.username,
          recordIdentifier: login.id)
      }
      identities += passkeys.map(identity)
      try? await store.replaceCredentialIdentities(identities)
    }

    /// Adds a new passkey to what the system offers, without waiting for the next `publish`.
    public static func publish(_ passkey: VaultPasskey) async {
      let store = ASCredentialIdentityStore.shared
      guard await store.state().isEnabled else { return }
      try? await store.saveCredentialIdentities([identity(passkey)])
    }

    private static func identity(_ passkey: VaultPasskey) -> ASPasskeyCredentialIdentity {
      ASPasskeyCredentialIdentity(
        relyingPartyIdentifier: passkey.relyingParty, userName: passkey.userName, credentialID: passkey.credentialID,
        userHandle: passkey.userHandle, recordIdentifier: passkey.id)
    }
  #else
    /// Elsewhere the platform's own autofill service reads the vault; nothing to publish.
    public static func publish(_ logins: [VaultLogin], passkeys: [VaultPasskey] = []) async {}
    public static func publish(_ passkey: VaultPasskey) async {}
    #if os(Android)
      /// Whether the user picked Vault as the autofill service in the system's settings.
      public static var isEnabled: Bool { get async { AndroidServices.call("autofill.isOn")?[0] == "1" } }
      public static let canOpenSettings = true
      /// The system's question whether Vault may fill in passwords.
      public static func openSettings() async { AndroidServices.call("autofill.settings") }

      /// What the window the autofill service opened is for (Autofill.kt).
      public enum Request: Sendable {
        /// A login, or a one-time code, for a website (nil in an app) that `app` shows
        case fill(website: String?, app: String), code(website: String?, app: String)
        /// A login the user typed there and chose to keep
        case save(website: String?, app: String, username: String, password: String)
      }

      /// The request, once: what was typed isn't kept after.
      public static func request() -> Request? {
        guard let answer = AndroidServices.call("autofill.request") else { return nil }
        let website = answer[1].isEmpty ? nil : answer[1]
        return switch answer[0] {
        case "save": .save(website: website, app: answer[2], username: answer[3], password: answer[4])
        case "code": .code(website: website, app: answer[2])
        default: .fill(website: website, app: answer[2])
        }
      }

      /// Hands what the user picked to the app that asked, and closes the window.
      public static func fill(username: String, password: String) { AndroidServices.call("autofill.fill", [username, password]) }
      public static func fill(code: String) { AndroidServices.call("autofill.code", [code]) }
      public static func finish() { AndroidServices.call("autofill.finish") }
    #else
      public static var isEnabled: Bool { get async { false } }
      public static let canOpenSettings = false
      public static func openSettings() async {}
    #endif
  #endif
}
