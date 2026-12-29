import Foundation
import Testing

@testable import VaultKit

/// How the apps sound and move (`VaultInterfaceSettings`): one pack for all, the rest per device.
@MainActor
struct InterfaceSettingsTests {
  let personalKeys = MemoryKeyProvider()
  let database = FakeDatabase()
  let id = VaultInterfaceSettings.recordID

  init() { VaultSecrets.useInMemoryStore() }

  private func read(_ device: FakeDevice) throws -> VaultInterfaceSettings? {
    try device.personal.record(VaultInterfaceSettings.self, id: id)
  }

  @Test func thePackReachesTheOtherDevice() throws {
    let mac = try FakeDevice("mac", personalKeys: personalKeys)
    let phone = try FakeDevice("phone", personalKeys: personalKeys)
    #expect(try read(mac) == nil)
    try mac.personal.save(VaultInterfaceSettings(soundPack: "felt"))
    mac.sync(database)
    phone.sync(database)
    #expect(try read(phone)?.soundPack == "felt")
    #expect(try phone.personal.records(VaultInterfaceSettings.self).count == 1)
  }

  /// Both made the record before they met: it is still one, and each keeps its own switches.
  @Test func whatTwoDevicesChoseAtOnceMerges() throws {
    let mac = try FakeDevice("mac", personalKeys: personalKeys)
    let phone = try FakeDevice("phone", personalKeys: personalKeys)
    try mac.personal.save(VaultInterfaceSettings(soundPack: "wood", devices: ["mac": .init(playsSounds: false)]))
    try phone.personal.save(
      VaultInterfaceSettings(devices: ["phone": .init(soundAmount: 3, soundVolume: 40, animates: false)]))
    for device in [mac, phone, mac] { device.sync(database) }
    for device in [mac, phone] {
      let settings = try #require(try read(device))
      #expect(settings.soundPack == "wood")
      #expect(settings.devices["mac"] == .init(playsSounds: false))
      #expect(settings.devices["phone"] == .init(soundAmount: 3, soundVolume: 40, animates: false))
      #expect(try device.personal.records(VaultInterfaceSettings.self).count == 1)
    }
  }

  /// A pack of a newer version stays, and so does a field this version doesn't know.
  @Test func whatANewerVersionWroteStays() throws {
    let mac = try FakeDevice("mac", personalKeys: personalKeys)
    try mac.personal.save(
      id: id, kind: VaultInterfaceSettings.kind, changes: ["soundPack": .string("rain"), "haptics": .bool(true)])
    var settings = try #require(try read(mac))
    #expect(settings.soundPack == "rain")
    settings.devices["mac"] = .init(animates: false)
    try mac.personal.save(settings)
    let item = try #require(try mac.personal.item(id: id))
    #expect(item.values["haptics"] == .bool(true))
    #expect(item.values["soundPack"] == .string("rain"))
    #expect(item.values["animations.mac"] == .bool(false))
  }
}
