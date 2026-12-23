#if os(Android)
  import Foundation
  import SwiftUIPortability

  /// The mailbox the Vault app keeps for the v57 apps on an Android device, where each has its own store: the latest
  /// sealed copy of every record (`Mailboxes` in v57/SwiftUI's SharedStore.kt), so an app gets everything with no other
  /// one running.
  struct DeviceMailbox: HubMailbox {
    /// `VaultAccount.personal.id`, or an account's. The id `HubSync` passes comes from the vault's keys, which change when
    /// an app that had its own meets Vault.
    let name: String
    let member: String

    struct Unreachable: LocalizedError {
      var errorDescription: String? { "The Vault app didn’t answer." }
    }

    private func call(_ method: String, _ fields: [String] = [], bytes: Data? = nil) throws -> AndroidServices.Message {
      guard let answer = AndroidServices.call("shared.\(method)", [name] + fields, bytes: bytes) else { throw Unreachable() }
      return answer
    }

    /// Only this app: the mailbox keeps everything, so nobody has to send it again for a newcomer.
    func join(vault: String) async throws -> HubMailboxJoin { HubMailboxJoin(last: 0, members: [member]) }

    func push(vault: String, envelopes: [HubEnvelope]) async throws -> Int {
      var data = Data()
      func put(_ value: Int) { withUnsafeBytes(of: UInt32(value).bigEndian) { data.append(contentsOf: $0) } }
      func put(_ text: String) {
        put(text.utf8.count)
        data.append(contentsOf: text.utf8)
      }
      put(envelopes.count)
      for envelope in envelopes {
        put(envelope.id)
        // `HubSync`'s ids are the sender, the record and its version.
        put(envelope.id.split(separator: ":").dropFirst().first.map(String.init) ?? envelope.id)
        put(envelope.payload)
      }
      return Int(try call("push", bytes: data)[0]) ?? 0
    }

    func pull(vault: String, after: Int, limit: Int) async throws -> HubMailboxPull {
      let answer = try call("pull", [String(after), String(limit)])
      let data = answer.bytes ?? Data()
      var index = data.startIndex
      func take(_ count: Int) throws -> Data {
        guard count >= 0, data.endIndex - index >= count else { throw Unreachable() }
        defer { index += count }
        return data[index..<index + count]
      }
      func number(_ size: Int) throws -> Int { try take(size).reduce(0) { $0 << 8 | Int($1) } }
      func text() throws -> String { String(decoding: try take(number(4)), as: UTF8.self) }
      let envelopes = try (0..<(Int(answer[1]) ?? 0)).map { _ in
        HubDeliveredEnvelope(seq: try number(8), id: try text(), from: try text(), payload: try text())
      }
      return HubMailboxPull(envelopes: envelopes, last: Int(answer[0]) ?? 0)
    }

    func ack(vault: String, seq: Int) async throws { _ = try call("ack", [String(seq)]) }
    func leave(vault: String, device: String) async throws { _ = try call("drop") }
  }

  /// Keeps this app's stores and the other apps' the same, through the Vault app's mailbox: at the start, when a record
  /// changes here and when another app left something. Does nothing with no Vault app on the device.
  @MainActor
  final class DeviceSync {
    private weak var vault: Vault?
    private let stores: VaultAccountStores
    private let member: String
    private var syncs: [String: HubSync] = [:]
    private var observer: VaultChangeObserver?
    private var running = false
    private var again = false
    /// Each store's revision after its last sync: with nothing left by others either, there is nothing to do.
    private var synced: [String: Int64] = [:]
    private var arrived = true

    init?(vault: Vault, store: VaultStore) {
      guard !VaultSecrets.isInMemory, let member = AndroidServices.call("shared.member")?[0] else { return nil }
      self.vault = vault
      self.member = member
      stores = .forPersonal(store)
      stores.observe { [weak self] event in
        if case .removed(let account) = event { AndroidServices.call("shared.drop", [account]) }
        Task { @MainActor in self?.schedule() }
      }
      let listener = AndroidServices.listen { [weak self] _ in
        Task { @MainActor in
          self?.arrived = true
          self?.schedule()
        }
      }
      AndroidServices.call("shared.watch", [String(listener)])
      observer = VaultChangeObserver { [weak self] in Task { @MainActor in self?.schedule() } }
      schedule()
    }

    private func schedule() {
      guard !running else { return again = true }
      running = true
      Task {
        repeat {
          again = false
          // Edits come in bursts.
          try? await Task.sleep(for: .milliseconds(200))
          await sync()
        } while again
        running = false
      }
    }

    private func sync() async {
      let arrived = arrived
      self.arrived = false
      let accounts = [VaultAccount.personal.id] + ((try? stores.accounts()) ?? []).map(\.id)
      for account in accounts {
        guard let store = account == VaultAccount.personal.id ? stores.personal : try? stores.store(forAccount: account) else { continue }
        guard arrived || store.revision != synced[account] else { continue }
        let sync = syncs[account] ?? HubSync(store: store, mailbox: DeviceMailbox(name: account, member: member), deviceID: member)
        syncs[account] = sync
        do {
          let revision = store.revision
          let result = try await Task.detached(priority: .utility) { try await sync.sync() }.value
          // What came in raised it too.
          synced[account] = result.received > 0 ? store.revision : revision
          if account == VaultAccount.personal.id { forgetFormerDevice(in: store) }
        } catch {
          // Tried again with the next change.
          self.arrived = true
          vault?.error = error.localizedDescription
        }
      }
    }

    /// This app had an id for the device of its own before it met Vault: what it wrote under that one moves to the device's.
    private func forgetFormerDevice(in store: VaultStore) {
      guard let data = AndroidServices.call("shared.replaced", ["dev.v57.vault|device|/device-id"])?.bytes else { return }
      do {
        try store.removeDevice(String(decoding: data, as: UTF8.self)) { _ in true }
        AndroidServices.call("shared.replaced.forget")
      } catch { vault?.error = error.localizedDescription }
    }
  }
#endif
