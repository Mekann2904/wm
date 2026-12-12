public final class Observers {
    private var bodies: [() -> Void] = []

    public init() {}

    public func add(_ body: @escaping () -> Void) {
        bodies.append(body)
    }

    package func send() {
        for body in bodies { body() }
    }
}

public final class ObserversOf<Value> {
    private final class Token {}

    private var bodies: [(token: Token, body: (Value) -> Void)] = []

    public init() {}

    /// Adds `body`. The token it answers ends that body and no other through `remove`.
    @discardableResult public func add(_ body: @escaping (Value) -> Void) -> AnyObject {
        let token = Token()
        bodies.append((token, body))
        return token
    }

    public func remove(_ token: AnyObject) {
        bodies.removeAll { $0.token === token }
    }

    package func send(_ value: Value) {
        for entry in bodies { entry.body(value) }
    }
}
