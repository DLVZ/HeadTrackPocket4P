import SwiftUI

struct LogView: View {
    @EnvironmentObject var log: LogBus

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("事件日志", systemImage: "terminal").font(.headline)
                Spacer()
                Button("清空") { log.clear() }.font(.caption)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(log.lines) { line in
                        HStack(alignment: .top, spacing: 6) {
                            Text(line.time, format: .dateTime.hour().minute().second())
                                .font(.caption2.monospaced()).foregroundStyle(.tertiary)
                            Text(line.level.rawValue)
                                .font(.caption2.monospaced()).fontWeight(.bold)
                                .foregroundStyle(line.level.color)
                                .frame(width: 34, alignment: .leading)
                            Text(line.text).font(.caption2.monospaced())
                                .foregroundStyle(line.level == .err ? Color.red : Color.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 150)
        }
        .card()
    }
}
