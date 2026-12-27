import Foundation

enum ControlMode: String, CaseIterable, Identifiable {
    case angle = "角度跟随"
    case speed = "速度跟随"
    var id: String { rawValue }
    var hint: String {
        switch self {
        case .angle: return "头转到哪，镜头指到哪（推荐，平滑可控）"
        case .speed: return "用头部角速度驱动云台转速（更灵敏，易晕）"
        }
    }
}

/// 头追参数。全部是实时可调的，界面上改完立即生效。
///
/// 标定依据（坐姿、佩戴 AirPods、身体不转动时的头部舒适活动范围）：
///   左右转头 yaw 舒适 ±30°（极限约 ±55°）；点头/仰头 pitch 舒适 ±18°（极限约 ±30°）；侧倾 roll ±15°。
/// 因此 panWindow / tiltWindow 不是云台机械限位，而是「转到多少度算满量程」：
/// 在舒适区内就能用满摇杆量程，不需要把头扭到极限。
final class SettingsStore: ObservableObject {
    @Published var sensitivity: Double = 1.0      // 总增益 0.3 ~ 3.0
    @Published var pitchGain: Double = 1.4        // 俯仰额外增益：点头幅度天然只有转头的 ~60%
    @Published var deadzone: Double = 1.5         // 死区（度）0 ~ 6
    @Published var smoothing: Double = 0.09       // 低通时间常数（秒）0.02 ~ 0.5
    @Published var panWindow: Double = 32         // 偏航满量程角（舒适转头 ±30° + 余量）
    @Published var tiltWindow: Double = 18        // 俯仰满量程角（舒适点头 ±18°）
    @Published var outputHz: Double = 30          // 指令频率上限
    @Published var invertYaw = false              // 在已修正的默认方向上额外反转
    @Published var invertPitch = false
    @Published var controlMode: ControlMode = .angle
    @Published var simulation = false             // 无硬件演示模式
    @Published var hold = false                   // 临时锁定云台

    /// 界面上展示的人体工学标定说明
    static let ergonomicHint =
        "戴耳机坐姿舒适区：左右转头约 ±30°、点头/仰头约 ±18°、侧倾约 ±15°。默认值按此标定，头转到舒适极限即接近云台满速；俯仰另有 1.4× 增益补偿点头幅度偏小。"

    func reset() {
        sensitivity = 1.0; pitchGain = 1.4; deadzone = 1.5; smoothing = 0.09
        panWindow = 32; tiltWindow = 18; outputHz = 30
        invertYaw = false; invertPitch = false
        controlMode = .angle; hold = false
    }
}
