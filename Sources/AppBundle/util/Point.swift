import CoreFoundation

struct Point: Hashable {
    public var x: CGFloat = 0
    public var y: CGFloat = 0

    static let zero = Point()

    var asCGPoint: CGPoint { CGPoint(x: x, y: y) }
}

extension CGPoint {
    var asMyPoint: Point { Point(x: x, y: y) }
}

// fork: persisted layouts (FrozenMonitor) were written while this was a CGPoint. Keep CGPoint's `[x, y]` encoding
// so layout files saved by older versions still decode
extension Point: Codable {
    init(from decoder: any Decoder) throws { self = try CGPoint(from: decoder).asMyPoint }
    func encode(to encoder: any Encoder) throws { try asCGPoint.encode(to: encoder) }
}
