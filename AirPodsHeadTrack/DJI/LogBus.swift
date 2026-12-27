import Foundation
import SwiftUI

struct LogLine: Identifiable, Hashable {
    let id = UUID()
    let time: Date
    let level: Level
    let text: String

    enum Level: String {
        case info = "INFO"
        case ok = "OK"
        case warn = "WARN"
        case err = "ERR"

        var color: Color {
            switch self {
            case .info: return .secondary
            case .ok: return .green
            case .warn: return .orange
            case .err: return .red
            }
        }
    }
}

/// 全局日志总线：协议层、算法层、UI 共用。所有写入都会切回主线程。
final class LogBus: ObservableObject {
    @Published private(set) var lines: [LogLine] = []
    private let maxLines = 300

    func add(_ text: String, level: LogLine.Level = .info) {
        if Thread.isMainThread { append(text, level: level) }
        else { DispatchQueue.main.async { [weak self] in self?.append(text, level: level) } }
    }

    func clear() {
        if Thread.isMainThread { lines.removeAll() }
        else { DispatchQueue.main.async { [weak self] in self?.lines.removeAll() } }
    }

    private func append(_ text: String, level: LogLine.Level) {
        lines.append(LogLine(time: Date(), level: level, text: text))
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
    }
}
