import SwiftUI

// MARK: - 通用卡片样式
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

struct StatusPill: View {
    let title: String
    let value: String
    let ok: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                Circle().fill(ok ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(value).font(.caption).fontWeight(.semibold).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color(uiColor: .tertiarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct StatusPanel: View {
    @EnvironmentObject var link: PocketLink
    @EnvironmentObject var engine: HeadTrackEngine
    @EnvironmentObject var log: LogBus

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("连接状态", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.headline)
                Spacer()
                Text(link.phase.rawValue)
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundStyle(link.phase == .ready ? .green : .orange)
            }

            HStack(spacing: 8) {
                StatusPill(title: "AirPods 姿态",
                           value: engine.isHeadphoneRunning ? engine.headphoneStatus : "未启动",
                           ok: engine.isHeadphoneRunning)
                StatusPill(title: "蓝牙 / 热点",
                           value: link.ble.state.rawValue,
                           ok: link.ble.isReady)
                StatusPill(title: "DUML 链路",
                           value: link.udp.state.rawValue,
                           ok: link.udp.isReady)
            }

            Text(link.phaseDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    link.scan()
                } label: {
                    Label("扫描相机", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    engine.startHeadphones()
                } label: {
                    Label("启动耳机姿态", systemImage: "airpodspro")
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    engine.stopTracking()
                    engine.stopHeadphones()
                    link.disconnect()
                } label: {
                    Label("断开", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
            }

            if !link.ble.devices.isEmpty {
                Divider()
                Text("发现的相机").font(.caption).foregroundStyle(.secondary)
                ForEach(link.ble.devices) { device in
                    Button {
                        link.connect(device)
                    } label: {
                        HStack {
                            Image(systemName: "camera.fill")
                            Text(device.name).font(.subheadline)
                            Spacer()
                            Text("\(device.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()
            Text("手动直连（免费签名 / 无 HotspotConfiguration 授权时必用）")
                .font(.caption).foregroundStyle(.secondary)
            Text("先在 系统设置 → Wi-Fi 连上相机热点，再回来点下面的按钮；热点名称/密码可选填，仅作凭据记录。")
                .font(.caption2).foregroundStyle(.tertiary)
            HStack {
                TextField("相机热点 SSID（可选）", text: $link.manualSSID)
                    .textFieldStyle(.roundedBorder)
                TextField("密码（可选）", text: $link.manualPassword)
                    .textFieldStyle(.roundedBorder)
            }
            Button("已在设置中连上热点 · 直接建立链路") { link.connectManually() }
                .buttonStyle(.bordered)
        }
        .card()
    }
}
