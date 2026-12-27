import Foundation
import NetworkExtension

/// Result 的 Failure 必须遵循 Error，不能直接用 String。
enum HotspotError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

/// 通过 NEHotspotConfiguration 让 iPhone 加入 Pocket 的 Wi-Fi 热点。
/// 需要 com.apple.developer.networking.HotspotConfiguration 授权（见 README）。
final class HotspotJoiner {
    let log: LogBus

    init(log: LogBus) { self.log = log }

    func join(ssid: String, password: String?, completion: @escaping (Result<Void, HotspotError>) -> Void) {
        guard !ssid.isEmpty else {
            completion(.failure(.message("Wi-Fi SSID 为空"))); return
        }
        let config: NEHotspotConfiguration
        if let pw = password, !pw.isEmpty {
            config = NEHotspotConfiguration(ssid: ssid, passphrase: pw, isWEP: false)
        } else {
            config = NEHotspotConfiguration(ssid: ssid)
        }
        config.joinOnce = false

        log.add("正在加入相机热点 \(ssid) …")
        NEHotspotConfigurationManager.shared.apply(config) { [weak self] error in
            DispatchQueue.main.async {
                if let e = error {
                    // 已经连上该热点时，系统也会返回错误，这里视为成功
                    if e.localizedDescription.localizedCaseInsensitiveContains("already") {
                        self?.log.add("已处于该热点网络", level: .ok)
                        completion(.success(()))
                    } else {
                        self?.log.add("加入热点失败：\(e.localizedDescription)", level: .err)
                        completion(.failure(.message(e.localizedDescription)))
                    }
                } else {
                    self?.log.add("已加入相机热点", level: .ok)
                    completion(.success(()))
                }
            }
        }
    }
}
