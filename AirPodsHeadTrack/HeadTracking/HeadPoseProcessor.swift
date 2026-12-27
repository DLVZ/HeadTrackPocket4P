import Foundation
import CoreMotion

/// 带迟滞的死区滤波器（每轴独立状态）
private struct DeadzoneFilter {
    var active = false

    mutating func apply(_ v: Double, threshold: Double) -> Double {
        let a = abs(v)
        // 迟滞随死区缩放：死区小时不能再用固定 1° 的门槛，否则俯仰起始会很迟钝
        let hysteresis = max(0.4, threshold * 0.5)
        if !active && a > threshold + hysteresis { active = true }
        if active && a < max(0.3, threshold * 0.5) { active = false }
        guard active, threshold > 0 else { return active ? v : 0 }

        // 平滑过渡，避免死区边界处跳变
        let ramp = max(0.8, threshold)
        let x = min(1.0, max(0.0, (a - threshold) / ramp))
        let shaped = x * x * (3 - 2 * x)
        return copysign(shaped * max(0, a - threshold), v)
    }
}

/// 把 AirPods 的原始四元数变成可直接驱动云台的干净角度。
/// 处理链：相对四元数 → 欧拉角 → 死区/迟滞 → 漂移偏置消除 → 低通平滑 → 增益/反向 → 安全窗口限位。
final class HeadPoseProcessor {
    let settings: SettingsStore

    private var reference: Quat?
    private var lastTimestamp: TimeInterval?
    private var filteredYaw = 0.0
    private var filteredPitch = 0.0
    private var filteredRoll = 0.0
    private var biasYaw = 0.0
    private var biasPitch = 0.0
    private var dzYaw = DeadzoneFilter()
    private var dzPitch = DeadzoneFilter()
    private var dzRoll = DeadzoneFilter()
    private var latestQuaternion: Quat = .identity

    var isCalibrated: Bool { reference != nil }
    var currentQuaternion: Quat { latestQuaternion }

    init(settings: SettingsStore) { self.settings = settings }

    /// 回中 / 校准：把当前头姿设为"正前方"
    func calibrate(_ q: Quat) {
        latestQuaternion = q.normalized()
        reference = latestQuaternion
        filteredYaw = 0; filteredPitch = 0; filteredRoll = 0
        biasYaw = 0; biasPitch = 0
        dzYaw = DeadzoneFilter(); dzPitch = DeadzoneFilter(); dzRoll = DeadzoneFilter()
        lastTimestamp = nil
    }

    func resetCalibration() { reference = nil }

    func process(quaternion q: Quat,
                 rotationRate rate: CMRotationRate?,
                 timestamp: TimeInterval) -> HeadPose {
        let qn = q.normalized()
        latestQuaternion = qn
        if reference == nil { calibrate(qn) }

        let dt: TimeInterval
        if let last = lastTimestamp, timestamp > last, timestamp - last < 1.0 {
            dt = timestamp - last
        } else { dt = 1.0 / 60.0 }
        lastTimestamp = timestamp

        // 相对姿态：qRel = reference⁻¹ * qCurrent
        let rel = (reference!.inverse * qn).normalized()
        let e = rel.euler
        let rawYaw   = Angle.degrees(e.yaw)
        let rawPitch = Angle.degrees(e.pitch)
        let rawRoll  = Angle.degrees(e.roll)

        // 死区（带迟滞）
        let dYaw   = dzYaw.apply(rawYaw, threshold: settings.deadzone)
        let dPitch = dzPitch.apply(rawPitch, threshold: settings.deadzone)
        let dRoll  = dzRoll.apply(rawRoll, threshold: settings.deadzone)

        let rYaw   = rate?.z ?? 0
        let rPitch = rate?.y ?? 0
        let still = abs(rYaw) < 0.12 && abs(rPitch) < 0.12

        // 漂移偏置：只在"几乎没动且接近中位"时缓慢学习，避免把故意保持的偏头姿态吃掉。
        // 判定阈值按满量程比例缩放（俯仰量程小，固定 6° 会吃掉 1/3 有效姿态）。
        let biasTau = 10.0
        let yawNear = max(2.0, settings.panWindow * 0.12)
        let pitchNear = max(1.5, settings.tiltWindow * 0.22)
        if still && abs(dYaw) < yawNear {
            biasYaw += (dYaw - biasYaw) * min(1, dt / biasTau)
        }
        if still && abs(dPitch) < pitchNear {
            biasPitch += (dPitch - biasPitch) * min(1, dt / biasTau)
        }

        // 此处只输出「干净的头部角度」，方向镜像/反转统一在 HeadTrackEngine 出口处理，
        // 避免同一反转开关被应用两次而互相抵消。
        let gain = settings.sensitivity
        let targetYaw   = Angle.clamp((dYaw - biasYaw) * gain,
                                      -settings.panWindow, settings.panWindow)
        let targetPitch = Angle.clamp((dPitch - biasPitch) * gain,
                                      -settings.tiltWindow, settings.tiltWindow)
        let targetRoll  = Angle.clamp(dRoll * gain, -15, 15)

        // 一阶低通：alpha = 1 - exp(-dt/tau)
        let tau = max(0.01, settings.smoothing)
        let alpha = 1 - exp(-dt / tau)
        filteredYaw   += (targetYaw - filteredYaw) * alpha
        filteredPitch += (targetPitch - filteredPitch) * alpha
        filteredRoll  += (targetRoll - filteredRoll) * alpha

        return HeadPose(rawYaw: rawYaw, rawPitch: rawPitch, rawRoll: rawRoll,
                        yaw: filteredYaw, pitch: filteredPitch, roll: filteredRoll,
                        rateYaw: rYaw, ratePitch: rPitch, timestamp: timestamp)
    }

    /// 模拟模式：直接给定一组"相对头姿"四元数，走完全相同的处理链
    func processSimulated(yawDeg: Double, pitchDeg: Double, timestamp: TimeInterval) -> HeadPose {
        let q = Quat.from(yawDeg: yawDeg, pitchDeg: pitchDeg)
        // 模拟源没有真实角速度，传 nil 时按"近乎静止"处理，漂移偏置仍会缓慢收敛
        return process(quaternion: q, rotationRate: nil, timestamp: timestamp)
    }
}
