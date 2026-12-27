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
final class SettingsStore: ObservableObject {
    @Published var sensitivity: Double = 1.0      // 增益 0.3 ~ 3.0
    @Published var deadzone: Double = 3.0         // 死区（度）0 ~ 10
    @Published var smoothing: Double = 0.12       // 低通时间常数（秒）0.02 ~ 0.5
    @Published var panWindow: Double = 50         // 平移安全窗口 ±度
    @Published var tiltWindow: Double = 40        // 俯仰安全窗口 ±度
    @Published var outputHz: Double = 30          // 指令频率上限
    @Published var invertYaw = false
    @Published var invertPitch = false
    @Published var controlMode: ControlMode = .angle
    @Published var simulation = false             // 无硬件演示模式
    @Published var hold = false                   // 临时锁定云台

    func reset() {
        sensitivity = 1.0; deadzone = 3.0; smoothing = 0.12
        panWindow = 50; tiltWindow = 40; outputHz = 30
        invertYaw = false; invertPitch = false
        controlMode = .angle; hold = false
    }
}
