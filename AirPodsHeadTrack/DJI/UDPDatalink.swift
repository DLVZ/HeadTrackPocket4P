import Foundation
import Network

/// 相机热点内的 UDP DUML 通道（Pocket 3 实测 192.168.2.1:9004）。
/// Pocket 3 的 UDP 层还包含序号/ACK 窗口与 camera-session 注册；
/// 这里实现为「尽力而为」的发送 + 流式接收，4P 的完整握手请见 docs/协议与实现说明.md。
final class UDPDatalink: NSObject, ObservableObject, DUMLTransport {

    enum State: String { case idle, preparing, ready, failed }

    @Published private(set) var state: State = .idle
    @Published private(set) var sentFrames = 0
    @Published private(set) var receivedFrames = 0

    var onMessage: ((DUMLMessage) -> Void)?
    var onError: ((String) -> Void)?
    var isReady: Bool { state == .ready }

    let log: LogBus

    private var connection: NWConnection?
    private let parser = DUMLStreamParser()
    private let queue = DispatchQueue(label: "dji.duml.udp", qos: .userInitiated)
    private let sendLock = NSLock()
    private var lastSendTime = Date.distantPast
    private let minSendInterval: TimeInterval = 1.0 / 40.0   // 最高 40Hz 的保护阈值

    init(log: LogBus) {
        self.log = log
        super.init()
    }

    func connect(host: String = Pocket4P.cameraHost, port: UInt16 = Pocket4P.udpDUMLPort) {
        disconnect()
        guard let ipv4 = IPv4Address(host), let nwPort = NWEndpoint.Port(rawValue: port) else {
            log.add("非法的相机地址 \(host):\(port)", level: .err)
            state = .failed
            return
        }
        let endpoint = NWEndpoint.hostPort(host: .ipv4(ipv4), port: nwPort)
        let c = NWConnection(to: endpoint, using: .udp)
        state = .preparing
        c.stateUpdateHandler = { [weak self] newState in
            DispatchQueue.main.async {
                guard let self else { return }
                switch newState {
                case .ready:
                    self.state = .ready
                    self.log.add("UDP 数据链路就绪 \(host):\(port)", level: .ok)
                case .failed(let e):
                    self.state = .failed
                    self.log.add("UDP 链路失败：\(e)", level: .err)
                    self.onError?("\(e)")
                case .cancelled:
                    self.state = .idle
                default:
                    break
                }
            }
        }
        connection = c
        c.start(queue: queue)
        receiveLoop(c)
        log.add("正在建立 UDP 数据链路 \(host):\(port) …")
    }

    func disconnect() {
        connection?.cancel()
        connection = nil
        parser.reset()
        state = .idle
    }

    private func receiveLoop(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let messages = self.parser.feed([UInt8](data))
                if !messages.isEmpty {
                    DispatchQueue.main.async {
                        self.receivedFrames += messages.count
                        messages.forEach { self.onMessage?($0) }
                    }
                }
            }
            if error == nil { self.receiveLoop(c) }
            else if let e = error { self.log.add("UDP 接收错误：\(e)", level: .warn) }
        }
    }

    func send(_ frame: [UInt8]) {
        guard isReady, let c = connection else { return }
        sendLock.lock()
        let now = Date()
        guard now.timeIntervalSince(lastSendTime) >= minSendInterval else {
            sendLock.unlock(); return
        }
        lastSendTime = now
        sendLock.unlock()

        c.send(content: Data(frame), completion: .contentProcessed { [weak self] error in
            if let e = error { self?.log.add("UDP 发送失败：\(e)", level: .warn) }
        })
        DispatchQueue.main.async { self.sentFrames += 1 }
    }

    /// 强制发送（用于配对、回中、停止等关键帧，绕过节流）
    func sendCritical(_ frame: [UInt8]) {
        guard isReady, let c = connection else { return }
        c.send(content: Data(frame), completion: .contentProcessed { [weak self] error in
            if let e = error { self?.log.add("关键帧发送失败：\(e)", level: .warn) }
        })
        DispatchQueue.main.async { self.sentFrames += 1 }
    }
}
