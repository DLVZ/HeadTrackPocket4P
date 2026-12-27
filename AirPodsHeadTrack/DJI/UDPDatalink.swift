import Foundation
import Network
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - 真机验证的 UDP 传输层常量
//
// 来源：Pocket3Direct-iOS (MIT, 冻结的 Pocket3GimbalTest v0.14.3 端口)
// 与 OpenPocketCine DUML-over-UDP 协议文档（含 Pocket 4 Pro RVI 抓包）。
//
// 关键点：9004 端口上每个 DUML 帧都必须包在「8 字节传输头 + 12 字节路由头」
// 里，且会话必须先完成 TCP/7001 poke → UDP 握手 → 注册订阅 → 04/50 心跳确认，
// 之后还要有 1Hz 心跳 / 保活与 4Hz ACK 泵，否则相机会静默丢弃所有裸 DUML 帧。
private enum DL {
    static let cameraIP = "192.168.2.1"
    static let udpPort: UInt16 = 9004
    static let tcpPokePort: UInt16 = 7001

    static let neutral = 1024
    static let minPWM = 363
    static let maxPWM = 1685

    static let appPresence: [UInt8] =
        [0x17, 0x00, 0x46, 0x23, 0x7C, 0x41, 0x50, 0x50, 0, 0, 0, 0, 0x02]
    static let gimbalHeartbeat: [UInt8] = [0x01, 0x04, 0x05]
    static let gimbalInit: [UInt8] = [0x05, 0xFF, 0xFF, 0xFF, 0xFF]
    static let recenterPayload: [UInt8] = [0xFE, 0x08]

    /// 40 字节 UDP 握手载荷，前两字节会被替换为随机 baseSeq
    static let handshake: [UInt8] = [
        0x00, 0x00, 0x64, 0x00, 0x64, 0x00, 0xC0, 0x05, 0x14, 0x00, 0x00, 0x64, 0x00, 0x00,
        0x01, 0x90, 0x01, 0xC0, 0x05, 0x14, 0x00, 0x00, 0x64, 0x00, 0x14, 0x00, 0x64, 0x00,
        0xC0, 0x05, 0x14, 0x00, 0x00, 0x64, 0x00, 0x01, 0x01, 0x04, 0x01, 0x02
    ]

    /// 00/81 APP device-info 注册载荷
    static var appDeviceInfo: [UInt8] {
        var o: [UInt8] = [0x00, 0x41, 0x50, 0x50]
        o += [UInt8](repeating: 0, count: 37)
        o.append(0x02)
        o += [UInt8](repeating: 0, count: 8)
        o += [0x02, 0x08]
        o += [UInt8](repeating: 0, count: 10)
        return o
    }

    static let defaultIdentifier = "284ae5b8d76b3375a04a6417ad71bea3"
}

// MARK: - 本机 Wi-Fi IPv4 与候选网关
//
// Pocket 3 用 192.168.2.1，但 4P 的网段尚无抓包确认。这里从 en* 接口读本机
// IPv4 推断网关，再叠加常见候选，避免把 192.168.2.1 写死导致「握手无回包」。
private func wifiIPv4Addresses() -> [String] {
    var out: [String] = []
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let head else { return out }
    defer { freeifaddrs(head) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = head
    while let cur = cursor {
        defer { cursor = cur.pointee.ifa_next }
        let name = String(cString: cur.pointee.ifa_name)
        guard name.hasPrefix("en"),
              (cur.pointee.ifa_flags & UInt32(IFF_UP)) != 0,
              let addr = cur.pointee.ifa_addr,
              Int32(addr.pointee.sa_family) == AF_INET else { continue }
        var sin = sockaddr_in()
        withUnsafeMutableBytes(of: &sin) { dst in
            dst.copyBytes(from: UnsafeRawBufferPointer(start: UnsafeRawPointer(addr),
                                                       count: MemoryLayout<sockaddr_in>.size))
        }
        let octets = withUnsafeBytes(of: &sin.sin_addr) { Array($0.prefix(4)) }
        let ip = octets.map(String.init).joined(separator: ".")
        if !ip.hasPrefix("169.254") && ip != "127.0.0.1" { out.append(ip) }
    }
    return out
}

private func candidateGateways() -> [String] {
    var list: [String] = []
    for ip in wifiIPv4Addresses() {
        let p = ip.split(separator: ".").map(String.init)
        if p.count == 4 { list.append("\(p[0]).\(p[1]).\(p[2]).1") }
    }
    list += ["192.168.2.1", "192.168.0.1", "192.168.1.1", "10.0.0.1", "172.16.0.1"]
    var seen = Set<String>()
    return list.filter { seen.insert($0).inserted }
}

// MARK: - CRC（与真机验证实现一致：反射多项式 + 未反射初值）
private func candidatePorts(preferred: UInt16) -> [UInt16] {
    var list: [UInt16] = [preferred, 9004, 6001, 60000]
    var seen = Set<UInt16>()
    return list.filter { seen.insert($0).inserted }
}
private enum RefCRC {
    static func crc8(_ data: [UInt8]) -> UInt8 {
        var crc: UInt8 = 0x77
        for byte in data {
            crc ^= byte
            for _ in 0..<8 {
                if crc & 0x01 != 0 { crc = (crc >> 1) ^ 0x8C }
                else { crc >>= 1 }
            }
        }
        return crc
    }

    static func crc16(_ data: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0x3692
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if crc & 0x0001 != 0 { crc = (crc >> 1) ^ 0x8408 }
                else { crc >>= 1 }
            }
        }
        return crc
    }
}

/// 按 DUML v1 帧格式构造（id 小端，与相机端解析一致）
private func refDumlFrame(target: UInt16, id: UInt16, type: UInt32, payload: [UInt8]) -> [UInt8] {
    var b: [UInt8] = [0x55, UInt8(13 + payload.count), 0x04]
    b.append(RefCRC.crc8(b))
    b.append(UInt8(target & 0xFF)); b.append(UInt8((target >> 8) & 0xFF))
    b.append(UInt8(id & 0xFF)); b.append(UInt8((id >> 8) & 0xFF))
    b.append(UInt8(type & 0xFF))
    b.append(UInt8((type >> 8) & 0xFF))
    b.append(UInt8((type >> 16) & 0xFF))
    b.append(contentsOf: payload)
    let crc = RefCRC.crc16(b)
    b.append(UInt8(crc & 0xFF)); b.append(UInt8((crc >> 8) & 0xFF))
    return b
}

// MARK: - NWConnection UDP 管道（强制走 Wi-Fi 接口）
private final class UdpPipe {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "headtrack.udp.pipe")
    private let lock = NSLock()
    private let log: (String) -> Void
    private var incoming: [Data] = []
    private var stopped = false
    private var ready = false
    private var failureText: String?

    var isUsable: Bool {
        lock.lock(); defer { lock.unlock() }
        return ready && !stopped
    }

    init(host: String, port: UInt16, log: @escaping (String) -> Void) {
        self.log = log
        let parameters = NWParameters.udp
        parameters.requiredInterfaceType = .wifi
        self.connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!,
            using: parameters
        )
    }

    func start(timeout: TimeInterval) throws {
        let sem = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock(); self.ready = true; self.lock.unlock()
                sem.signal()
            case .failed(let e):
                self.lock.lock(); self.failureText = e.localizedDescription; self.stopped = true; self.lock.unlock()
                sem.signal()
            case .cancelled:
                self.lock.lock(); self.stopped = true; self.lock.unlock()
                sem.signal()
            default: break
            }
        }
        connection.start(queue: queue)
        let result = sem.wait(timeout: .now() + timeout)
        guard result == .success else {
            connection.cancel()
            throw DatalinkError.network("UDP 未在 \(String(format: "%.0f", timeout)) 秒内就绪")
        }
        lock.lock(); let ok = ready && !stopped; let failure = failureText; lock.unlock()
        guard ok else { throw DatalinkError.network(failure ?? "UDP 连接失败") }
        scheduleReceive()
    }

    func send(_ data: Data) -> Bool {
        lock.lock(); let can = ready && !stopped; lock.unlock()
        guard can else { return false }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            self.lock.lock(); let tearingDown = self.stopped; self.lock.unlock()
            if !tearingDown { self.log("UDP 发送错误：\(error.localizedDescription)") }
        })
        return true
    }

    func drain() -> [Data] {
        lock.lock(); defer { lock.unlock() }
        guard !incoming.isEmpty else { return [] }
        let batch = incoming
        incoming.removeAll(keepingCapacity: true)
        return batch
    }

    func stop() {
        lock.lock(); stopped = true; ready = false; incoming.removeAll(); lock.unlock()
        connection.cancel()
    }

    private func scheduleReceive() {
        connection.receiveMessage { [weak self] content, _, _, error in
            guard let self else { return }
            if let content, !content.isEmpty {
                self.lock.lock()
                if !self.stopped { self.incoming.append(content) }
                self.lock.unlock()
            }
            self.lock.lock(); let keepGoing = !self.stopped && error == nil; self.lock.unlock()
            if let error { self.log("UDP 接收错误：\(error.localizedDescription)") }
            if keepGoing { self.scheduleReceive() }
        }
    }
}

private enum DatalinkError: Error, CustomStringConvertible {
    case network(String)
    var description: String {
        switch self { case .network(let t): return t }
    }
}

// MARK: - DUML over UDP 传输层（序号 / ACK 窗口 / 路由头）
private final class DumlSessionTransport {
    private let log: (String) -> Void
    private let port: UInt16
    private let lock = NSLock()
    private var pipe: UdpPipe?

    private(set) var sessionId = 0
    private(set) var baseSeq = 0
    private(set) var cameraChannel = 0
    private(set) var udpSeq = 0
    private(set) var dumlSeq = 0xA000
    private(set) var cmdCounter = 0
    private(set) var lastHandshakeAttemptCount = 0
    private(set) var rxType2Seq = 0
    private(set) var rxType3Seq = 0
    private(set) var peerAckedTxSeq = 0
    private(set) var lastTxSeq = 0
    private(set) var inboundDatagramCount = 0
    private(set) var rejectedDatagramCount = 0
    private(set) var rawInboundDatagramCount = 0
    private(set) var firstInboundHex = ""
    private var pendingRaw: [Data] = []
    private var seenType2 = false
    private var seenType3 = false

    var isOpen: Bool { pipe?.isUsable ?? false }

    init(log: @escaping (String) -> Void, port: UInt16 = DL.udpPort) {
        self.log = log
        self.port = port
    }

    func open(ip: String) throws {
        close()
        sessionId = Int.random(in: 0x1000..<0xFFFE)
        baseSeq = Int.random(in: 0x1000..<0xF000) & 0xFFF8
        cameraChannel = baseSeq
        udpSeq = 0
        dumlSeq = 0xA000
        cmdCounter = 0
        lastHandshakeAttemptCount = 0
        rxType2Seq = baseSeq
        rxType3Seq = baseSeq
        peerAckedTxSeq = baseSeq
        lastTxSeq = baseSeq
        seenType2 = false
        seenType3 = false
        inboundDatagramCount = 0
        rejectedDatagramCount = 0
        rawInboundDatagramCount = 0
        firstInboundHex = ""
        pendingRaw.removeAll(keepingCapacity: true)
        let p = UdpPipe(host: ip, port: port, log: log)
        pipe = p
        // 留时间给「本地网络」权限弹窗
        try p.start(timeout: 10.0)
    }

    func close() {
        pipe?.stop()
        pipe = nil
    }

    /// 握手阶段读取「未经过 sessionId 过滤」的原始入站包。
    ///
    /// Pocket 3 的回包里 session id 与本地一致，严格过滤没问题；但 4P 有可能
    /// 在握手回包里放自己分配的会话号。若继续严格过滤，就会把回包全部丢掉，
    /// 表现成「握手无回包」——其实相机回了。这里宽松收包并采用远端会话号。
    func handshake(payload: Data, attempts: Int = 20) -> Data? {
        lastHandshakeAttemptCount = 0
        for i in 0..<attempts {
            guard isOpen else { return nil }
            lastHandshakeAttemptCount = i + 1
            sendRaw(pktType: 0x00, payload: payload)
            let deadline = DispatchTime.now().uptimeNanoseconds + 350_000_000
            var reply: Data?
            while DispatchTime.now().uptimeNanoseconds < deadline {
                let raw = drainRawFromPipe()
                if !raw.isEmpty {
                    for d in raw {
                        rawInboundDatagramCount += 1
                        if firstInboundHex.isEmpty { firstInboundHex = Self.hexPrefix(d, 24) }
                        if d.count >= 8 && d[6] == 0x00, reply == nil { reply = d }
                        else { pendingRaw.append(d) }
                    }
                }
                if reply != nil { break }
                Thread.sleep(forTimeInterval: 0.004)
            }
            guard let reply else { continue }
            guard isOpen else { return nil }
            let remote = Self.sessionId(in: reply) ?? sessionId
            if remote != sessionId {
                log("握手回包会话号 0x\(String(remote, radix: 16)) 与本地 0x\(String(sessionId, radix: 16)) 不同，改用远端会话号")
                sessionId = remote
            }
            observe(reply)
            return reply
        }
        return nil
    }

    private func drainRawFromPipe() -> [Data] { pipe?.drain() ?? [] }

    private func takeBatch() -> [Data] {
        if pendingRaw.isEmpty { return pipe?.drain() ?? [] }
        var batch = pendingRaw
        pendingRaw.removeAll(keepingCapacity: true)
        batch += pipe?.drain() ?? []
        return batch
    }

    static func hexPrefix(_ data: Data, _ maxBytes: Int) -> String {
        data.prefix(maxBytes).map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    func syncSeqToPeerChannel() {
        lock.lock(); defer { lock.unlock() }
        udpSeq = (cameraChannel + 8) & 0xFFFF
        lastTxSeq = cameraChannel
        peerAckedTxSeq = cameraChannel
    }

    func sendRaw(pktType: UInt8, payload: Data) {
        lock.lock(); defer { lock.unlock() }
        let seqSent = udpSeq
        var packet = Self.udpHeader(pktType: pktType, payloadLength: payload.count,
                                    sessionId: sessionId, seq: udpSeq)
        packet.append(payload)
        if sendPacket(packet) {
            if pktType != 0x00 { lastTxSeq = seqSent & 0xFFFF }
            udpSeq = (udpSeq + 8) & 0xFFFF
        }
    }

    func sendAck() {
        lock.lock(); defer { lock.unlock() }
        let payload = Self.ackPayload(rxType2Seq: rxType2Seq, rxType3Seq: rxType3Seq,
                                      peerAckedTxSeq: peerAckedTxSeq, lastTxSeq: lastTxSeq)
        var header = Self.udpHeader(pktType: 0x04, payloadLength: payload.count,
                                    sessionId: sessionId, seq: 0)
        header.append(payload)
        _ = sendPacket(header)
    }

    func sendDuml(set: UInt8, cmd: UInt8, payload: [UInt8],
                  receiverType: Int, receiverId: Int, cmdType: Int = 2) {
        lock.lock(); defer { lock.unlock() }
        cmdCounter += 1
        let routing = Self.routingHeader(seq: udpSeq, peerAck: peerAckedTxSeq, cmdCounter: cmdCounter)
        let target = UInt16(0x02 | (((receiverId << 5) | receiverType) << 8))
        let type = UInt32(cmdType << 5) | (UInt32(set) << 8) | (UInt32(cmd) << 16)
        let duml = refDumlFrame(target: target, id: UInt16(dumlSeq), type: type, payload: payload)
        dumlSeq = (dumlSeq + 1) & 0xFFFF
        let seqSent = udpSeq
        var body = routing
        body.append(Data(duml))
        var packet = Self.udpHeader(pktType: 0x05, payloadLength: body.count,
                                    sessionId: sessionId, seq: udpSeq)
        packet.append(body)
        if sendPacket(packet) {
            lastTxSeq = seqSent & 0xFFFF
            udpSeq = (udpSeq + 8) & 0xFFFF
        }
    }

    func recvAll(durationMs: Int) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        guard let pipe else { return [] }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(durationMs) * 1_000_000
        var out: [Data] = []
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let batch = takeBatch()
            if !batch.isEmpty {
                for data in batch {
                    guard accept(data) else { continue }
                    observe(data)
                    out.append(data)
                }
            } else {
                Thread.sleep(forTimeInterval: 0.004)
            }
        }
        return out
    }

    func recvBurst(durationMs: Int = 12) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        guard let pipe else { return [] }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(durationMs) * 1_000_000
        var out: [Data] = []
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let batch = takeBatch()
            if !batch.isEmpty {
                for data in batch {
                    guard accept(data) else { continue }
                    observe(data)
                    out.append(data)
                }
            } else {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        return out
    }

    private func accept(_ data: Data) -> Bool {
        let ok = Self.sessionId(in: data) == sessionId
        if !ok { rejectedDatagramCount += 1 }
        return ok
    }

    private func observe(_ data: Data) {
        inboundDatagramCount += 1
        guard data.count >= 8 else { return }
        let pktType = data[6]
        let transportSeq = Self.u16le(data, 4)
        if data.count >= 10 {
            let channel = Self.u16le(data, 8)
            if channel != 0 { cameraChannel = channel }
        }
        if transportSeq != 0 {
            switch pktType {
            case 0x02: rxType2Seq = transportSeq; seenType2 = true
            case 0x03: rxType3Seq = transportSeq; seenType3 = true
            default: break
            }
        }
        if pktType == 0x01, data.count >= 34 {
            let s2 = Self.u16le(data, 10)
            let s3 = Self.u16le(data, 18)
            let ackTx = Self.u16le(data, 24)
            if !seenType2, s2 != 0 { rxType2Seq = s2 }
            if !seenType3, s3 != 0 { rxType3Seq = s3 }
            if ackTx != 0 { peerAckedTxSeq = ackTx }
        }
    }

    private func sendPacket(_ data: Data) -> Bool { pipe?.send(data) ?? false }

    // MARK: 静态帧工具
    static func udpHeader(pktType: UInt8, payloadLength: Int, sessionId: Int, seq: Int) -> Data {
        let total = 8 + payloadLength
        let word0 = 0x8000 | (total & 0x3FFF)
        var bytes: [UInt8] = [
            UInt8(word0 & 0xFF), UInt8((word0 >> 8) & 0xFF),
            UInt8(sessionId & 0xFF), UInt8((sessionId >> 8) & 0xFF),
            UInt8(seq & 0xFF), UInt8((seq >> 8) & 0xFF),
            pktType
        ]
        let checksum = bytes.reduce(UInt8(0)) { $0 ^ $1 }
        bytes.append(checksum)
        return Data(bytes)
    }

    static func routingHeader(seq: Int, peerAck: Int, cmdCounter: Int) -> Data {
        Data([
            UInt8(peerAck & 0xFF), UInt8((peerAck >> 8) & 0xFF),
            UInt8(seq & 0xFF), UInt8((seq >> 8) & 0xFF),
            0, 0, 0, 0,
            UInt8(cmdCounter & 0xFF), 0x01, 0x00, 0x00
        ])
    }

    static func ackPayload(rxType2Seq: Int, rxType3Seq: Int,
                           peerAckedTxSeq: Int, lastTxSeq: Int) -> Data {
        func dup(_ v: Int) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF),
             UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), 0, 0, 0, 0]
        }
        var r: [UInt8] = []
        r += dup(rxType2Seq)
        r += dup(rxType3Seq)
        r += [UInt8(peerAckedTxSeq & 0xFF), UInt8((peerAckedTxSeq >> 8) & 0xFF)]
        r += [UInt8(lastTxSeq & 0xFF), UInt8((lastTxSeq >> 8) & 0xFF)]
        r += [0, 0, 0, 0, 0, 0]
        return Data(r)
    }

    static func sessionId(in d: Data) -> Int? {
        guard d.count >= 8 else { return nil }
        return u16le(d, 2)
    }

    static func scanFrames(_ raw: Data) -> [(set: UInt8, cmd: UInt8, payload: [UInt8])] {
        let b = [UInt8](raw)
        var out: [(set: UInt8, cmd: UInt8, payload: [UInt8])] = []
        var i = 0
        while i + 13 <= b.count {
            guard b[i] == 0x55 else { i += 1; continue }
            let packed = Int(b[i + 1]) | (Int(b[i + 2]) << 8)
            let length = packed & 0x03FF
            let version = Int(b[i + 2]) >> 2
            guard version == 1, length >= 13, i + length <= b.count else { i += 1; continue }
            guard RefCRC.crc8(Array(b[i..<(i + 3)])) == b[i + 3] else { i += 1; continue }
            let bodyEnd = i + length - 2
            let wantCRC = UInt16(b[bodyEnd]) | (UInt16(b[bodyEnd + 1]) << 8)
            guard RefCRC.crc16(Array(b[i..<bodyEnd])) == wantCRC else { i += 1; continue }
            out.append((set: b[i + 9], cmd: b[i + 10], payload: Array(b[(i + 11)..<bodyEnd])))
            i += 1
        }
        return out
    }

    static func findReply(_ datagrams: [Data], set: UInt8, cmd: UInt8) -> [UInt8]? {
        for d in datagrams {
            for f in scanFrames(d) where f.set == set && f.cmd == cmd {
                if !f.payload.isEmpty { return f.payload }
            }
        }
        return nil
    }

    private static func u16le(_ d: Data, _ o: Int) -> Int {
        Int(d[o]) | (Int(d[o + 1]) << 8)
    }
}

// MARK: - 对外数据链路
final class UDPDatalink: NSObject, ObservableObject, DUMLTransport {

    enum State: String { case idle, preparing, ready, failed }

    @Published private(set) var state: State = .idle
    @Published private(set) var sentFrames = 0
    @Published private(set) var receivedFrames = 0

    var onMessage: ((DUMLMessage) -> Void)?
    var onError: ((String) -> Void)?
    var isReady: Bool { state == .ready }

    let log: LogBus

    private let stateLock = NSLock()
    private var transport: DumlSessionTransport?
    private var generation = 0
    private var sessionReady = false
    private var pumpRunning = false
    private var pumpStopped: DispatchSemaphore?

    // 04/01 连续控制流状态（唯一发送者是 pump 线程）
    private var requestedPitch = DL.neutral
    private var requestedYaw = DL.neutral
    private var controlActive = false
    private var recenterPending = false

    init(log: LogBus) {
        self.log = log
        super.init()
    }

    private func note(_ text: String, level: LogLine.Level = .info) {
        log.add(text, level: level)
    }

    private func publishState(_ s: State) {
        if Thread.isMainThread { state = s }
        else { DispatchQueue.main.async { [weak self] in self?.state = s } }
    }

    // MARK: 连接
    func connect(host: String = Pocket4P.cameraHost, port: UInt16 = Pocket4P.udpDUMLPort) {
        disconnect()
        stateLock.lock()
        generation &+= 1
        let gen = generation
        stateLock.unlock()
        publishState(.preparing)
        note("正在建立相机数据链路（TCP poke → UDP 握手 → 注册 → 心跳）…")
        let thread = Thread { [weak self] in self?.connectWorker(generation: gen, port: port) }
        thread.name = "HeadTrack-Datalink"
        thread.stackSize = 1 << 20
        thread.start()
    }

    func disconnect() {
        stateLock.lock()
        generation &+= 1
        pumpRunning = false
        sessionReady = false
        controlActive = false
        recenterPending = false
        requestedPitch = DL.neutral
        requestedYaw = DL.neutral
        let tx = transport
        let stopped = pumpStopped
        transport = nil
        stateLock.unlock()

        stopped?.wait(timeout: .now() + 1.0)
        tx?.close()
        publishState(.idle)
    }

    private func currentGeneration() -> Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return generation
    }

    private struct AttemptResult {
        let succeeded: Bool
        let reachable: Bool
        let reason: String
    }

    private func connectWorker(generation gen: Int, port: UInt16) {
        let local = wifiIPv4Addresses()
        note("本机 Wi-Fi IPv4：\(local.isEmpty ? "未取到（检查「本地网络」权限）" : local.joined(separator: ", "))")
        let gateways = candidateGateways()
        let ports = candidatePorts(preferred: port)
        note("候选相机网关：\(gateways.joined(separator: " / "))")
        note("候选 DUML 端口：\(ports.map(String.init).joined(separator: " / "))（官方 Mimo 走 6001）")
        if let first = local.first {
            let p = first.split(separator: ".").map(String.init)
            if p.count == 4 {
                let hint = (p[0] == "192" && p[1] == "168" && p[2] == "2")
                    ? "（与 Pocket 3 热点网段一致）"
                    : "（不是 192.168.2.x；若这是家里路由器的网段，说明 iPad 没连到相机热点）"
                note("当前 Wi-Fi 网段：\(p[0]).\(p[1]).\(p[2]).0/24 \(hint)")
            }
        }

        var diagnostics: [String] = []
        for gw in gateways {
            guard currentGeneration() == gen else { return }
            let isPrimaryGateway = gw == gateways.first
            for p in ports {
                guard currentGeneration() == gen else { return }
                let isPrimary = isPrimaryGateway && p == ports.first
                let handshakeAttempts = isPrimary ? 20 : 4
                let maxAttempt = isPrimary ? 2 : 1
                for attempt in 1...maxAttempt {
                    guard currentGeneration() == gen else { return }
                    if attempt == 2 { note("第 2 次尝试：全新传输层（\(gw):\(p)）", level: .warn) }
                    let r = runReadinessAttempt(generation: gen, port: p, attempt: attempt,
                                                gateway: gw, handshakeAttempts: handshakeAttempts)
                    if r.succeeded { return }
                    diagnostics.append("\(gw):\(p)#\(attempt) \(r.reason)")
                    if !r.reachable { break }
                }
            }
        }
        let detail = diagnostics.joined(separator: "；")
        fail("所有候选网关均无回应（\(detail)）。请确认：相机已开热点、iPad 连的是该热点且选「仍要使用」、设置→本地网络已允许本 App；若日志出现「UDP 发送错误：Operation not permitted」即为本地网络权限被拒")
    }

    private func runReadinessAttempt(generation gen: Int, port: UInt16, attempt: Int,
                                    gateway: String, handshakeAttempts: Int) -> AttemptResult {
        tcpPoke(ip: gateway, port: port == DL.udpPort ? DL.tcpPokePort : port)
        guard currentGeneration() == gen else {
            return AttemptResult(succeeded: true, reachable: true, reason: "已取消")
        }

        let tx = DumlSessionTransport(log: { [weak self] m in self?.note(m) }, port: port)
        do {
            try tx.open(ip: gateway)
        } catch {
            note("UDP/\(port) 打开失败（\(gateway)）：\(error)", level: .warn)
            return AttemptResult(succeeded: false, reachable: false, reason: "UDP 打开失败 \(error)")
        }
        guard currentGeneration() == gen else { tx.close(); return AttemptResult(succeeded: true, reachable: true, reason: "已取消") }
        stateLock.lock(); transport = tx; stateLock.unlock()

        var hs = DL.handshake
        hs[0] = UInt8(tx.baseSeq & 0xFF)
        hs[1] = UInt8((tx.baseSeq >> 8) & 0xFF)
        guard tx.handshake(payload: Data(hs), attempts: handshakeAttempts) != nil else {
            let hex = tx.firstInboundHex.isEmpty ? "无" : tx.firstInboundHex
            let reason = "握手无回包 重试=\(tx.lastHandshakeAttemptCount) 原始包=\(tx.rawInboundDatagramCount) 收包=\(tx.inboundDatagramCount) 异session包=\(tx.rejectedDatagramCount) 首包=\(hex)"
            note("UDP/\(port) 握手失败（\(gateway)）：\(reason)", level: .warn)
            let reachable = tx.rawInboundDatagramCount > 0
            clearTransport(tx)
            tx.close()
            return AttemptResult(succeeded: false,
                                 reachable: reachable,
                                 reason: reason)
        }
        guard currentGeneration() == gen else { tx.close(); return AttemptResult(succeeded: true, reachable: true, reason: "已取消") }
        note("UDP/\(port) 握手成功（\(gateway)），重试=\(tx.lastHandshakeAttemptCount) session=0x\(String(tx.sessionId, radix: 16))", level: .ok)

        // Osmosis openDatalink 的既定模式：先排空并 ACK 5 轮
        for _ in 0..<5 { _ = tx.recvAll(durationMs: 400); tx.sendAck() }
        tx.syncSeqToPeerChannel()

        tx.sendDuml(set: 0x00, cmd: 0x81, payload: DL.appDeviceInfo,
                    receiverType: 0x08, receiverId: 2, cmdType: 4)
        _ = tx.recvAll(durationMs: 400); tx.sendAck()
        note("注册 00/81 APP device-info 已发送")

        tx.sendDuml(set: 0x00, cmd: 0x88, payload: DL.appPresence,
                    receiverType: 0x08, receiverId: 1)
        _ = tx.recvAll(durationMs: 400); tx.sendAck()
        note("注册 00/88 APP presence 已发送")

        tx.sendDuml(set: 0x03, cmd: 0xDA, payload: DL.gimbalInit,
                    receiverType: 0x03, receiverId: 0)
        _ = tx.recvAll(durationMs: 400); tx.sendAck()
        note("注册 03/DA gimbal init 已发送")

        tx.sendDuml(set: 0x04, cmd: 0x50, payload: DL.gimbalHeartbeat,
                    receiverType: 0x04, receiverId: 0)
        let replies = tx.recvAll(durationMs: 600)
        tx.sendAck()
        guard DumlSessionTransport.findReply(replies, set: 0x04, cmd: 0x50) != nil else {
            let reason = "收到 \(tx.inboundDatagramCount) 包但无 04/50 心跳回包"
            note("就绪尝试 \(attempt) 失败（\(gateway)）：\(reason)", level: .warn)
            clearTransport(tx)
            tx.close()
            return AttemptResult(succeeded: false, reachable: true, reason: reason)
        }

        stateLock.lock()
        sessionReady = true
        pumpRunning = true
        stateLock.unlock()
        publishState(.ready)
        note("会话已建立：收到 04/50 心跳回包，网关=\(gateway) 收包=\(tx.inboundDatagramCount)，可开启头追", level: .ok)
        startPump(tx, generation: gen)
        return AttemptResult(succeeded: true, reachable: true, reason: "已建立")
    }

    private func clearTransport(_ tx: DumlSessionTransport) {
        stateLock.lock(); defer { stateLock.unlock() }
        if transport === tx { transport = nil }
    }

    private func fail(_ text: String) {
        note(text, level: .err)
        publishState(.failed)
        DispatchQueue.main.async { [weak self] in self?.onError?(text) }
    }

    // MARK: TCP/7001 poke
    private func tcpPoke(ip: String, port: UInt16) {
        note("TCP/\(port) poke 开始（\(ip)）")
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        let connection = NWConnection(host: NWEndpoint.Host(ip),
                                      port: NWEndpoint.Port(rawValue: port)!,
                                      using: parameters)
        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var becameReady = false
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: lock.lock(); becameReady = true; lock.unlock(); sem.signal()
            case .failed, .cancelled: sem.signal()
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "headtrack.tcp.poke"))
        let result = sem.wait(timeout: .now() + 0.8)
        lock.lock(); let ready = becameReady; lock.unlock()
        guard result == .success, ready else {
            connection.cancel()
            note("TCP/\(port) poke 未连上（继续走 UDP）", level: .warn)
            return
        }
        var payload: [UInt8] = [UInt8(DL.defaultIdentifier.utf8.count)]
        payload += Array(DL.defaultIdentifier.utf8)
        payload.append(4)
        payload += Array("osmo".utf8)
        let frame = refDumlFrame(target: 0x0702, id: 0x8092, type: 0x450740, payload: payload)
        let sendSem = DispatchSemaphore(value: 0)
        connection.send(content: Data(frame), completion: .contentProcessed { _ in sendSem.signal() })
        _ = sendSem.wait(timeout: .now() + 1.0)
        note("TCP/\(port) pairing 帧已发送", level: .ok)
        Thread.sleep(forTimeInterval: 0.4)
        connection.cancel()
    }

    // MARK: 单一 owner 的 ACK / 心跳 / 保活 / 控制泵
    private func startPump(_ tx: DumlSessionTransport, generation gen: Int) {
        let sem = DispatchSemaphore(value: 0)
        stateLock.lock(); pumpStopped = sem; stateLock.unlock()
        let thread = Thread { [weak self] in
            defer { sem.signal() }
            self?.pumpLoop(tx, generation: gen)
        }
        thread.name = "HeadTrack-Pump"
        thread.stackSize = 1 << 20
        thread.start()
    }

    private func pumpLoop(_ tx: DumlSessionTransport, generation gen: Int) {
        var nextAckFallback = nowNs() + 250_000_000
        var nextHeartbeat = nowNs() + 700_000_000
        var nextAppPresence = nowNs() + 900_000_000
        var nextControl = nowNs()
        var wasControlling = false

        while true {
            stateLock.lock()
            let running = pumpRunning && sessionReady && gen == generation
            let active = controlActive
            let pitch = requestedPitch
            let yaw = requestedYaw
            let doRecenter = recenterPending
            if recenterPending { recenterPending = false }
            stateLock.unlock()
            guard running, tx.isOpen else { break }

            let replies = tx.recvBurst(durationMs: 12)
            let now = nowNs()

            if !replies.isEmpty {
                tx.sendAck()
                nextAckFallback = now + 250_000_000
                handleInbound(replies)
            } else if now >= nextAckFallback {
                tx.sendAck()
                nextAckFallback = now + 250_000_000
            }

            if now >= nextHeartbeat {
                tx.sendDuml(set: 0x04, cmd: 0x50, payload: DL.gimbalHeartbeat,
                            receiverType: 0x04, receiverId: 0)
                nextHeartbeat = now + 1_000_000_000
            }
            if now >= nextAppPresence {
                tx.sendDuml(set: 0x00, cmd: 0x88, payload: DL.appPresence,
                            receiverType: 0x08, receiverId: 1)
                nextAppPresence = now + 1_000_000_000
            }
            if doRecenter {
                sendGimbal(tx, pitch: DL.neutral, yaw: DL.neutral)
                tx.sendDuml(set: 0x04, cmd: 0x4C, payload: DL.recenterPayload,
                            receiverType: 0x04, receiverId: 0, cmdType: 2)
                note("04/4C 回中包 fe08 已发送")
            }

            if active, now >= nextControl {
                sendGimbal(tx, pitch: pitch, yaw: yaw)
                if !wasControlling { note("04/01 控制流开始：pitch=\(pitch) yaw=\(yaw)", level: .ok) }
                wasControlling = true
                nextControl = now + 50_000_000   // 20 Hz
            } else if !active, wasControlling {
                sendGimbal(tx, pitch: DL.neutral, yaw: DL.neutral)
                wasControlling = false
                note("04/01 已回到中位")
            }
        }
        log.add("控制泵已退出")
    }

    private func sendGimbal(_ tx: DumlSessionTransport, pitch: Int, yaw: Int) {
        let p = min(DL.maxPWM, max(DL.minPWM, pitch))
        let y = min(DL.maxPWM, max(DL.minPWM, yaw))
        let payload: [UInt8] = [
            UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), 0x00, 0x00,
            UInt8(y & 0xFF), UInt8((y >> 8) & 0xFF), 0x00, 0x80, 0x22, 0x00
        ]
        tx.sendDuml(set: 0x04, cmd: 0x01, payload: payload,
                    receiverType: 0x04, receiverId: 0, cmdType: 0)
        DispatchQueue.main.async { [weak self] in self?.sentFrames += 1 }
    }

    private func handleInbound(_ replies: [Data]) {
        var messages: [DUMLMessage] = []
        for d in replies {
            for f in DumlSessionTransport.scanFrames(d) {
                let payload = f.payload
                let m = DUMLMessage(length: 13 + payload.count, version: 1,
                                    sender: 0x02, receiver: 0, sequence: 0,
                                    flags: 0xC0, cmdSet: f.set, cmdId: f.cmd,
                                    payload: payload, crcOK: true)
                messages.append(m)
            }
        }
        guard !messages.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.receivedFrames += messages.count
            messages.forEach { self.onMessage?($0) }
        }
    }

    private func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    // MARK: 命令出口
    /// 接收上层构造的裸 DUML 帧，提取命令后按会话格式重新封装发送。
    func send(_ frame: [UInt8]) {
        guard frame.count >= 13, frame[0] == 0x55 else { return }
        stateLock.lock(); let tx = transport; let ready = sessionReady; stateLock.unlock()
        guard ready, let tx else { return }
        let cmdSet = frame[9]
        let cmdId = frame[10]
        let payload = Array(frame[11..<(frame.count - 2)])
        let cmdType = Int(frame[8] >> 5)
        let target = UInt16(frame[4]) | (UInt16(frame[5]) << 8)
        let receiverType = Int((target >> 8) & 0x1F)
        let receiverId = Int((target >> 13) & 0x07)
        tx.sendDuml(set: cmdSet, cmd: cmdId, payload: payload,
                    receiverType: receiverType, receiverId: receiverId, cmdType: cmdType)
        DispatchQueue.main.async { [weak self] in self?.sentFrames += 1 }
    }

    func sendCritical(_ frame: [UInt8]) { send(frame) }

    /// 04/01 摇杆 PWM 连续流：pitch / yaw 为 363...1685，中位 1024
    func setGimbal(pitch: Int, yaw: Int) {
        stateLock.lock(); defer { stateLock.unlock() }
        guard sessionReady else { return }
        requestedPitch = min(DL.maxPWM, max(DL.minPWM, pitch))
        requestedYaw = min(DL.maxPWM, max(DL.minPWM, yaw))
        controlActive = true
    }

    func sendNeutral() {
        stateLock.lock()
        controlActive = false
        requestedPitch = DL.neutral
        requestedYaw = DL.neutral
        let tx = transport
        let ready = sessionReady
        stateLock.unlock()
        if ready, let tx { sendGimbal(tx, pitch: DL.neutral, yaw: DL.neutral) }
    }

    func requestRecenter() {
        stateLock.lock(); defer { stateLock.unlock() }
        guard sessionReady else { return }
        recenterPending = true
    }
}
