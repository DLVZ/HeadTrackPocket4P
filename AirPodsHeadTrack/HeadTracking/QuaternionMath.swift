import Foundation
import CoreMotion

/// 四元数（x, y, z, w）。用四元数算"相对基准姿态"的旋转，
/// 可以避免直接对 attitude.yaw 做减法时的 ±π 跳变与横滚/俯仰耦合。
struct Quat {
    var x: Double, y: Double, z: Double, w: Double

    static let identity = Quat(x: 0, y: 0, z: 0, w: 1)

    init(x: Double, y: Double, z: Double, w: Double) {
        self.x = x; self.y = y; self.z = z; self.w = w
    }

    init(_ q: CMQuaternion) {
        x = q.x; y = q.y; z = q.z; w = q.w
    }

    var magnitudeSquared: Double { x*x + y*y + z*z + w*w }

    func normalized() -> Quat {
        let m = sqrt(magnitudeSquared)
        guard m > 1e-9 else { return .identity }
        return Quat(x: x/m, y: y/m, z: z/m, w: w/m)
    }

    /// 共轭；单位四元数的共轭即逆
    var inverse: Quat { Quat(x: -x, y: -y, z: -z, w: w) }

    /// Hamilton 积：a * b 表示先做 b 再做 a（按常用姿态约定）
    static func * (a: Quat, b: Quat) -> Quat {
        Quat(x: a.w*b.x + a.x*b.w + a.y*b.z - a.z*b.y,
             y: a.w*b.y - a.x*b.z + a.y*b.w + a.z*b.x,
             z: a.w*b.z + a.x*b.y - a.y*b.x + a.z*b.w,
             w: a.w*b.w - a.x*b.x - a.y*b.y - a.z*b.z)
    }

    /// ZYX 顺序的欧拉角（弧度）：roll 绕 x，pitch 绕 y，yaw 绕 z
    var euler: (roll: Double, pitch: Double, yaw: Double) {
        let s = 2 * (w*y - z*x)
        let pitch = asin(min(1, max(-1, s)))
        let roll  = atan2(2 * (w*x + y*z), 1 - 2 * (x*x + y*y))
        let yaw   = atan2(2 * (w*z + x*y), 1 - 2 * (y*y + z*z))
        return (roll, pitch, yaw)
    }

    /// 由偏航/俯仰小角度构造四元数（模拟模式用）
    static func from(yawDeg: Double, pitchDeg: Double, rollDeg: Double = 0) -> Quat {
        let y = yawDeg * .pi / 180 / 2
        let p = pitchDeg * .pi / 180 / 2
        let r = rollDeg * .pi / 180 / 2
        let qy = Quat(x: 0, y: 0, z: sin(y), w: cos(y))
        let qp = Quat(x: sin(p), y: 0, z: 0, w: cos(p))
        let qr = Quat(x: 0, y: sin(r), z: 0, w: cos(r))
        return (qy * qp * qr).normalized()
    }
}

enum Angle {
    static let rad2deg = 180.0 / .pi
    static let deg2rad = .pi / 180.0
    static func degrees(_ radians: Double) -> Double { radians * rad2deg }
    static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, v))
    }
}

/// 头部姿态快照（度）
struct HeadPose: Equatable {
    var rawYaw: Double = 0
    var rawPitch: Double = 0
    var rawRoll: Double = 0
    var yaw: Double = 0        // 处理后偏航
    var pitch: Double = 0      // 处理后俯仰
    var roll: Double = 0       // 处理后横滚
    var rateYaw: Double = 0    // rad/s
    var ratePitch: Double = 0
    var timestamp: TimeInterval = 0

    static let zero = HeadPose()
}
