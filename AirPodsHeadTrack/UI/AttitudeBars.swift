import SwiftUI

struct AttitudeBars: View {
    @EnvironmentObject var engine: HeadTrackEngine
    @EnvironmentObject var link: PocketLink
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("姿态通道", systemImage: "slider.horizontal.3").font(.headline)
            AttitudeBar(title: "偏航 Yaw", raw: engine.pose.rawYaw,
                        filtered: engine.pose.yaw, range: settings.panWindow,
                        actual: link.gimbal.yaw, command: engine.targetGimbal.yaw)
            AttitudeBar(title: "俯仰 Pitch", raw: engine.pose.rawPitch,
                        filtered: engine.pose.pitch, range: settings.tiltWindow,
                        actual: link.gimbal.pitch, command: engine.targetGimbal.pitch)
            AttitudeBar(title: "横滚 Roll", raw: engine.pose.rawRoll,
                        filtered: engine.pose.roll, range: 15,
                        actual: link.gimbal.roll, command: engine.targetGimbal.roll)
            Text("灰点＝原始姿态，彩色条＝死区/平滑/限位后的输出，竖线＝云台实际回传角度")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .card()
    }
}

private struct AttitudeBar: View {
    let title: String
    let raw: Double
    let filtered: Double
    let range: Double
    let actual: Double
    let command: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.caption).fontWeight(.medium)
                Spacer()
                Text(String(format: "目标 %+.1f°  |  实际 %+.1f°", command, actual))
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                let half = geo.size.width / 2
                let r = max(1, range)
                let fx = CGFloat(Angle.clamp(filtered / r, -1, 1)) * half
                let rx = CGFloat(Angle.clamp(raw / r, -1, 1)) * half
                let ax = CGFloat(Angle.clamp(actual / r, -1, 1)) * half
                ZStack {
                    Capsule().fill(Color(uiColor: .tertiarySystemFill)).frame(height: 10)
                    // 中位到目标值的填充
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.55))
                        .frame(width: abs(fx), height: 10)
                        .offset(x: fx / 2)
                    // 中位刻度
                    Rectangle().fill(Color.primary.opacity(0.35)).frame(width: 2, height: 16)
                    // 云台实际角度
                    Rectangle().fill(Color.green.opacity(0.9)).frame(width: 2, height: 16)
                        .offset(x: ax)
                    // 原始姿态
                    Circle().fill(Color.gray).frame(width: 7, height: 7).offset(x: rx)
                    // 处理后指针
                    Circle().fill(Color.accentColor).frame(width: 11, height: 11).offset(x: fx)
                }
            }
            .frame(height: 18)
        }
    }
}
