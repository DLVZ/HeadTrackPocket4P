import SwiftUI

struct ControlPanel: View {
    @EnvironmentObject var engine: HeadTrackEngine
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var link: PocketLink

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("头追控制", systemImage: "dial.medium").font(.headline)

            HStack(spacing: 10) {
                Button {
                    if engine.isTracking { engine.stopTracking() } else { engine.startTracking() }
                } label: {
                    Label(engine.isTracking ? "关闭头追" : "开启头追",
                          systemImage: engine.isTracking ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(engine.isTracking ? .red : .accentColor)

                Button {
                    engine.recenter()
                } label: {
                    Label("校准 / 回中", systemImage: "scope")
                }
                .buttonStyle(.bordered)
            }

            Picker("控制模式", selection: $settings.controlMode) {
                ForEach(ControlMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Text(settings.controlMode.hint).font(.caption2).foregroundStyle(.secondary)

            Divider()

            Text(SettingsStore.ergonomicHint)
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Group {
                SliderRow(title: "灵敏度（总增益）", value: $settings.sensitivity, range: 0.3...3.0,
                          format: "%.2f ×")
                SliderRow(title: "俯仰增益", value: $settings.pitchGain, range: 0.5...2.5,
                          format: "%.2f ×")
                SliderRow(title: "死区", value: $settings.deadzone, range: 0...6,
                          format: "%.1f °")
                SliderRow(title: "平滑（时间常数）", value: $settings.smoothing, range: 0.02...0.5,
                          format: "%.2f s")
                SliderRow(title: "偏航满量程（转头舒适角）", value: $settings.panWindow, range: 15...60,
                          format: "±%.0f °")
                SliderRow(title: "俯仰满量程（点头舒适角）", value: $settings.tiltWindow, range: 8...35,
                          format: "±%.0f °")
                SliderRow(title: "指令频率上限", value: $settings.outputHz, range: 5...40,
                          format: "%.0f Hz")
            }

            Divider()

            Toggle("模拟姿态源（无硬件演示）", isOn: Binding(
                get: { settings.simulation },
                set: { engine.setSimulation($0) }
            ))
            Toggle("临时锁定云台 (Hold)", isOn: $settings.hold)
            Toggle("反转偏航（默认已修正为头镜同向）", isOn: $settings.invertYaw)
            Toggle("反转俯仰", isOn: $settings.invertPitch)

            HStack {
                Button("重置参数") { settings.reset() }.buttonStyle(.bordered)
                Spacer()
                Text("链路：\(link.phase.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .card()
    }
}

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text(String(format: format, value))
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
        }
    }
}
