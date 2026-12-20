#if os(macOS)
import Combine
import Foundation
import SwiftUI

/// Re-renders the SwiftUI consumer when its key changes, including writes
/// made by other views, menu commands and direct calls to the shared store.
private final class PortableStorageObservation: ObservableObject {
    private var subscription: AnyCancellable?

    init(store: PortablePreferences, key: String) {
        subscription = NotificationCenter.default.publisher(for: PortablePreferences.didChange)
            .filter { ($0.object as? PortablePreferences) === store && $0.userInfo?["key"] as? String == key }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }
}

@propertyWrapper
struct PortableStorage<Value>: DynamicProperty {
    private let key: String
    private let defaultValue: Value
    private let store: PortablePreferences
    @ObservedObject private var observation: PortableStorageObservation

    init(wrappedValue: Value, _ key: String, store: PortablePreferences = .shared) {
        self.key = key
        self.defaultValue = wrappedValue
        self.store = store
        self.observation = PortableStorageObservation(store: store, key: key)
    }

    var wrappedValue: Value {
        get { store.object(forKey: key) as? Value ?? defaultValue }
        nonmutating set { store.set(newValue, forKey: key) }
    }

    var projectedValue: Binding<Value> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}
#endif
