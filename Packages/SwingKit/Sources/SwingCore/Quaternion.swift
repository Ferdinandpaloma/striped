import Foundation
import simd

public typealias Vector3 = SIMD3<Double>

/// Unit quaternion rotating vectors from the *device* frame into the *reference* frame.
///
/// Reference frame: Z points up (opposite gravity), X/Y horizontal with arbitrary heading.
/// `act(gravityDevice) == (0, 0, -1)` for a correct attitude.
public struct Quaternion: Codable, Sendable, Hashable {
    public var w, x, y, z: Double

    public init(w: Double, x: Double, y: Double, z: Double) {
        self.w = w; self.x = x; self.y = y; self.z = z
    }

    public init(_ q: simd_quatd) {
        self.init(w: q.real, x: q.imag.x, y: q.imag.y, z: q.imag.z)
    }

    public init(angle: Double, axis: Vector3) {
        let length = simd_length(axis)
        self = length > 1e-12 ? Quaternion(simd_quatd(angle: angle, axis: axis / length)) : .identity
    }

    public static let identity = Quaternion(w: 1, x: 0, y: 0, z: 0)

    public var simd: simd_quatd { simd_quatd(ix: x, iy: y, iz: z, r: w) }
    public var inverse: Quaternion { Quaternion(simd.inverse) }

    public var normalized: Quaternion {
        let n = (w * w + x * x + y * y + z * z).squareRoot()
        return n > 1e-12 ? Quaternion(w: w / n, x: x / n, y: y / n, z: z / n) : .identity
    }

    public func act(_ v: Vector3) -> Vector3 { simd.act(v) }

    /// `(a * b).act(v) == a.act(b.act(v))`
    public static func * (a: Quaternion, b: Quaternion) -> Quaternion { Quaternion(a.simd * b.simd) }

    public func slerp(to other: Quaternion, fraction: Double) -> Quaternion {
        Quaternion(simd_slerp(simd, other.simd, fraction))
    }

    /// Smallest rotation angle between two attitudes, radians in 0...π.
    public func angle(to other: Quaternion) -> Double {
        let d = abs(w * other.w + x * other.x + y * other.y + z * other.z)
        return 2 * acos(min(1, d))
    }

    /// Signed twist about `axis` (swing-twist decomposition), radians in -π...π.
    public func twist(about axis: Vector3) -> Double {
        let projection = simd_dot(Vector3(x, y, z), simd_normalize(axis))
        var angle = 2 * atan2(projection, w)
        if angle > .pi { angle -= 2 * .pi }
        if angle < -.pi { angle += 2 * .pi }
        return angle
    }
}
