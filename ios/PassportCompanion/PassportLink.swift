@preconcurrency import CoreBluetooth
import Combine
import Foundation

struct NearbyPassport: Identifiable {
    let id: UUID
    let name: String
}

@MainActor
final class PassportLink: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle, scanning, connecting, pairing, sending, saved
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var nearby: [NearbyPassport] = []
    @Published private(set) var message: String?
    @Published private(set) var progress: Double = 0
    @Published private(set) var isConnected = false

    private let serviceID = CBUUID(string: "A833E843-6B6A-45C2-8976-986E832E7E10")
    private let inputID = CBUUID(string: "A833E843-6B6A-45C2-8976-986E832E7E11")
    private let outputID = CBUUID(string: "A833E843-6B6A-45C2-8976-986E832E7E12")
    private let rememberedBadge = "passport-last-badge"
    private var central: CBCentralManager?
    private var found: [UUID: CBPeripheral] = [:]
    private var active: CBPeripheral?
    private var input: CBCharacteristic?
    private var output: CBCharacteristic?
    private var snapshot: PreparedSnapshot?
    private var profileReceiver: ((CardProfile) -> Void)?
    private var profileBytes = Data()
    private var profileNext = false
    private var frame = Data()
    private var sent = 0
    private var outstanding = 0
    private var helloPending = false
    private var ready = false
    private var saveConfirmed = false
    private var timeout: Task<Void, Never>?
    private var pairingRetry: Task<Void, Never>?

    var busy: Bool { phase != .idle && phase != .saved }

    func begin(_ snapshot: PreparedSnapshot) {
        clearConnection()
        self.snapshot = snapshot
        startScan()
    }

    func readProfile(_ receive: @escaping (CardProfile) -> Void) {
        clearConnection()
        profileReceiver = receive
        startScan()
    }

    private func startScan() {
        message = nil
        progress = 0
        phase = .scanning
        armTimeout(seconds: 35, message: "没有找到工牌。在工牌首页长按确定，再试一次。")
        if let central {
            centralManagerDidUpdateState(central)
        } else {
            central = CBCentralManager(delegate: self, queue: nil)
        }
    }

    func connect(_ id: UUID) {
        guard phase == .scanning, let target = found[id], let central else { return }
        central.stopScan()
        active = target
        target.delegate = self
        phase = .connecting
        armTimeout(seconds: 50, message: "无法连接工牌。确认工牌在蓝牙同步页后再试。")
        central.connect(target)
    }

    func cancel() {
        clearConnection()
        phase = .idle
        message = nil
    }

    private func clearConnection() {
        timeout?.cancel()
        pairingRetry?.cancel()
        central?.stopScan()
        if let active { central?.cancelPeripheralConnection(active) }
        isConnected = false
        active = nil
        input = nil
        output = nil
        snapshot = nil
        profileReceiver = nil
        profileBytes.removeAll()
        profileNext = false
        frame = Data()
        found = [:]
        nearby = []
        sent = 0
        outstanding = 0
        helloPending = false
        ready = false
        saveConfirmed = false
    }

    private func failure(_ message: String) {
        clearConnection()
        phase = .idle
        self.message = message
    }

    private func armTimeout(seconds: UInt64, message: String) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            self?.failure(message)
        }
    }

    private func sendHello(to peripheral: CBPeripheral) {
        guard phase == .pairing, !helloPending, !ready, let input else { return }
        helloPending = true
        profileNext = false
        let command = profileReceiver != nil ? "GET" : snapshot?.profileOnly == true ? "CARD" :
            snapshot?.includesProfile == true ? "ALL" : "PING"
        peripheral.writeValue(Data("\nPASSPORT/1 \(command)\n".utf8), for: input, type: .withResponse)
    }

    private func advance(_ peripheral: CBPeripheral) {
        guard ready, !helloPending, outstanding == 0, let input, let snapshot else { return }
        if phase == .pairing {
            phase = .sending
            frame = snapshot.frame
            armTimeout(seconds: 30, message: "工牌未确认保存。请保持工牌靠近，重试同步。")
        }
        if sent == frame.count {
            if saveConfirmed { success(peripheral, snapshot) }
            return
        }
        let chunk = min(180, peripheral.maximumWriteValueLength(for: .withResponse), frame.count - sent)
        guard chunk > 0 else {
            failure("工牌当前无法接收蓝牙数据。")
            return
        }
        outstanding = chunk
        peripheral.writeValue(frame.subdata(in: sent..<(sent + chunk)), for: input, type: .withResponse)
    }

    private func success(_ peripheral: CBPeripheral, _ snapshot: PreparedSnapshot) {
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: rememberedBadge)
        clearConnection()
        let count = snapshot.eventCount + snapshot.tripCount
        let omitted = snapshot.omitted > 0 ? "，另有 \(snapshot.omitted) 项超出工牌容量" : ""
        let prefix = snapshot.includesProfile ? "名片已同步，" : ""
        message = snapshot.profileOnly ? "名片已同步到工牌。" :
            "\(prefix)已保存 \(count) 项日历和 \(snapshot.workCount) 项待办\(omitted)。"
        progress = 1
        phase = .saved
    }

    private func receiveProfileChunk(_ bytes: Data, from peripheral: CBPeripheral) {
        guard let marker = bytes.first, marker == 43 || marker == 61,
              profileBytes.count + bytes.count - 1 <= 4096 else {
            failure(String(data: bytes, encoding: .utf8) == "ERR FRAME"
                    ? "读取工牌名片需要 0.3.9 或更新固件。"
                    : "工牌未返回完整名片，请重试。")
            return
        }
        profileBytes.append(contentsOf: bytes.dropFirst())
        if marker == 43 {
            pairingRetry?.cancel()
            pairingRetry = Task { [weak self, weak peripheral] in
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                guard let self, let peripheral, self.profileReceiver != nil else { return }
                self.profileNext = true
                self.sendHello(to: peripheral)
            }
            return
        }
        do {
            let profile = try CardProfile.read(from: profileBytes)
            let receive = profileReceiver
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: rememberedBadge)
            clearConnection()
            receive?(profile)
            message = "已读取工牌名片。"
            phase = .saved
        } catch {
            failure("无法解析工牌名片，请重试。")
        }
    }
}

extension PassportLink: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard busy else { return }
        switch central.state {
        case .poweredOn:
            if phase == .scanning {
                central.scanForPeripherals(withServices: [serviceID])
            }
        case .poweredOff:
            failure("请打开 iPhone 蓝牙，再试一次。")
        case .unauthorized:
            failure("请在 iPhone 设置中允许随身管家使用蓝牙。")
        case .unsupported:
            failure("此设备不支持工牌所需的低功耗蓝牙。")
        case .resetting, .unknown:
            break
        @unknown default:
            failure("暂时无法使用蓝牙。")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard phase == .scanning, found[peripheral.identifier] == nil else { return }
        found[peripheral.identifier] = peripheral
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "AI Passport"
        nearby.append(NearbyPassport(id: peripheral.identifier, name: name))
        if UserDefaults.standard.string(forKey: rememberedBadge) == peripheral.identifier.uuidString {
            connect(peripheral.identifier)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard active?.identifier == peripheral.identifier, phase == .connecting else { return }
        isConnected = true
        peripheral.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard active?.identifier == peripheral.identifier else { return }
        failure("没有连接到工牌。请重新在工牌上开启蓝牙同步。")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard active?.identifier == peripheral.identifier else { return }
        failure("工牌在同步期间断开了，请重试。")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard active?.identifier == peripheral.identifier, phase == .connecting else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            failure("工牌没有开放随身管家的蓝牙同步服务。")
            return
        }
        peripheral.discoverCharacteristics([inputID, outputID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard active?.identifier == peripheral.identifier, phase == .connecting else { return }
        input = service.characteristics?.first(where: { $0.uuid == inputID && $0.properties.contains(.write) })
        output = service.characteristics?.first(where: { $0.uuid == outputID && $0.properties.contains(.indicate) })
        guard error == nil, input != nil, let output else {
            failure("工牌蓝牙服务不完整。请检查固件版本。")
            return
        }
        phase = .pairing
        armTimeout(seconds: 65, message: "蓝牙配对超时。请重新连接并输入工牌上的配对码。")
        peripheral.setNotifyValue(true, for: output)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard active?.identifier == peripheral.identifier, phase == .pairing, characteristic.uuid == outputID else { return }
        guard error == nil, characteristic.isNotifying else {
            failure("无法读取工牌的同步应答。")
            return
        }
        sendHello(to: peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard active?.identifier == peripheral.identifier, characteristic.uuid == inputID else { return }
        if helloPending {
            helloPending = false
            if let error {
                let code = error as NSError
                let securityErrors = [CBATTError.insufficientAuthentication.rawValue,
                                      CBATTError.insufficientEncryption.rawValue,
                                      CBATTError.insufficientEncryptionKeySize.rawValue]
                if code.domain == CBATTErrorDomain && securityErrors.contains(code.code) {
                    pairingRetry?.cancel()
                    pairingRetry = Task { [weak self, weak peripheral] in
                        do { try await Task.sleep(nanoseconds: 900_000_000) }
                        catch { return }
                        if let peripheral { self?.sendHello(to: peripheral) }
                    }
                } else {
                    failure("工牌拒绝了蓝牙握手。请在工牌上重新开启蓝牙同步。")
                }
                return
            }
        } else if outstanding > 0 {
            guard error == nil else {
                failure("传输中断。请靠近工牌后重试。")
                return
            }
            sent += outstanding
            outstanding = 0
            progress = Double(sent) / Double(frame.count)
        }
        if profileNext { sendHello(to: peripheral) }
        advance(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard active?.identifier == peripheral.identifier, characteristic.uuid == outputID else { return }
        if profileReceiver != nil, phase == .pairing, error == nil, let value = characteristic.value {
            receiveProfileChunk(value, from: peripheral)
            return
        }
        guard error == nil, let value = characteristic.value,
              let response = String(data: value, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            failure("无法读取工牌的同步应答。")
            return
        }
        let readyReply = snapshot?.profileOnly == true ? "PROFILE READY" :
            snapshot?.includesProfile == true ? "ALL READY" : "READY"
        if response == readyReply, phase == .pairing {
            ready = true
            pairingRetry?.cancel()
            advance(peripheral)
        } else if response == snapshot?.expectedReply, phase == .sending {
            saveConfirmed = true
            advance(peripheral)
        } else if response == "ERR SPACE" {
            failure(snapshot?.profileOnly == true ? "工牌保存空间不足。可先保留原头像，再同步姓名和岗位。" :
                "工牌保存空间不足。原有资料已保留，请少选一些日历后重试。")
        } else if response == "ERR FRAME", phase == .pairing, snapshot?.includesProfile == true {
            failure(snapshot?.profileOnly == true ? "工牌需要更新到 0.3.8 才能同步名片。" :
                "工牌需要更新到 0.3.10 才能一起同步名片、日历和待办。")
        } else if response.hasPrefix("ERR ") {
            failure("工牌未保存这批数据。请重新开启蓝牙同步再试。")
        }
    }
}
