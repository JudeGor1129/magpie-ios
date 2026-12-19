import Foundation
import WebKit

@MainActor
final class NativePageDataStores {
  private let persistentRemote: Bool
  private var temporary: [UUID: WKWebsiteDataStore] = [:]

  init(persistentRemote: Bool = true) {
    self.persistentRemote = persistentRemote
  }

  func store(for id: UUID?) -> WKWebsiteDataStore {
    guard let id else { return .default() }
    if #available(iOS 17.0, *), persistentRemote {
      return WKWebsiteDataStore(forIdentifier: id)
    }
    if let existing = temporary[id] { return existing }
    let store = WKWebsiteDataStore.nonPersistent()
    temporary[id] = store
    return store
  }

  func owns(_ store: WKWebsiteDataStore, for id: UUID?) -> Bool {
    guard let id else { return store === WKWebsiteDataStore.default() }
    if #available(iOS 17.0, *), persistentRemote {
      return store.identifier == id
    }
    return temporary[id] === store
  }

  func removeTemporaryStore(for id: UUID) {
    temporary[id] = nil
  }
}
