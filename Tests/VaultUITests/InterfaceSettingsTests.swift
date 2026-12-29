import ComponentKit
import Foundation
import Testing
import VaultKit

@testable import VaultUI

/// `VaultInterface`: two apps on one device's store hear of each other's choices.
@MainActor
final class InterfaceSettingsTests {
  let directory: URL
  let keys = MemoryKeyProvider()
  private var suites: [String] = []

  init() throws {
    VaultSecrets.useInMemoryStore()
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("VaultUITests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  deinit { for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) } }

  private func app(_ device: String = "mac") throws -> VaultInterfaceLink {
    let store = try VaultStore(directory: directory, keys: keys, deviceID: device, notifier: nil, owner: "test")
    // A path, so the file is not among the user's settings.
    let suite = directory.appendingPathComponent("defaults-\(suites.count)-\(device)").path
    suites.append(suite)
    let defaults = try #require(UserDefaults(suiteName: suite))
    return VaultInterfaceLink(vault: Vault(store: store), interface: KitInterface(defaults: defaults))
  }

  private func wait(for condition: () -> Bool) async throws {
    for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(condition())
  }

  @Test func whatOneAppChoosesTheOtherFollows() async throws {
    let (git, shell) = (try app(), try app())
    #expect(shell.interface.soundPack == .glass && shell.interface.animates)
    git.interface.soundPack = .felt
    git.interface.animates = false
    try await wait { git.vault.interfaceSettings?.soundPack == "felt" }
    shell.vault.reload()
    try await wait { shell.interface.soundPack == .felt && !shell.interface.animates }

    // The other way, and nothing of the first choice is lost.
    shell.interface.soundVolume = 0.25
    try await wait { shell.vault.interfaceSettings?.devices["mac"]?.soundVolume == 25 }
    git.vault.reload()
    try await wait { git.interface.soundVolume == 0.25 }
    #expect(git.interface.soundPack == .felt && !git.interface.animates)
  }

  /// On another device the pack is the same; whether it animates is its own.
  @Test func theSwitchesStayOnTheirDevice() async throws {
    let mac = try app()
    mac.interface.soundPack = .water
    mac.interface.playsSounds = false
    try await wait { mac.vault.interfaceSettings?.devices["mac"]?.playsSounds == false }
    let phone = try app("phone")
    #expect(phone.interface.soundPack == .water && phone.interface.playsSounds)
  }

  @Test func aPackThisVersionDoesNotKnowPlaysGlassAndStays() async throws {
    let mac = try app()
    mac.vault.save(VaultInterfaceSettings(soundPack: "rain"))
    try await wait { mac.interface.soundPackID == "rain" }
    #expect(mac.interface.soundPack == .glass)
    mac.interface.playsSounds = false
    try await wait { mac.vault.interfaceSettings?.devices["mac"] != nil }
    #expect(mac.vault.interfaceSettings?.soundPack == "rain")
  }
}
