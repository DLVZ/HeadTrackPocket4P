import Foundation

// MARK: - 云台命令（CmdSet 0x04）
enum GimbalCommand {
    /// 角速度控制 04/0C：pitch/roll/yaw 单位 °/s，按 0.1°/s 的 int16 小端编码
    static func speed(pitch: Double, roll: Double, yaw: Double) -> [UInt8] {
        var p: [UInt8] = []
        DUML.appendLE16(Int16(clamping: Int((pitch * 10).rounded())), to: &p)
        DUML.appendLE16(Int16(clamping: Int((roll * 10).rounded())), to: &p)
        DUML.appendLE16(Int16(clamping: Int((yaw * 10).rounded())), to: &p)
        p.append(0x01) // enable
        return DUMLBuilder.build(target: Pocket4P.targetAppToGimbal,
                                 cmdSet: DUML.cmdSetGimbal,
                                 cmdId: DUML.GimbalCmd.speedCtrl.rawValue,
                                 payload: p)
    }

    /// 绝对角度 04/0A：pitch/roll/yaw 单位 °，speed 单位 °/s
    static func angle(pitch: Double, roll: Double, yaw: Double, speed: Double = 30) -> [UInt8] {
        var p: [UInt8] = []
        DUML.appendLE16(Int16(clamping: Int((pitch * 10).rounded())), to: &p)
        DUML.appendLE16(Int16(clamping: Int((roll * 10).rounded())), to: &p)
        DUML.appendLE16(Int16(clamping: Int((yaw * 10).rounded())), to: &p)
        DUML.appendLE16(Int16(clamping: Int((speed * 100).rounded())), to: &p)
        p.append(0x01)
        p.append(UInt8(clamping: Int((speed * 2000 / 100).rounded())))
        return DUMLBuilder.build(target: Pocket4P.targetAppToGimbal,
                                 cmdSet: DUML.cmdSetGimbal,
                                 cmdId: DUML.GimbalCmd.angleSet.rawValue,
                                 payload: p)
    }

    /// 绝对角度 + 时长 04/14：duration 单位 0.1s
    static func absAngle(pitch: Double, roll: Double, yaw: Double, duration: Double = 2.0) -> [UInt8] {
        var p: [UInt8] = []
        DUML.appendLE16(Int16(clamping: Int((pitch * 10).rounded())), to: &p)
        DUML.appendLE16(Int16(clamping: Int((roll * 10).rounded())), to: &p)
        DUML.appendLE16(Int16(clamping: Int((yaw * 10).rounded())), to: &p)
        p.append(0x07) // 使能三轴
        p.append(UInt8(clamping: Int((duration * 10).rounded())))
        return DUMLBuilder.build(target: Pocket4P.targetAppToGimbal,
                                 cmdSet: DUML.cmdSetGimbal,
                                 cmdId: DUML.GimbalCmd.absAngle.rawValue,
                                 payload: p)
    }

    /// 摇杆 PWM 04/01：363...1685，中位 1024。
    /// 头追默认不用它，但保留作为「速度/摇杆风格」输出的备选通道。
    static func pwm(pitch: Int = 1024, roll: Int = 1024, yaw: Int = 1024) -> [UInt8] {
        let clamp = { min(1685, max(363, $0)) }
        var p: [UInt8] = []
        DUML.appendLE16(UInt16(clamp(pitch)), to: &p)
        DUML.appendLE16(UInt16(clamp(roll)), to: &p)
        DUML.appendLE16(UInt16(clamp(yaw)), to: &p)
        return DUMLBuilder.build(target: Pocket4P.targetAppToGimbal,
                                 cmdSet: DUML.cmdSetGimbal,
                                 cmdId: DUML.GimbalCmd.controlPWM.rawValue,
                                 payload: p)
    }

    /// 云台模式 04/4C
    static func mode(_ mode: DUML.GimbalMode) -> [UInt8] {
        DUMLBuilder.build(target: Pocket4P.targetAppToGimbal,
                          cmdSet: DUML.cmdSetGimbal,
                          cmdId: DUML.GimbalCmd.setMode.rawValue,
                          payload: [mode.rawValue, 0x00])
    }

    /// 回中 04/4C FE08（Pocket3Direct 实测值）
    static func recenter() -> [UInt8] {
        DUMLBuilder.build(target: Pocket4P.targetAppToGimbal,
                          cmdSet: DUML.cmdSetGimbal,
                          cmdId: DUML.GimbalCmd.setMode.rawValue,
                          payload: [0xFE, 0x08])
    }

    static func stop() -> [UInt8] { speed(pitch: 0, roll: 0, yaw: 0) }
}

// MARK: - Wi-Fi / 配对命令（CmdSet 0x07）
enum WiFiCommand {
    static func setPairingPin(identifier: String = Pocket4P.defaultIdentifier,
                              pin: String = Pocket4P.defaultPin) -> [UInt8] {
        let payload = DUML.packString(identifier) + DUML.packString(pin)
        return DUMLBuilder.build(target: Pocket4P.targetAppToWiFi,
                                 cmdSet: DUML.cmdSetWiFi,
                                 cmdId: DUML.WiFiCmd.setPairingPin.rawValue,
                                 payload: payload)
    }

    /// 请求相机开启 Wi-Fi 热点 / 下发连接信息。
    /// 注意：0x47 的载荷格式在 Pocket 3 上尚未完全公开，此处按 PackString 最佳猜测实现，
    /// 4P 需以实际抓包为准（见 docs/协议与实现说明.md）。
    static func wifiConnect(ssid: String?, password: String?) -> [UInt8] {
        var payload: [UInt8] = []
        if let s = ssid { payload += DUML.packString(s) }
        if let p = password { payload += DUML.packString(p) }
        return DUMLBuilder.build(target: Pocket4P.targetAppToWiFi,
                                 cmdSet: DUML.cmdSetWiFi,
                                 cmdId: DUML.WiFiCmd.wifiConnect.rawValue,
                                 payload: payload)
    }
}

// MARK: - 遥测解析
enum DUMLDecode {
    /// 云台姿态推送 04/05：pitch/roll/yaw int16 LE，单位 0.1°
    static func gimbalTelemetry(_ msg: DUMLMessage) -> GimbalState? {
        guard msg.cmdSet == DUML.cmdSetGimbal,
              msg.cmdId == DUML.GimbalCmd.telemetry.rawValue,
              msg.payload.count >= 6, msg.crcOK else { return nil }
        var s = GimbalState()
        s.pitch = Double(DUML.readLE16S(msg.payload, 0)) / 10.0
        s.roll  = Double(DUML.readLE16S(msg.payload, 2)) / 10.0
        s.yaw   = Double(DUML.readLE16S(msg.payload, 4)) / 10.0
        if msg.payload.count >= 7 { s.mode = msg.payload[6] }
        return s
    }

    /// 从 0x07 的响应里尽力提取 Wi-Fi SSID / 密码（PackString 顺序扫描）
    static func wifiCredentials(_ msg: DUMLMessage) -> (ssid: String, password: String)? {
        guard msg.cmdSet == DUML.cmdSetWiFi else { return nil }
        var strings: [String] = []
        var offset = 0
        while offset < msg.payload.count {
            guard let (text, used) = DUML.unpackString(msg.payload, offset: offset), used > 1 else {
                offset += 1
                continue
            }
            strings.append(text)
            offset += used
        }
        guard strings.count >= 2 else { return nil }
        return (strings[0], strings[1])
    }

    /// 配对状态：0x01 = 已配对 / 0x02 = 需在相机上确认
    static func pairingStatus(_ msg: DUMLMessage) -> UInt8? {
        guard msg.cmdSet == DUML.cmdSetWiFi else { return nil }
        if msg.cmdId == DUML.WiFiCmd.pairingApproved.rawValue { return msg.payload.first }
        if msg.cmdId == DUML.WiFiCmd.setPairingPin.rawValue && msg.isResponse {
            return msg.payload.count >= 2 ? msg.payload[1] : msg.payload.first
        }
        return nil
    }
}
