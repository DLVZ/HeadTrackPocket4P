import Foundation
import CoreMotion

/// 头追主控：AirPods 姿态 → 处理器 → 云台 DUML 指令，并把状态发布给 UI。
@MainActor
final class HeadTrackEngine: ObservableObject {

    @Published private(set) var pose = HeadPose.zero
    @Published private(set) var targetGimbal = GimbalState.zero
    @Published private(set) var isTracking = false
    @Published private(set) var isHeadphoneRunning = false
    @Published private(set) var headphoneStatus = "未启动"
    @Published private(set) var commandHz: Double = 0

    let settings: SettingsStore
    let link: PocketLink
    let log: LogBus

    private let head: HeadMotionManager
    private let processor: HeadPoseProcessor
    private var simTimer: Timer?
    private var simStart = Date()
    private var lastCommand = Date.distantPast
    private var commandCounter = 0
    private var hzWindowStart = Date()
    private var lastTarget = GimbalState.zero
    private var lastTargetTime = Date()

    init(settings: SettingsStore, link: PocketLink, log: LogBus) {
        self.settings = settings
        self.link = link
        self.log = log
        self.head = HeadMotionManager(log: log)
        self.processor = HeadPoseProcessor(settings: settings)
        head.onMotion = { [weak self] motion in
            guard let self else { return }
            Task { @MainActor in self.handle(motion) }
        }
    }

    // MARK: 生命周期
    func startHeadphones() {
        if settings.simulation {
            startSimulation()
        } else {
            head.start()
        }
        syncHeadphoneStatus()
    }

    func stopHeadphones() {
        stopSimulation()
        head.stop()
        syncHeadphoneStatus()
    }

    func setSimulation(_ on: Bool) {
        settings.simulation = on
        if on { startSimulation() } else { stopSimulation(); head.start() }
        syncHeadphoneStatus()
    }

    func startTracking() {
        guard !isTracking else { return }
        isTracking = true
        processor.calibrate(processor.currentQuaternion)
        pose = .zero
        targetGimbal = .zero
        if link.phase == .ready {
            link.sendCritical(GimbalCommand.mode(.follow))
            log.add("已设置云台为跟随模式，头追开启", level: .ok)
        } else {
            log.add("头追已开启（当前无相机链路，指令将不会发出；可开启模拟模式查看效果）", level: .warn)
        }
    }

    func stopTracking() {
        guard isTracking else { return }
        isTracking = false
        if link.phase == .ready { link.stopGimbal() }
        log.add("头追已关闭，云台停止")
    }

    func recenter() {
        processor.calibrate(processor.currentQuaternion)
        pose = .zero
        targetGimbal = .zero
        lastTarget = .zero
        if link.phase == .ready { link.recenter() }
        log.add("已校准正前方 / 云台回中", level: .ok)
    }

    // MARK: 数据处理
    private func handle(_ motion: CMDeviceMotion) {
        guard !settings.simulation else { return }
        let q = Quat(motion.attitude.quaternion)
        let result = processor.process(quaternion: q,
                                       rotationRate: motion.rotationRate,
                                       timestamp: motion.timestamp)
        publish(result)
    }

    private func publish(_ result: HeadPose) {
        pose = result
        guard isTracking else { return }
        // Hold 时显式把 04/01 流拉回中位，否则泵会持续用上一次的转速转动
        if settings.hold { link.holdGimbal(); return }

        let minInterval = 1.0 / max(5, settings.outputHz)
        let now = Date()
        guard now.timeIntervalSince(lastCommand) >= minInterval else { return }
        lastCommand = now

        // 云台控制走真机验证的 04/01 摇杆 PWM 连续流（中位 1024，363...1685）。
        // 该通道是「转速」语义：偏离中位越远转得越快，因此用头姿偏角/角速度映射。
        let span = 661.0            // 1685 - 1024 == 1024 - 363
        let gain = settings.sensitivity
        let pitchBoost = settings.pitchGain
        var yawPWM = 1024.0
        var pitchPWM = 1024.0
        var target: GimbalState

        switch settings.controlMode {
        case .angle:
            let yaw = Angle.clamp(result.yaw, -settings.panWindow, settings.panWindow)
            let pitch = Angle.clamp(result.pitch, -settings.tiltWindow, settings.tiltWindow)
            let yawSafe = Pocket4P.limits.clampPan(yaw)
            let pitchSafe = Pocket4P.limits.clampTilt(pitch)
            // 04/01 摇杆 yaw 通道的正向 = 云台右转，而头部 euler.yaw 正向 = 头左转；
            // 实机实测「头左摆、云台右走」，故在协议出口做默认镜像，保证头与镜头同向。
            yawPWM = 1024 - Angle.clamp(yawSafe / settings.panWindow * span * gain, -span, span)
            // 点头幅度天然只有转头的 ~60%，用俯仰增益单独补偿，避免俯仰发木。
            pitchPWM = 1024 + Angle.clamp(pitchSafe / settings.tiltWindow * span * gain * pitchBoost,
                                          -span, span)
            target = GimbalState(pitch: pitchSafe, roll: 0, yaw: yawSafe)

        case .speed:
            let yawRate = Angle.degrees(result.rateYaw) * gain
            let pitchRate = Angle.degrees(result.ratePitch) * gain
            yawPWM = 1024 - Angle.clamp(yawRate * 6.0, -span, span)
            pitchPWM = 1024 + Angle.clamp(pitchRate * 6.0 * pitchBoost, -span, span)
            target = GimbalState(pitch: pitchRate, roll: 0, yaw: yawRate) // 显示的是转速指令
        }

        // 方向反转只在此处做一次（处理器里不再应用），开关语义 = 在已修正的默认方向上再反转。
        if settings.invertYaw { yawPWM = 2048 - yawPWM }
        if settings.invertPitch { pitchPWM = 2048 - pitchPWM }

        lastTarget = target
        lastTargetTime = now
        targetGimbal = target
        link.setGimbal(pitch: Int(pitchPWM.rounded()), yaw: Int(yawPWM.rounded()))
        countCommand()
    }

    private func countCommand() {
        commandCounter += 1
        let elapsed = Date().timeIntervalSince(hzWindowStart)
        if elapsed >= 1.0 {
            commandHz = Double(commandCounter) / elapsed
            commandCounter = 0
            hzWindowStart = Date()
        }
    }

    private func syncHeadphoneStatus() {
        isHeadphoneRunning = settings.simulation || head.running
        headphoneStatus = settings.simulation ? "模拟姿态源" : head.statusText
    }

    // MARK: 模拟姿态源（无 AirPods / 无相机也能演示头追显示）
    private func startSimulation() {
        stopSimulation()
        simStart = Date()
        simTimer = Timer.scheduledTimer(withTimeInterval: 1.0/60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.simTick() }
        }
        log.add("已开启模拟姿态源（正弦头部摆动）", level: .ok)
    }

    private func stopSimulation() {
        simTimer?.invalidate()
        simTimer = nil
    }

    private func simTick() {
        let t = Date().timeIntervalSince(simStart)
        let yaw = sin(t * 0.55) * 28 + sin(t * 0.13) * 8
        let pitch = sin(t * 0.37 + 1.1) * 12
        let result = processor.processSimulated(yawDeg: yaw, pitchDeg: pitch, timestamp: t)
        publish(result)
    }
}
