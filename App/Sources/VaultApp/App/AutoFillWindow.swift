#if os(Android)
import ComponentKit
import SwiftUI
import VaultExtensions
import VaultKit

/// The window Android's autofill service opens over the app or browser that asks (Autofill.kt): the logins that fit,
/// as the AutoFill extension shows them on Apple's platforms; or a login just typed there, to keep. It reads the same
/// Personal vault the extension does.
struct AutoFillWindow: View {
  static let id = "autofill"

  private struct Typed {
    var website: String?
    var app: String
    var username: String
    var password: String
  }

  @State private var model = AutoFillModel()
  @State private var typed: Typed?

  var body: some View {
    Group {
      if let typed {
        SaveLoginSheet(website: typed.website, app: typed.app, username: typed.username, isKnown: known(typed) != nil, save: save)
      } else {
        AutoFillPicker(model: model)
      }
    }
    .onAppear(perform: start)
  }

  private func start() {
    model.cancel = VaultAutoFill.finish
    // Asks for the fingerprint or screen lock unless Vault was unlocked less than five minutes ago.
    model.complete = { login in
      Task {
        guard await VaultAppLock.unlock(reason: String(localized: "fill the password for \(login.displayName)")) else { return }
        guard let password = login.password else { return VaultAutoFill.finish() }
        VaultAutoFill.fill(username: login.username, password: password)
      }
    }
    model.completeCode = { code in
      Task {
        guard await VaultAppLock.unlock(reason: String(localized: "fill a one-time code")) else { return }
        VaultAutoFill.fill(code: code)
      }
    }
    switch VaultAutoFill.request() {
    case .fill(let website, let app): load(website, app, wantsCode: false)
    case .code(let website, let app): load(website, app, wantsCode: true)
    case .save(let website, let app, let username, let password):
      let typed = Typed(website: website, app: app, username: username, password: password)
      if let known = known(typed), known.password == password { return VaultAutoFill.finish() }
      self.typed = typed
    case nil: VaultAutoFill.finish()
    }
  }

  private func load(_ website: String?, _ app: String, wantsCode: Bool) {
    model.app = app
    model.load(identifiers: [website].compactMap { $0 }, wantsCode: wantsCode)
  }

  /// The login it is already: the same username at the site, or in the app by its name
  private func known(_ typed: Typed) -> VaultLogin? {
    let logins = AutoFillModel.logins().filter { $0.username.lowercased() == typed.username.lowercased() }
    guard let website = typed.website else { return logins.first { $0.domain == nil && $0.title == typed.app } }
    return VaultAutoFill.logins(for: [website], in: logins).first
  }

  private func save() throws {
    guard let typed, let store = VaultStore.shared else { return VaultAutoFill.finish() }
    let login = known(typed) ?? VaultLogin(title: typed.website == nil ? typed.app : "", website: typed.website ?? "", username: typed.username)
    try store.save(login)
    try store.setPassword(typed.password, forLogin: login.id)
    VaultAutoFill.finish()
  }
}

/// A login the user typed elsewhere, to keep: the site (or app) and the username, and Save.
private struct SaveLoginSheet: View {
  let website: String?
  let app: String
  let username: String
  /// Vault has the login, with another password.
  let isKnown: Bool
  let save: () throws -> Void
  @State private var error: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Tile(systemImage: "key.horizontal", size: 34)
        VStack(alignment: .leading, spacing: 1) {
          Text(isKnown ? "Change the Password" : "Save a Login").kitFont(.title3)
          Text(isKnown ? "of the login Vault has for it" : "in Vault, encrypted on this device").kitFont(.caption)
        }
        Spacer()
      }
      .padding(.horizontal, 16)
      .padding(.top, 14)
      .padding(.bottom, 8)
      KitSection("Login", systemImage: "key.horizontal") {
        if let website { InspectorRow("Website", value: website, copyable: false) }
        InspectorRow("App", value: app, copyable: false)
        InspectorRow("Username", value: username, copyable: false)
      }
      .padding(.horizontal, KitMetrics.gutter)
      if let error { Text(error).kitFont(.caption).foregroundStyle(Hue.red.text).padding(KitMetrics.gutter) }
      Spacer()
      HStack(spacing: 10) {
        Spacer()
        Button("Cancel") { VaultAutoFill.finish() }.buttonStyle(.kit).keyboardShortcut(.cancelAction)
        Button("Save") {
          do { try save() } catch { self.error = error.localizedDescription }
        }
        .buttonStyle(.kitPrimary).keyboardShortcut(.defaultAction)
      }
      .padding(8)
      .kitSurface(.card)
      .padding(KitMetrics.gutter)
    }
    .background { Rectangle().fill(.kitPanel).ignoresSafeArea() }
  }
}
#endif
