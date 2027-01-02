#if os(macOS)
  import ComponentKit
  import CryptoKit
  import SwiftUI
  import VaultKit

  /// What `VaultDevicesPane` shows on the Mac, the same in every app: whether the user's other devices can reach this Mac over SSH (it
  /// publishes itself as a host, so the v57 apps on the user's other devices find its projects and work on them here),
  /// the user's devices (`VaultDevicesSettings`: always listed, to rename or remove, each with a switch for whether it
  /// can sign in while this Mac lets them in), and the other keys in `~/.ssh/authorized_keys` (added by hand or by
  /// another tool), with Add Key… for a pasted one and Remove… for each. Until Remote Login is on, letting devices in
  /// is locked and a folded card says what it would bring; once it's on, it offers to turn password login off.
  ///
  /// ```swift
  /// SettingsPane("Devices", systemImage: "laptopcomputer", hue: .teal, section: "v57") { VaultRemoteSettings() }
  /// ```
  public struct VaultRemoteSettings: View {
    @State private var vaults: Vaults
    private let keys: VaultAuthorizedKeys
    @State private var entries: [VaultAuthorizedKeys.Entry] = []
    @State private var allowed: Set<String> = []
    private let login = ThisMacLogin.shared
    @State private var changingPasswordLogin = false
    @State private var failure: String?
    @State private var addingKey = false
    @State private var removing: VaultAuthorizedKeys.Entry?
    @Environment(\.openURL) private var openURL

    public init(vaults: Vaults = .shared, keys: VaultAuthorizedKeys = .user) {
      _vaults = State(initialValue: vaults)
      self.keys = keys
    }

    /// The devices and this Mac's host live in the Personal vault.
    private var vault: Vault { vaults.personal }

    /// The keys in the file that aren't one of the user's devices'.
    private var otherKeys: [VaultAuthorizedKeys.Entry] {
      let deviceKeys = Set((vault.deviceKeys + vault.appKeys).compactMap { VaultAuthorizedKeys.keyMaterial(of: $0.publicKey) })
      return entries.filter { $0.device == nil && !deviceKeys.contains($0.material) }
    }

    public var body: some View {
      let host = vault.thisDeviceHost
      let loginIsOn = login.isOn ?? false
      FormCard(
        "This Mac",
        footer: loginIsOn ? "Your other devices work on this Mac’s projects over SSH, without a Hub." : nil
      ) {
        if login.isOn == false {
          FormRow(
            "Remote Login is off",
            help: "Turn it on in System Settings › General › Sharing. This page notices.",
            systemImage: "lock", hue: .orange
          ) {
            Button("Open Sharing…") {
              if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") { openURL(url) }
            }
            .buttonStyle(.kit)
          }
        }
        FormRow(
          "Let your devices in",
          help: !loginIsOn && host == nil
            ? String(localized: "Needs Remote Login") : host.map { "\($0.user)@\($0.hostname)" } ?? String(localized: "Off"),
          systemImage: "laptopcomputer", hue: .teal
        ) {
          Toggle(
            "Let your devices in",
            isOn: Binding(
              get: { vault.sharesThisMac },
              set: { isOn in
                if isOn { vault.shareThisMac() } else { vault.stopSharingThisMac(keys: keys) }
                reload()
              })
          )
          .toggleStyle(.kitSwitch).labelsHidden()
          // Locked until sshd answers: turning it on would publish a Mac nobody can sign in to. Turning off stays.
          .disabled(!loginIsOn && host == nil)
        }
      }
      if login.isOn == false {
        FormFold(
          "What your devices can do then", help: "Each one only once you allow it here", systemImage: "info.circle"
        ) {
          // What the v57 apps on the user's other devices (Mac, iPhone, iPad, Windows, Linux) do with this Mac.
          FormRow(
            "Git", help: "Changes, staging, commits and pushes in this Mac’s repositories",
            systemImage: "arrow.triangle.branch", hue: .orange)
          FormRow("Code", help: "Build, Test and Run this Mac’s projects", systemImage: "hammer", hue: .blue)
          FormRow("Shell", help: "A terminal on this Mac, without a password", systemImage: "terminal", hue: .gray)
          FormRow(
            "Database", help: "The databases on this Mac, through an SSH tunnel", systemImage: "cylinder.split.1x2",
            hue: .purple)
          FormRow("Player", help: "Plays the videos on this Mac", systemImage: "play.rectangle", hue: .red)
          FormRow("Get", help: "Starts downloads on this Mac", systemImage: "arrow.down.circle", hue: .green)
        }
      }
      let letsDevicesIn = loginIsOn && host != nil
      VaultDevicesSettings(vaults: vaults, controlTitle: letsDevicesIn ? "Can sign in" : nil) { device in
        if letsDevicesIn, device.id != vault.deviceID {
          Toggle(
            "Can sign in",
            isOn: Binding(
              get: { allowed.contains(device.id) },
              set: { isOn in
                vault.setAllowed(isOn, device: device, keys: keys)
                reload()
              })
          )
          .toggleStyle(.kitSwitch).labelsHidden()
        }
      }
      if letsDevicesIn, !vault.appKeys.isEmpty {
        // Get and Player hold no device key: each signs in with its own, allowed here (security audit M4).
        FormCard(
          "Apps on your devices", footer: "Only to run a command or read files: no terminal, no tunnels."
        ) {
          ForEach(vault.appKeys) { key in
            FormRow("\(key.deviceName)", help: Self.fingerprint(key.publicKey).map { "\($0)" }, systemImage: "app.badge", hue: .gray) {
              Toggle(
                "Can sign in",
                isOn: Binding(
                  get: { allowed.contains(key.id) },
                  set: { isOn in
                    vault.setAllowed(isOn, device: key, keys: keys)
                    reload()
                  })
              )
              .toggleStyle(.kitSwitch).labelsHidden()
            }
          }
        }
        .note("Can sign in")
      }
      if loginIsOn {
        FormCard("Security", footer: "macOS asks for your password to change it.") {
          FormRow(
            "Sign in with a password",
            help: login.takesPasswords
              ? "Anyone who knows your Mac’s password can sign in from the network"
              : "Off, the safest choice",
            systemImage: login.takesPasswords ? "exclamationmark.shield" : "checkmark.shield",
            hue: login.takesPasswords ? .orange : .green
          ) {
            Toggle(
              "Sign in with a password",
              isOn: Binding(get: { login.takesPasswords }, set: { setPasswordLogin($0) })
            )
            .toggleStyle(.kitSwitch).labelsHidden()
            .disabled(changingPasswordLogin)
          }
        }
      }
      FormCard(
        "Other keys", footer: "From ~/.ssh/authorized_keys. Each can sign in as you."
      ) {
        ForEach(otherKeys) { entry in
          let name: LocalizedStringKey = if let comment = entry.comment { "\(comment)" } else { "Unnamed key" }
          FormRow(name, help: Self.fingerprint(entry.line).map { "\($0)" }, systemImage: "key", hue: .gray) {
            Button("Remove…", role: .destructive) { removing = entry }.buttonStyle(.kit)
          }
        }
        FormRow("Another computer", help: "A public key line, e.g. from its ~/.ssh/id_ed25519.pub", systemImage: "plus", hue: .gray) {
          Button("Add Key…") { addingKey = true }.buttonStyle(.kit)
        }
      }
      if let failure = failure ?? vault.error {
        Text(failure).kitFont(.caption).foregroundStyle(Hue.red.text)
      }
      Color.clear.frame(height: 0)
        .task {
          reload()
          while !Task.isCancelled {
            await check()
            try? await Task.sleep(for: .seconds(2))
          }
        }
        .kitSheet(isPresented: $addingKey) {
          VaultAddKeySheet { line in
            try keys.add(line: line)
            reload()
          }
        }
        .kitConfirmation(
          "Remove \(removing?.comment ?? String(localized: "this key"))?",
          isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
          message: "It can’t sign in to this Mac any more. Its line goes from ~/.ssh/authorized_keys.",
          systemImage: "key", confirm: "Remove"
        ) {
          guard let entry = removing else { return }
          do {
            try keys.remove(material: entry.material)
            failure = nil
          } catch {
            failure = error.localizedDescription
          }
          reload()
        }
    }

    /// Remote Login turning on publishes this Mac again, now with the host key sshd made for it.
    private func check() async {
      let wasOn = login.isOn
      await login.check()
      if login.isOn == true, wasOn == false { vault.refreshThisMac() }
    }

    private func setPasswordLogin(_ isOn: Bool) {
      changingPasswordLogin = true
      Task {
        defer { changingPasswordLogin = false }
        do {
          try await VaultThisMac.setPasswordLogin(isOn)
          failure = nil
        } catch is CancellationError {
        } catch {
          failure = error.localizedDescription
        }
        await check()
      }
    }

    private func reload() {
      do {
        entries = try keys.entries()
      } catch {
        failure = error.localizedDescription
      }
      allowed = vault.allowedDevices(keys: keys)
    }

    /// "SHA256:abcd…wxyz": a key line's fingerprint, shortened.
    static func fingerprint(_ line: String) -> String? {
      guard let material = VaultAuthorizedKeys.keyMaterial(of: line),
        let blob = Data(base64Encoded: String(material.split(separator: " ")[1]))
      else { return nil }
      let digest = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
      return "SHA256:\(digest.prefix(4))…\(digest.suffix(4))"
    }
  }

  extension VaultRemoteSettings {
    /// What the search finds here besides the devices. Password login only while it is there to be turned off.
    @MainActor static var finds: [KitFind] {
      [
        KitFind(
          "Let your devices in", words: "remote login ssh sharing pairing who access", group: "This Mac",
          systemImage: "laptopcomputer", hue: .teal),
        KitFind(
          "Another computer", words: "add public key authorized_keys", group: "Other keys", systemImage: "plus", hue: .gray),
      ]
        + (ThisMacLogin.shared.isOn == true
          ? [
            KitFind(
              "Sign in with a password", words: "ssh login security who", group: "Security",
              systemImage: "checkmark.shield", hue: .green)
          ] : [])
    }
  }

  /// Whether Remote Login is on here (sshd answers) and takes passwords. Asked every two seconds while the pane shows, so
  /// turning it on in System Settings shows up; `isOn` is nil until the first answer.
  @MainActor @Observable
  final class ThisMacLogin {
    static let shared = ThisMacLogin()
    private(set) var isOn: Bool?
    private(set) var takesPasswords = true

    func check() async {
      let isOn = await Task.detached { VaultThisMac.remoteLoginIsOn() }.value
      if isOn != self.isOn { withKitAnimation { self.isOn = isOn } }
      let passwords = VaultThisMac.passwordLoginIsOn()
      if passwords != takesPasswords { withKitAnimation { takesPasswords = passwords } }
    }
  }

  /// Paste a public key line for `~/.ssh/authorized_keys`.
  private struct VaultAddKeySheet: View {
    let add: (String) throws -> Void
    @State private var line = ""
    @State private var failure: String?
    @Environment(\.kitDismiss) private var dismiss

    private var trimmed: String { line.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var error: LocalizedStringKey? {
      if !trimmed.isEmpty && !VaultAuthorizedKeys.isKeyLine(trimmed) {
        "Paste one public key line, e.g. the contents of ~/.ssh/id_ed25519.pub."
      } else {
        failure.map { "\($0)" }
      }
    }

    var body: some View {
      KitSheet(
        title: "Add Key", meta: "It can sign in to this Mac as you.", systemImage: "key", hue: .gray, width: 480
      ) {
        FormCard {
          FormRow(
            "Public Key", systemImage: "key", hue: .gray,
            error: error,
            field: TextField("Public key", text: $line, prompt: Text("ssh-ed25519 AAAA… name@laptop"), axis: .vertical)
              .kitFont(.mono)
              .lineLimit(3...6)
              .kitTextContent(.verbatim))
        }
      } footer: {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Add") {
          do {
            try add(trimmed)
            dismiss()
          } catch {
            failure = error.localizedDescription
          }
        }
        .buttonStyle(.kitPrimary)
        .keyboardShortcut(.defaultAction)
        .disabled(!VaultAuthorizedKeys.isKeyLine(trimmed))
      }
    }
  }
#else
  import SwiftUI
  import VaultKit

  /// What `VaultDevicesPane` shows off the Mac: the user's devices, to rename or remove. Letting them in over SSH (Remote Login,
  /// `~/.ssh/authorized_keys`) is the Mac's for now, so the same pane builds in every app on Windows and Linux.
  public struct VaultRemoteSettings: View {
    @State private var vaults: Vaults

    public init(vaults: Vaults = .shared) {
      _vaults = State(initialValue: vaults)
    }

    public var body: some View {
      VaultDevicesSettings(vaults: vaults)
    }
  }
#endif
