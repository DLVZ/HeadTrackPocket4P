import Foundation

// MARK: - DUML 常量
// DJI Universal Markup Language，二进制帧协议。
// 帧结构（参考 lib-osmo-ble-protocol / Pocket3Direct 公开逆向成果）：
//   [0x55][len:10bit + ver:6bit, 2B LE][CRC8][target:2B LE][seq:2B BE][flags][cmdSet][cmdId][payload...][CRC16:2B LE]
enum DUML {
    static let magic: UInt8 = 0x55
    static let version: UInt8 = 1
    static let headerLength = 11      // 含 0x55、len/ver、crc8、target、seq、flags、cmdSet、cmdId
    static let trailerLength = 2
    static let minLength = 13

    static let flagRequest: UInt8 = 0x40
    static let flagResponse: UInt8 = 0xC0
    static let flagNotify: UInt8 = 0x00

    static let cmdSetGeneral: UInt8 = 0x00
    static let cmdSetCamera: UInt8 = 0x01
    static let cmdSetGimbal: UInt8 = 0x04
    static let cmdSetBattery: UInt8 = 0x06
    static let cmdSetWiFi: UInt8 = 0x07

    enum GimbalCmd: UInt8 {
        case controlPWM   = 0x01   // 摇杆/PWM，363...1685，中位 1024
        case telemetry    = 0x05   // 姿态推送 ~20Hz
        case angleSet     = 0x0A   // 绝对角度 + 速度
        case speedCtrl    = 0x0C   // 角速度控制
        case absAngle     = 0x14   // 绝对角度 + 时长
        case movement     = 0x15   // 增量步进
        case setMode      = 0x4C   // 云台模式 / 回中
    }

    enum WiFiCmd: UInt8 {
        case setPairingPin   = 0x45
        case pairingApproved = 0x46
        case wifiConnect     = 0x47
    }

    enum GimbalMode: UInt8 {
        case lock = 0, follow = 1, fpv = 2
    }
}

// MARK: - CRC
extension DUML {
    /// CRC-8 / poly 0x31 / init 0xEE / reflected in & out / xorOut 0
    static func crc8(_ data: [UInt8]) -> UInt8 {
        var crc: UInt8 = 0xEE
        for byte in data {
            crc ^= byte
            for _ in 0..<8 {
                if crc & 0x01 != 0 { crc = (crc >> 1) ^ 0x8C } // 0x31 的反射多项式
                else { crc >>= 1 }
            }
        }
        return crc
    }

    /// CRC-16 / poly 0x1021 / init 0x496C / reflected in & out
    static func crc16(_ data: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0x496C
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if crc & 0x01 != 0 { crc = (crc >> 1) ^ 0x8408 } // 0x1021 的反射多项式
                else { crc >>= 1 }
            }
        }
        return crc
    }
}

// MARK: - 小端 / 大端辅助
extension DUML {
    static func appendLE16(_ v: UInt16, to buf: inout [UInt8]) {
        buf.append(UInt8(v & 0xFF)); buf.append(UInt8(v >> 8))
    }
    static func appendLE16(_ v: Int16, to buf: inout [UInt8]) {
        appendLE16(UInt16(bitPattern: v), to: &buf)
    }
    static func appendBE16(_ v: UInt16, to buf: inout [UInt8]) {
        buf.append(UInt8(v >> 8)); buf.append(UInt8(v & 0xFF))
    }
    static func readLE16(_ b: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
    }
    static func readLE16S(_ b: [UInt8], _ offset: Int) -> Int16 {
        Int16(bitPattern: readLE16(b, offset))
    }
    static func readBE16(_ b: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(b[offset]) << 8) | UInt16(b[offset + 1])
    }

    /// DUML 的 PackString：1 字节长度 + UTF-8 内容
    static func packString(_ s: String) -> [UInt8] {
        let bytes = Array(s.utf8)
        return [UInt8(min(255, bytes.count))] + bytes
    }

    static func unpackString(_ b: [UInt8], offset: Int) -> (String, Int)? {
        guard offset < b.count else { return nil }
        let len = Int(b[offset])
        guard len > 0, offset + 1 + len <= b.count else { return nil }
        let text = String(decoding: b[(offset + 1)..<(offset + 1 + len)], as: UTF8.self)
        return (text, 1 + len)
    }
}

// MARK: - 报文
struct DUMLMessage {
    let length: Int
    let version: UInt8
    let sender: UInt8
    let receiver: UInt8
    let sequence: UInt16
    let flags: UInt8
    let cmdSet: UInt8
    let cmdId: UInt8
    let payload: [UInt8]
    let crcOK: Bool

    var isResponse: Bool { (flags & 0x80) != 0 }
}

/// 线程安全的序列号发生器，起始 0x0100。
final class DUMLSequence {
    private let lock = NSLock()
    private var value: UInt16 = 0x0100
    func next() -> UInt16 {
        lock.lock(); defer { lock.unlock() }
        let v = value
        value &+= 1
        if value == 0 { value = 0x0100 }
        return v
    }
    func reset(_ v: UInt16 = 0x0100) {
        lock.lock(); defer { lock.unlock() }
        value = v
    }
}

enum DUMLBuilder {
    static let sequence = DUMLSequence()

    static func build(target: UInt16,
                      flags: UInt8 = DUML.flagRequest,
                      cmdSet: UInt8,
                      cmdId: UInt8,
                      payload: [UInt8] = []) -> [UInt8] {
        let total = DUML.headerLength + payload.count + DUML.trailerLength
        var b: [UInt8] = []
        b.reserveCapacity(total)
        b.append(DUML.magic)
        b.append(UInt8(total & 0xFF))
        b.append(UInt8(((total >> 8) & 0x03) | (Int(DUML.version) << 2)))
        b.append(DUML.crc8(Array(b[0..<3])))
        DUML.appendLE16(target, to: &b)
        DUML.appendBE16(sequence.next(), to: &b)
        b.append(flags)
        b.append(cmdSet)
        b.append(cmdId)
        b.append(contentsOf: payload)
        DUML.appendLE16(DUML.crc16(b), to: &b)
        return b
    }
}

/// 流式解析器：BLE 通知 / UDP 包都可能把多个 DUML 帧拼在一起或拆开。
final class DUMLStreamParser {
    private var buffer: [UInt8] = []

    func feed(_ bytes: [UInt8]) -> [DUMLMessage] {
        buffer.append(contentsOf: bytes)
        var out: [DUMLMessage] = []
        while true {
            guard let magicIdx = buffer.firstIndex(of: DUML.magic) else {
                buffer.removeAll(); break
            }
            if magicIdx > 0 { buffer.removeFirst(magicIdx) }
            guard buffer.count >= 4 else { break }
            let len = Int(buffer[1]) | ((Int(buffer[2]) & 0x03) << 8)
            if len < DUML.minLength || len > 1024 {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= len else { break }
            let frame = Array(buffer[0..<len])
            buffer.removeFirst(len)
            if let msg = parse(frame) { out.append(msg) }
        }
        return out
    }

    func parse(_ b: [UInt8]) -> DUMLMessage? {
        guard b.count >= DUML.minLength, b[0] == DUML.magic else { return nil }
        let len = Int(b[1]) | ((Int(b[2]) & 0x03) << 8)
        guard len == b.count else { return nil }
        let crc8OK = b[3] == DUML.crc8(Array(b[0..<3]))
        let crc16 = DUML.readLE16(b, len - 2)
        let crc16OK = crc16 == DUML.crc16(Array(b[0..<(len - 2)]))
        return DUMLMessage(
            length: len,
            version: UInt8((b[2] >> 2) & 0x3F),
            sender: b[4],
            receiver: b[5],
            sequence: DUML.readBE16(b, 6),
            flags: b[8],
            cmdSet: b[9],
            cmdId: b[10],
            payload: Array(b[DUML.headerLength..<(len - DUML.trailerLength)]),
            crcOK: crc8OK && crc16OK
        )
    }

    func reset() { buffer.removeAll() }
}
