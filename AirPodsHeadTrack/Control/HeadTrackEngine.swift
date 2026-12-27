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
        guard isTracking, !settings.hold else { return }

        let minInterval = 1.0 / max(5, settings.outputHz)
        let now = Date()
        guard now.timeIntervalSince(lastCommand) >= minInterval else { return }
        lastCommand = now

        var target: GimbalState
        var frame: [UInt8]

        switch settings.controlMode {
        case .angle:
            let yaw = Angle.clamp(result.yaw, -settings.panWindow, settings.panWindow)
            let pitch = Angle.clamp(result.pitch, -settings.tiltWindow, settings.tiltWindow)
            // 再按 Pocket 4P 的物理可控范围做二次保护
            let yawSafe = Pocket4P.limits.clampPan(yaw)
            let pitchSafe = Pocket4P.limits.clampTilt(pitch)
            let dt = max(0.016, now.timeIntervalSince(lastTargetTime))
            let travel = max(abs(yawSafe - lastTarget.yaw), abs(pitchSafe - lastTarget.pitch))
            let speed = Angle.clamp(travel / dt * 1.2, 10, Pocket4P.limits.maxControlSpeed)
            frame = GimbalCommand.angle(pitch: pitchSafe, roll: 0, yaw: yawSafe, speed: speed)
            target = GimbalState(pitch: pitchSafe, roll: 0, yaw: yawSafe)

        case .speed:
            let yawSpeed = Angle.clamp(Angle.degrees(result.rateYaw) * settings.sensitivity,
                                       -Pocket4P.limits.maxControlSpeed,
                                       Pocket4P.limits.maxControlSpeed)
            let pitchSpeed = Angle.clamp(Angle.degrees(result.ratePitch) * settings.sensitivity,
                                         -Pocket4P.limits.maxControlSpeed,
                                         Pocket4P.limits.maxControlSpeed)
            frame = GimbalCommand.speed(pitch: pitchSpeed, roll: 0, yaw: yawSpeed)
            target = GimbalState(pitch: yawSpeed, roll: 0, yaw: yawSpeed) // 速度模式下显示的是"速度指令"
        }

        lastTarget = target
        lastTargetTime = now
        targetGimbal = target
        link.send(frame)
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
