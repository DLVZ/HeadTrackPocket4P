import Foundation
import CoreMotion

/// AirPods Pro 2 头部姿态采集。
/// 系统接口：CMHeadphoneMotionManager（iOS 14+ / macOS 14+），
/// 需要在 Info.plist 里写 NSMotionUsageDescription，否则启动更新会崩溃。
final class HeadMotionManager: NSObject, ObservableObject, CMHeadphoneMotionManagerDelegate {

    @Published private(set) var available = false
    @Published private(set) var connected = false
    @Published private(set) var authorization: CMAuthorizationStatus = .notDetermined
    @Published private(set) var running = false
    @Published private(set) var statusText = "未启动"

    var onMotion: ((CMDeviceMotion) -> Void)?

    let log: LogBus
    private let manager = CMHeadphoneMotionManager()

    init(log: LogBus) {
        self.log = log
        super.init()
        available = manager.isDeviceMotionAvailable
        authorization = CMHeadphoneMotionManager.authorizationStatus()
        manager.delegate = self
        statusText = available ? "耳机运动可用" : "当前设备/耳机不支持耳机运动"
    }

    func start() {
        guard manager.isDeviceMotionAvailable else {
            statusText = "未检测到支持运动数据的耳机（需 AirPods Pro / Pro 2 / Max 等且已连接）"
            log.add(statusText, level: .warn)
            return
        }
        authorization = CMHeadphoneMotionManager.authorizationStatus()
        guard authorization != .denied, authorization != .restricted else {
            statusText = "运动权限被拒绝，请在 设置→隐私与安全性→运动与健身 中开启"
            log.add(statusText, level: .err)
            return
        }
        manager.startConnectionStatusUpdates()
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            guard let self else { return }
            if let e = error {
                self.log.add("耳机运动更新错误：\(e.localizedDescription)", level: .warn)
                return
            }
            if let motion { self.onMotion?(motion) }
        }
        running = true
        statusText = "正在读取 AirPods 姿态"
        log.add("CMHeadphoneMotionManager 已启动", level: .ok)
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        manager.stopConnectionStatusUpdates()
        running = false
        connected = false
        statusText = "已停止"
        log.add("已停止耳机运动采集")
    }

    // MARK: CMHeadphoneMotionManagerDelegate
    func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        connected = true
        statusText = "AirPods 已连接"
        log.add("AirPods 已连接，头部姿态可用", level: .ok)
    }

    func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        connected = false
        statusText = "AirPods 已断开"
        log.add("AirPods 已断开", level: .warn)
    }
}
