public final class Observers {
    private var bodies: [() -> Void] = []

    public init() {}

    public func add(_ body: @escaping () -> Void) {
        bodies.append(body)
    }

    func send() {
        for body in bodies { body() }
    }
}

public final class ObserversOf<Value> {
    private var bodies: [(Value) -> Void] = []

    public init() {}

    public func add(_ body: @escaping (Value) -> Void) {
        bodies.append(body)
    }

    func send(_ value: Value) {
        for body in bodies { body(value) }
    }
}
