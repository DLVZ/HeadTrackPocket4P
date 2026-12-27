import SwiftUI

struct ContentView: View {
    @EnvironmentObject var log: LogBus
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var link: PocketLink
    @EnvironmentObject var engine: HeadTrackEngine

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Text("用 AirPods Pro 2 的头部姿态驱动 Osmo Pocket 4P 云台")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    StatusPanel()
                    HeadPoseView()
                    AttitudeBars()
                    ControlPanel()
                    LogView()

                    Text("第三方实验性软件，非 DJI 官方产品。DUML 协议来自公开逆向工程成果，\nOsmo Pocket 4P 的兼容性需以实机抓包验证；请让云台周围保持空旷。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.leading)
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                // iPad / 大屏横屏时限制内容宽度并居中，避免控件被拉得过宽；
                // iPhone 上 780pt 大于屏宽，布局不变。分屏 / Slide Over 亦自适应。
                .frame(maxWidth: 780)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("头追 · Pocket 4P")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if engine.isHeadphoneRunning { engine.stopHeadphones() }
                        else { engine.startHeadphones() }
                    } label: {
                        Image(systemName: engine.isHeadphoneRunning ? "pause.circle" : "play.circle")
                    }
                }
            }
        }
    }
}
