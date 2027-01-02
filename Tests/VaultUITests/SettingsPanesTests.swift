import ComponentKit
import Foundation
import Testing
import VaultKit

@testable import VaultUI

@MainActor
struct SettingsPanesTests {
  private let servers = VaultICloudItem("Servers", "Addresses", systemImage: "server.rack", said: "servers")
  private let notes = VaultICloudItem("Notes", "The same", systemImage: "doc.text", said: "notes", is: .notes)
  private let passwords = VaultICloudItem(
    "Saved passwords", "Through iCloud Keychain", systemImage: "key", said: "saved passwords", is: .passwords)

  /// Every kind the apps keep there has its line, once.
  @Test func everyKindIsSaidOnce() {
    #expect(VaultICloudItem.all.compactMap(\.kind) == VaultICloudItem.Kind.allCases)
    #expect(VaultICloudItem.others(than: []).count == 11)
  }

  @Test func whatTheAppKeepsIsNotSaidAgain() {
    let others = VaultICloudItem.others(than: [servers, notes, passwords])
    #expect(others.count == 9)
    #expect(!others.contains { $0.kind == .notes || $0.kind == .passwords })
  }

  @Test func privacySaysWhatGoesThereAndWhatIsNotEncrypted() {
    #expect(VaultICloudItem.sentence([]).isEmpty)
    #expect(VaultICloudItem.sentence([servers]) == "It keeps your servers, encrypted on this device first.")
    #expect(VaultICloudItem.sentence([servers, notes]) == "It keeps your servers and notes, encrypted on this device first.")
    let plain = VaultICloudItem("Documents", "", systemImage: "doc", said: "documents", isSealed: false)
    #expect(
      VaultICloudItem.sentence([notes, plain])
        == "It keeps your notes, encrypted on this device first. Your documents go there as they are.")
  }

  /// The search finds every account and device by its name, and what can be done with them.
  @Test func accountsAndDevicesAreFoundByName() throws {
    VaultSecrets.useInMemoryStore()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VaultUITests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try VaultStore(directory: directory, keys: MemoryKeyProvider(), deviceID: "mac", notifier: nil, owner: "test")
    let vaults = Vaults(personal: Vault(store: store))
    #expect(VaultAccountsPane.finds(vaults).contains(KitFind("\("Personal")", words: "account delete edit", systemImage: "person.crop.circle", hue: VaultAccount.personal.hue)))
    let devices = [VaultDeviceKey(id: "a", deviceName: "Studio Mac", publicKey: "ssh-ed25519 QQ==", platform: "macOS")]
    #expect(VaultDevicesPane.finds(devices: devices).count == 1)
  }

  #if os(macOS)
    /// Nobody asked sshd yet, so password login, which may not be there, isn't offered.
    @Test func passwordLoginIsFoundOnlyOnceItIsThere() {
      #expect(VaultRemoteSettings.finds.count == (ThisMacLogin.shared.isOn == true ? 3 : 2))
    }
  #endif
}
