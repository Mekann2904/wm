import Foundation
import WmCore

/// Open-addressed Fibonacci-hash map keyed by `WindowId` with backward-shift deletion.
/// Lives inside `WmKernel` so Swift WMO specializes `FlatWindowMap<Box>`,
/// `FlatWindowMap<WindowRecord>`, and `FlatWindowMap<WindowCacheEntry>` and inlines
/// lookups/updates into direct pointer operations with zero SipHash, COW, or exclusivity checks.
package final class FlatWindowMap<Value> {
    private struct Slot {
        var key: WindowId
        var value: Value?
    }

    private struct Storage {
        var base: UnsafeMutablePointer<Slot>
        var capacity: Int
        var mask: Int
        var shift: Int
        var count: Int
    }

    private let state: UnsafeMutablePointer<Storage>

    package init(minimumCapacity: Int = 16) {
        var cap = 16
        while cap < minimumCapacity &* 2 { cap &<<= 1 }
        let base = UnsafeMutablePointer<Slot>.allocate(capacity: cap)
        base.initialize(repeating: Slot(key: 0, value: nil), count: cap)
        let ptr = UnsafeMutablePointer<Storage>.allocate(capacity: 1)
        ptr.initialize(to: Storage(
            base: base,
            capacity: cap,
            mask: cap &- 1,
            shift: 64 &- cap.trailingZeroBitCount,
            count: 0
        ))
        self.state = ptr
    }

    deinit {
        let s = state.pointee
        s.base.deinitialize(count: s.capacity)
        s.base.deallocate()
        state.deinitialize(count: 1)
        state.deallocate()
    }

    @inline(__always)
    package var count: Int { state.pointee.count }

    @inline(__always)
    package var isEmpty: Bool { state.pointee.count == 0 }

    @inline(__always)
    private static func hashIndex(_ key: WindowId, shift: Int) -> Int {
        Int(bitPattern: UInt(truncatingIfNeeded: (key &* 0x9E37_79B9_7F4A_7C15) &>> shift))
    }

    @inline(__always)
    package subscript(key: WindowId) -> Value? {
        get {
            let s = state.pointee
            let base = s.base
            let mask = s.mask
            var idx = Self.hashIndex(key, shift: s.shift)
            while true {
                let slot = base.advanced(by: idx).pointee
                guard let value = slot.value else { return nil }
                if slot.key == key { return value }
                idx = (idx &+ 1) & mask
            }
        }
        set {
            if let value = newValue {
                _ = updateValue(value, forKey: key)
            } else {
                _ = removeValue(forKey: key)
            }
        }
    }

    @discardableResult
    @inline(__always)
    package func updateValue(_ value: Value, forKey key: WindowId) -> Value? {
        if (state.pointee.count &+ 1) &* 3 > state.pointee.capacity &* 2 {
            grow()
        }
        let s = state.pointee
        let base = s.base
        let mask = s.mask
        var idx = Self.hashIndex(key, shift: s.shift)
        while true {
            let slotPtr = base.advanced(by: idx)
            if slotPtr.pointee.value == nil {
                slotPtr.pointee.key = key
                slotPtr.pointee.value = value
                state.pointee.count &+= 1
                return nil
            }
            if slotPtr.pointee.key == key {
                let old = slotPtr.pointee.value
                slotPtr.pointee.value = value
                return old
            }
            idx = (idx &+ 1) & mask
        }
    }

    @discardableResult
    @inline(__always)
    package func removeValue(forKey key: WindowId) -> Value? {
        let s = state.pointee
        guard s.count > 0 else { return nil }
        let base = s.base
        let mask = s.mask
        let shift = s.shift
        var idx = Self.hashIndex(key, shift: shift)
        while true {
            let slotPtr = base.advanced(by: idx)
            guard let old = slotPtr.pointee.value else { return nil }
            if slotPtr.pointee.key == key {
                var hole = idx
                var cur = (idx &+ 1) & mask
                while base.advanced(by: cur).pointee.value != nil {
                    let curKey = base.advanced(by: cur).pointee.key
                    let home = Self.hashIndex(curKey, shift: shift)
                    let distCur = (cur &- home) & mask
                    let distHole = (hole &- home) & mask
                    if distHole < distCur {
                        base.advanced(by: hole).pointee = base.advanced(by: cur).pointee
                        hole = cur
                    }
                    cur = (cur &+ 1) & mask
                }
                base.advanced(by: hole).pointee = Slot(key: 0, value: nil)
                state.pointee.count &-= 1
                return old
            }
            idx = (idx &+ 1) & mask
        }
    }

    @inline(__always)
    package func forEach(_ body: (WindowId, Value) throws -> Void) rethrows {
        let s = state.pointee
        guard s.count > 0 else { return }
        let base = s.base
        let cap = s.capacity
        for i in 0..<cap {
            let slot = base.advanced(by: i).pointee
            if let value = slot.value {
                try body(slot.key, value)
            }
        }
    }

    package func removeAll(keepingCapacity: Bool = true) {
        let s = state.pointee
        let base = s.base
        let cap = s.capacity
        if s.count > 0 {
            for i in 0..<cap where base.advanced(by: i).pointee.value != nil {
                base.advanced(by: i).pointee = Slot(key: 0, value: nil)
            }
            state.pointee.count = 0
        }
        if !keepingCapacity && cap > 16 {
            let fresh = UnsafeMutablePointer<Slot>.allocate(capacity: 16)
            fresh.initialize(repeating: Slot(key: 0, value: nil), count: 16)
            base.deinitialize(count: cap)
            base.deallocate()
            state.pointee.base = fresh
            state.pointee.capacity = 16
            state.pointee.mask = 15
            state.pointee.shift = 60
        }
    }

    package func toDictionary() -> [WindowId: Value] {
        let s = state.pointee
        guard s.count > 0 else { return [:] }
        var dict: [WindowId: Value] = [:]
        dict.reserveCapacity(s.count)
        let base = s.base
        let cap = s.capacity
        for i in 0..<cap {
            let slot = base.advanced(by: i).pointee
            if let value = slot.value {
                dict[slot.key] = value
            }
        }
        return dict
    }

    package func replaceAll(from dict: [WindowId: Value]) {
        removeAll(keepingCapacity: true)
        if dict.count &* 3 > state.pointee.capacity &* 2 {
            grow(toAtLeast: dict.count)
        }
        for (k, v) in dict {
            _ = updateValue(v, forKey: k)
        }
    }

    private func grow(toAtLeast targetCount: Int = 0) {
        let old = state.pointee
        var newCap = old.capacity &<< 1
        while (targetCount &+ 1) &* 3 > newCap &* 2 { newCap &<<= 1 }
        let newBase = UnsafeMutablePointer<Slot>.allocate(capacity: newCap)
        newBase.initialize(repeating: Slot(key: 0, value: nil), count: newCap)
        let newMask = newCap &- 1
        let newShift = 64 &- newCap.trailingZeroBitCount
        for i in 0..<old.capacity {
            let slot = old.base.advanced(by: i).pointee
            guard slot.value != nil else { continue }
            var idx = Self.hashIndex(slot.key, shift: newShift)
            while newBase.advanced(by: idx).pointee.value != nil {
                idx = (idx &+ 1) & newMask
            }
            newBase.advanced(by: idx).pointee = slot
        }
        old.base.deinitialize(count: old.capacity)
        old.base.deallocate()
        state.pointee.base = newBase
        state.pointee.capacity = newCap
        state.pointee.mask = newMask
        state.pointee.shift = newShift
    }
}
