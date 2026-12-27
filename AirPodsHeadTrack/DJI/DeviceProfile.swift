import Foundation
import CoreBluetooth

/// Osmo Pocket 4P 设备档案。
///
/// 云台可控转动范围来自 DJI 官网《Osmo Pocket 4P - 技术参数》：
///   平移 -235° ~ 58°，俯仰 -125° ~ 58°，横滚 -45° ~ 45°，最大控制转速 180°/s。
/// 头追只在其中的一个"安全窗口"内运动，避免撞到机械限位。
enum Pocket4P {
    static let modelName = "Osmo Pocket 4P"

    static let bleServiceUUID = CBUUID(string: "FFF0")
    static let bleNotifyUUID  = CBUUID(string: "FFF4")  // 配对触发 + DUML 通知
    static let bleWriteUUID   = CBUUID(string: "FFF5")  // DUML 命令写入（writeWithoutResponse）

    static let pairingTrigger: [UInt8] = [0x01, 0x00]
    static let defaultPin = "love"
    static let defaultIdentifier = "001749319286102"

    /// 相机 Wi-Fi 热点下的地址与端口（Pocket 3 逆向协议实测值，4P 需抓包复核）
    static let cameraHost = "192.168.2.1"
    static let tcpBootstrapPort: UInt16 = 7001
    static let udpDUMLPort: UInt16 = 9004

    /// DUML 目标地址：sender | (receiver << 8)
    static let targetAppToGimbal: UInt16 = 0x0402
    static let targetAppToWiFi:   UInt16 = 0x0702
    static let targetAppToCamera: UInt16 = 0x0102

    struct Limits {
        let panMin = -235.0, panMax = 58.0
        let tiltMin = -125.0, tiltMax = 58.0
        let rollMin = -45.0, rollMax = 45.0
        let maxControlSpeed = 180.0  // °/s

        func clampPan(_ v: Double) -> Double { min(panMax, max(panMin, v)) }
        func clampTilt(_ v: Double) -> Double { min(tiltMax, max(tiltMin, v)) }
        func clampRoll(_ v: Double) -> Double { min(rollMax, max(rollMin, v)) }
    }

    static let limits = Limits()
}

/// 云台三轴姿态（度）
struct GimbalState: Equatable {
    var pitch: Double = 0
    var roll: Double = 0
    var yaw: Double = 0
    var mode: UInt8? = nil

    static let zero = GimbalState()
}
