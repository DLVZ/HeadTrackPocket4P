import Foundation
import CoreBluetooth

struct DiscoveredDevice: Identifiable, Hashable {
    let id: UUID
    let name: String
    let rssi: Int
}

enum BLELinkState: String {
    case idle, poweredOff, unauthorized, scanning, connecting, connected, failed
}

/// DUML 传输通道抽象：BLE 与 UDP 都遵循它，PocketLink 只面向协议编程。
protocol DUMLTransport: AnyObject {
    var onMessage: ((DUMLMessage) -> Void)? { get set }
    var isReady: Bool { get }
    func send(_ frame: [UInt8])
}

/// CoreBluetooth 通道：扫描 Pocket、建立 BLE 配对、收发 DUML 帧。
/// CoreBluetooth 的回调队列显式设为主线程，因此所有 @Published 更新都在主线程。
final class BLELink: NSObject, ObservableObject, DUMLTransport,
                     CBCentralManagerDelegate, CBPeripheralDelegate {

    @Published private(set) var state: BLELinkState = .idle
    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var connectedName: String = ""

    var onMessage: ((DUMLMessage) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?
    var onError: ((String) -> Void)?

    var isReady: Bool { state == .connected && writeChar != nil }

    let log: LogBus

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var notifyChar: CBCharacteristic?
    private var writeChar: CBCharacteristic?
    private let parser = DUMLStreamParser()
    private var scanTimer: DispatchWorkItem?

    init(log: LogBus) {
        self.log = log
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: 扫描
    func scan() {
        guard central.state == .poweredOn else {
            log.add("蓝牙未开启：\(central.state.rawValue)", level: .warn)
            return
        }
        devices.removeAll()
        state = .scanning
        // 不按服务过滤：部分固件不在广播里带 FFF0，改为按名称/广播服务二次筛选
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        log.add("开始扫描附近蓝牙设备…")
        scanTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.stopScan() }
        scanTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: item)
    }

    func stopScan() {
        central.stopScan()
        if state == .scanning { state = .idle }
        log.add("扫描结束，发现 \(devices.count) 台候选设备")
    }

    func connect(_ device: DiscoveredDevice) {
        stopScan()
        let known = central.retrievePeripherals(withIdentifiers: [device.id])
        guard let p = known.first else {
            log.add("无法取回该外设，请重新扫描", level: .err)
            state = .failed
            return
        }
        state = .connecting
        peripheral = p
        p.delegate = self
        central.connect(p, options: nil)
        log.add("正在连接 \(device.name) …")
    }

    func disconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        teardown()
    }

    private func teardown() {
        peripheral = nil
        notifyChar = nil
        writeChar = nil
        parser.reset()
        connectedName = ""
        state = .idle
    }

    // MARK: DUMLTransport
    func send(_ frame: [UInt8]) {
        guard let p = peripheral, let c = writeChar else {
            log.add("BLE 未就绪，丢弃一帧 DUML", level: .warn)
            return
        }
        p.writeValue(Data(frame), for: c, type: .withoutResponse)
    }

    /// 配对触发：向 FFF4 写入 [0x01, 0x00]
    func triggerPairing() {
        guard let p = peripheral, let c = notifyChar else { return }
        p.writeValue(Data(Pocket4P.pairingTrigger), for: c, type: .withResponse)
        log.add("已写入配对触发 (FFF4 ← 01 00)")
    }

    // MARK: CBCentralManagerDelegate
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if state == .poweredOff || state == .idle { state = .idle }
            log.add("蓝牙已就绪", level: .ok)
        case .unauthorized:
            state = .unauthorized
            log.add("未获得蓝牙权限，请在 设置→隐私 中开启", level: .err)
        case .poweredOff:
            state = .poweredOff
            log.add("蓝牙已关闭", level: .warn)
        default:
            state = .idle
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? "未知设备"
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let hasFFF0 = services.contains(Pocket4P.bleServiceUUID)
        let looksLikePocket = name.localizedCaseInsensitiveContains("osmo") ||
                              name.localizedCaseInsensitiveContains("pocket") ||
                              name.localizedCaseInsensitiveContains("dji")
        guard hasFFF0 || looksLikePocket else { return }
        let d = DiscoveredDevice(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        if let idx = devices.firstIndex(where: { $0.id == d.id }) { devices[idx] = d }
        else { devices.append(d); log.add("发现 \(name)  RSSI \(d.rssi)") }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedName = peripheral.name ?? "Osmo"
        peripheral.discoverServices([Pocket4P.bleServiceUUID])
        log.add("BLE 已连接，正在发现 FFF0 服务…", level: .ok)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral, error: Error?) {
        state = .failed
        log.add("BLE 连接失败：\(error?.localizedDescription ?? "未知")", level: .err)
        onError?(error?.localizedDescription ?? "BLE 连接失败")
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        teardown()
        log.add("BLE 已断开", level: .warn)
        onDisconnected?()
    }

    // MARK: CBPeripheralDelegate
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for s in services where s.uuid == Pocket4P.bleServiceUUID {
            peripheral.discoverCharacteristics([Pocket4P.bleNotifyUUID, Pocket4P.bleWriteUUID], for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            if c.uuid == Pocket4P.bleNotifyUUID {
                notifyChar = c
                peripheral.setNotifyValue(true, for: c)
            } else if c.uuid == Pocket4P.bleWriteUUID {
                writeChar = c
            }
        }
        guard notifyChar != nil, writeChar != nil else {
            state = .failed
            log.add("FFF0 服务缺少 FFF4/FFF5 特征，可能不是 Pocket 系列", level: .err)
            return
        }
        state = .connected
        log.add("FFF4 通知已订阅 / FFF5 写通道就绪", level: .ok)
        triggerPairing()
        onConnected?()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Pocket4P.bleNotifyUUID,
              let data = characteristic.value, !data.isEmpty else { return }
        for msg in parser.feed([UInt8](data)) { onMessage?(msg) }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let e = error { log.add("BLE 写入失败：\(e.localizedDescription)", level: .warn) }
    }
}
