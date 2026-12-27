import Foundation
import Combine

enum LinkPhase: String {
    case idle          = "未连接"
    case scanning      = "扫描设备"
    case bleConnecting = "连接蓝牙"
    case pairing       = "等待配对"
    case wifiJoining   = "加入相机热点"
    case udpConnecting = "建立数据链路"
    case ready         = "已就绪"
    case error         = "连接异常"
}

/// 连接编排：BLE 发现 → 配对 → 取 Wi-Fi 凭据 → 加入热点 → UDP DUML 数据链路。
/// 全部回调都在主线程，所以本类标注 @MainActor 是安全的。
@MainActor
final class PocketLink: ObservableObject {

    @Published private(set) var phase: LinkPhase = .idle
    @Published private(set) var phaseDetail: String = "点击下方「扫描相机」开始"
    @Published private(set) var gimbal = GimbalState.zero
    @Published private(set) var credentials: (ssid: String, password: String)?
    @Published var manualSSID: String = ""
    @Published var manualPassword: String = ""

    let ble: BLELink
    let udp: UDPDatalink
    let hotspot: HotspotJoiner
    let log: LogBus

    private var udpWaitTimer: Timer?
    private var udpWaitElapsed: TimeInterval = 0

    private var activeTransport: DUMLTransport? {
        if udp.isReady { return udp }
        if ble.isReady { return ble }
        return nil
    }

    init(log: LogBus) {
        self.log = log
        self.ble = BLELink(log: log)
        self.udp = UDPDatalink(log: log)
        self.hotspot = HotspotJoiner(log: log)
        bind()
    }

    private func bind() {
        ble.onMessage = { [weak self] msg in self?.handle(msg, via: "BLE") }
        udp.onMessage = { [weak self] msg in self?.handle(msg, via: "UDP") }

        ble.onConnected = { [weak self] in
            guard let self else { return }
            self.phase = .pairing
            self.phaseDetail = "等待相机确认配对（首次需在相机上点「接受」）"
            self.ble.send(WiFiCommand.setPairingPin())
            self.log.add("已发送 07/45 配对 PIN")
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self, self.phase == .pairing else { return }
                self.log.add("配对超时：可改用下方「手动直连」输入相机热点密码", level: .warn)
            }
        }
        ble.onDisconnected = { [weak self] in
            guard let self, self.phase != .ready else { return }
            self.phase = .idle
            self.phaseDetail = "蓝牙连接已断开"
        }
        ble.onError = { [weak self] text in
            self?.phase = .error
            self?.phaseDetail = text
        }
        udp.onError = { [weak self] text in
            self?.phase = .error
            self?.phaseDetail = "UDP 链路：\(text)"
        }
    }

    // MARK: 连接流程
    func scan() {
        phase = .scanning
        phaseDetail = "开机 Pocket 4P，保持蓝牙与 Wi-Fi 开启"
        ble.scan()
    }

    func connect(_ device: DiscoveredDevice) {
        phase = .bleConnecting
        phaseDetail = device.name
        ble.connect(device)
    }

    /// 跳过 BLE 与 NEHotspotConfiguration，直接在当前已加入的相机热点上建立 UDP 链路。
    ///
    /// 免费 Apple ID（Personal Team）没有 HotspotConfiguration 授权，调用
    /// NEHotspotConfigurationManager.apply 会直接失败。此路径用于：
    /// 先在 系统设置 → Wi-Fi 手动连上相机热点，再回 App 点「手动直连」。
    /// 热点名称/密码只作为凭据记录与自动流程的兜底，不参与加入动作。
    func connectManually() {
        phase = .udpConnecting
        phaseDetail = "手动直连 · \(Pocket4P.cameraHost)"
        log.add("手动直连：跳过热点配置，假定已加入相机 Wi-Fi，直接建立 UDP 链路", level: .warn)
        udp.connect()
        waitForUDP()
    }

    func disconnect() {
        udpWaitTimer?.invalidate(); udpWaitTimer = nil
        udp.disconnect()
        ble.disconnect()
        phase = .idle
        phaseDetail = "已断开"
        log.add("已断开全部连接")
    }

    private func handle(_ msg: DUMLMessage, via source: String) {
        guard msg.crcOK else {
            log.add("\(source) 收到 CRC 校验失败的一帧，已忽略", level: .warn)
            return
        }
        if let state = DUMLDecode.gimbalTelemetry(msg) {
            gimbal = state
            return
        }
        guard msg.cmdSet == DUML.cmdSetWiFi else { return }

        if let creds = DUMLDecode.wifiCredentials(msg), credentials == nil {
            credentials = creds
            log.add("从 \(source) 获取到相机热点：\(creds.ssid)", level: .ok)
        }
        if let status = DUMLDecode.pairingStatus(msg) {
            if status == 0x01 {
                log.add("相机确认配对 (07/46)", level: .ok)
                proceedToWiFi()
            } else if status == 0x02 {
                phaseDetail = "请在 Pocket 4P 屏幕上点击「接受」完成配对"
                log.add("相机等待用户确认配对", level: .warn)
            }
        }
    }

    private func proceedToWiFi() {
        guard phase == .pairing || phase == .bleConnecting else { return }
        let ssid = credentials?.ssid ?? manualSSID
        let password = credentials?.password ?? manualPassword
        joinHotspot(ssid: ssid, password: password)
    }

    private func joinHotspot(ssid: String, password: String) {
        guard !ssid.trimmingCharacters(in: .whitespaces).isEmpty else {
            phase = .error
            phaseDetail = "缺少相机热点名称：请在相机 设置→无线连接 中查看，并在下方手动填写"
            log.add("未拿到 Wi-Fi SSID，无法加入相机热点", level: .err)
            return
        }
        phase = .wifiJoining
        phaseDetail = ssid
        hotspot.join(ssid: ssid, password: password.isEmpty ? nil : password) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.phase = .udpConnecting
                self.phaseDetail = Pocket4P.cameraHost
                self.udp.connect()
                self.waitForUDP()
            case .failure(let text):
                self.phase = .error
                self.phaseDetail = "\(text.localizedDescription)（若为免费签名 / 无 HotspotConfiguration 授权，请先在 系统设置→Wi-Fi 连上相机热点，再用下方「手动直连」）"
            }
        }
    }

    private func waitForUDP() {
        udpWaitTimer?.invalidate()
        udpWaitElapsed = 0
        udpWaitTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.udpWaitElapsed += 0.2
            if self.udp.isReady {
                timer.invalidate(); self.udpWaitTimer = nil
                self.phase = .ready
                self.phaseDetail = "UDP \(Pocket4P.cameraHost):\(Pocket4P.udpDUMLPort)"
                self.log.add("数据链路就绪，可开启头追", level: .ok)
            } else if self.udpWaitElapsed >= 30 {
                timer.invalidate(); self.udpWaitTimer = nil
                self.phase = .error
                self.phaseDetail = "相机会话建立超时：请确认 Wi-Fi 连的是 Pocket 热点、相机已激活且屏幕未休眠"
                self.log.add("相机会话建立超时（未收到 04/50 心跳回包）", level: .err)
            }
        }
    }

    // MARK: 命令出口
    func send(_ frame: [UInt8]) {
        guard let transport = activeTransport else { return }
        transport.send(frame)
    }

    func sendCritical(_ frame: [UInt8]) {
        if udp.isReady { udp.sendCritical(frame) }
        else if ble.isReady { ble.send(frame) }
    }

    /// 04/01 摇杆 PWM 连续流（真机验证的云台控制通道，中位 1024，范围 363...1685）
    func setGimbal(pitch: Int, yaw: Int) {
        udp.setGimbal(pitch: pitch, yaw: yaw)
    }

    /// Hold：静默把控制流拉回中位（不写日志，避免每帧刷屏）
    func holdGimbal() { udp.sendNeutral() }

    func recenter() {
        if udp.isReady {
            udp.requestRecenter()
            log.add("已排队云台回中 04/01 中位 + 04/4C FE08")
        } else {
            sendCritical(GimbalCommand.recenter())
            log.add("已发送云台回中 04/4C FE08")
        }
    }

    func stopGimbal() {
        if udp.isReady {
            udp.sendNeutral()
            log.add("已停止 04/01 控制流并回到中位")
        } else {
            sendCritical(GimbalCommand.stop())
            log.add("已发送云台停止 04/0C 0")
        }
    }
}
