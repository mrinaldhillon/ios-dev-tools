import Foundation
import Kit

// Parameters: with a label of their own, as the label, and what hides them in the body.
func labelled(by amount: Int, _ plain: Int) -> Int { amount + plain + labelled(by: 0, 1) }
func asLabel(amount: Int, over: Int = 2, then: (() -> Int)? = nil, last: () -> Int = { 0 }) -> Int { amount + over + (then?() ?? 0) + last() }
func callsIt() -> Int {
    let named = asLabel(amount:over:then:last:)
    let amount = 3, held: ((Int) -> Int)? = nil
    return named(1, 2, nil, { 0 }) + asLabel(amount: amount) + asLabel(amount: asLabel(amount: 1, over: 2)) { 1 } last: { 2 } + (held?(1) ?? 0)
        + asLabel(
            amount: 1, // amount: a comment
            then: { amount }
        ) + "\(asLabel(amount: 4)) amount: 5".count
}
func shadows(value: Int?, error: Int, list: [Int]) -> Int {
    var sum = error
    if let value = value, value > 0 { sum += value }
    if let value { sum += value }
    guard let value = value, value > 1 else { return value ?? 0 }
    for list in list where list > 0 { sum += list }
    switch sum { case let error where error > 3: sum -= error; default: sum += error }
    do { try throwing(); sum += error } catch { sum += "\(error)".count }
    do { try throwing() } catch let list { sum += "\(list)".count }
    return sum + value + list.count
}
func closures(count: Int, other: Int) -> Int {
    let copied = { [count] in count + other }, renamed = { [other = count] in other + count }
    let taken = { (count: Int) in count + other }, short = { other in other + count }
    let count = count + 1, next = count
    func inner(other: Int) -> Int { other + count }
    func outer() -> Int { other }
    return copied() + renamed() + taken(1) + short(2) + next + inner(other: other) + outer()
}
func nestedType(depth: Int) -> Int {
    struct Holder { var depth = 1; func read() -> Int { depth } }
    var holder = Holder(depth: depth)
    holder.depth = depth
    return holder.read() + holder.depth + { depth }()
}
func wrapped(@Clamped(limit: 3) clamped: Int, @Clamped(limit: 3) _ second: Int) -> Int { clamped + $clamped.reset() + _second.wrappedValue + $second.reset() }
func callsWrapped() -> Int { wrapped(clamped: 1, 2) }

protocol Scales { func scale(factor: Int, around center: Int) -> Int; init(factor: Int) }
struct Scaler: Scales {
    let factor: Int
    init(factor: Int) { self.factor = factor }
    func scale(factor: Int, around middle: Int) -> Int { factor * self.factor + middle }
}
class Base {
    let size: Int
    required init(size: Int) { self.size = size }
    convenience init(doubled: Int) { self.init(size: doubled * 2) }
    func grow(by step: Int, times: Int) -> Int { step * times }
    static func make(size: Int) -> Base { .init(size: size) }
}
class Middle: Base {
    required init(size: Int) { super.init(size: size + 1) }
    override func grow(by step: Int, times count: Int) -> Int { super.grow(by: step, times: count) + 1 }
}
class Last: Middle {}
func families(_ any: any Scales, _ base: Base?) -> Int {
    let made: Base = .make(size: 1), last = Last(size: 2), type: Base.Type = Last.self
    return any.scale(factor: 2, around: 1) + Scaler(factor: 3).scale(factor: 4, around: 5) + (base?.grow(by: 1, times: 2) ?? 0)
        + Middle(size: 3).grow(by: 1, times: 2) + last.size + type.init(size: 4).size + made.size + Base(doubled: 5).size
}
struct Table { subscript(row: Int, in page: Int) -> Int { get { row + page } set { print(row, newValue) } } }
struct Spaced { init(indent: Int = 1, _ body: () -> Int) { _ = indent + body() }; static func two() -> [Spaced] { [.init(indent: 2) { 1 }, Self(indent: 3) { 1 }, Spaced { 1 }] } }
#if NEVER_BUILT
func unbuiltCalls() -> Int { asLabel(amount: 1) + Base(size: 1).size }
#endif
