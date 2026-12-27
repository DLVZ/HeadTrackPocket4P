import SwiftUI

/// 头追功能显示：把 AirPods 的相对头姿与云台目标角度可视化。
/// 中间是"头部朝向指针"，亮点是"镜头将指向的位置"，两者跟随头动实时变化。
struct HeadPoseView: View {
    @EnvironmentObject var engine: HeadTrackEngine
    @EnvironmentObject var link: PocketLink
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("头追显示", systemImage: "viewfinder").font(.headline)
                Spacer()
                if engine.isTracking {
                    HStack(spacing: 5) {
                        Circle().fill(settings.hold ? Color.orange : Color.red).frame(width: 7, height: 7)
                        Text(settings.hold ? "HOLD" : "LIVE")
                            .font(.caption2).fontWeight(.bold)
                    }
                } else {
                    Text("待机").font(.caption).foregroundStyle(.secondary)
                }
            }

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let yaw = engine.pose.yaw
                let pitch = engine.pose.pitch
                let roll = engine.pose.roll
                let dx = CGFloat(Angle.clamp(yaw / max(1, settings.panWindow), -1, 1)) * (w * 0.38)
                let dy = CGFloat(-Angle.clamp(pitch / max(1, settings.tiltWindow), -1, 1)) * (h * 0.34)

                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(uiColor: .systemBackground))
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)

                    // 参考网格
                    ForEach([0.35, 0.7, 1.0], id: \.self) { scale in
                        Circle()
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                            .frame(width: min(w, h) * scale, height: min(w, h) * scale)
                    }
                    Path { p in
                        p.move(to: CGPoint(x: w/2, y: 8)); p.addLine(to: CGPoint(x: w/2, y: h-8))
                        p.move(to: CGPoint(x: 8, y: h/2)); p.addLine(to: CGPoint(x: w-8, y: h/2))
                    }
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)

                    // 中心十字
                    Circle().stroke(Color.accentColor.opacity(0.5), lineWidth: 1.5)
                        .frame(width: 26, height: 26)

                    // 头部朝向指针（偏航决定方向，横滚决定倾斜）
                    ZStack {
                        Capsule()
                            .fill(Color.accentColor.opacity(0.85))
                            .frame(width: 4, height: 34)
                            .offset(y: -30)
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(Color.accentColor)
                    }
                    .rotationEffect(.degrees(Angle.clamp(yaw, -60, 60)))
                    .rotationEffect(.degrees(Angle.clamp(roll, -30, 30)))

                    // 镜头目标点
                    ZStack {
                        Circle().fill(Color.red.opacity(0.18)).frame(width: 34, height: 34)
                        Circle().stroke(Color.red, lineWidth: 2).frame(width: 20, height: 20)
                        Circle().fill(Color.red).frame(width: 5, height: 5)
                    }
                    .offset(x: dx, y: dy)
                    .animation(.interactiveSpring(response: 0.12, dampingFraction: 0.8), value: dx)
                    .animation(.interactiveSpring(response: 0.12, dampingFraction: 0.8), value: dy)

                    // 角标
                    VStack {
                        HStack {
                            Text("PAN 满量程 ±\(Int(settings.panWindow))°").font(.caption2.monospaced())
                            Spacer()
                            Text("TILT 满量程 ±\(Int(settings.tiltWindow))°").font(.caption2.monospaced())
                        }
                        .foregroundStyle(.secondary)
                        Spacer()
                        HStack {
                            Text("AirPods Pro 2 → Pocket 4P").font(.caption2)
                            Spacer()
                            Text(String(format: "指令 %.0f Hz", engine.commandHz)).font(.caption2.monospaced())
                        }
                        .foregroundStyle(.tertiary)
                    }
                    .padding(10)
                }
            }
            .frame(height: 240)

            HStack(spacing: 8) {
                Readout(title: "头部偏航", value: engine.pose.yaw, unit: "°")
                Readout(title: "头部俯仰", value: engine.pose.pitch, unit: "°")
                Readout(title: "云台实际 Yaw", value: link.gimbal.yaw, unit: "°")
                Readout(title: "云台实际 Pitch", value: link.gimbal.pitch, unit: "°")
            }
        }
        .card()
    }
}

private struct Readout: View {
    let title: String
    let value: Double
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text(String(format: "%+.1f%@", value, unit))
                .font(.system(.subheadline, design: .monospaced))
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
