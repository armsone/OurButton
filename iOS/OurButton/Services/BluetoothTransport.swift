@preconcurrency import CoreBluetooth
import CryptoKit
import Foundation

/// 보이소의 방식처럼 양쪽 기기가 동시에 BLE 송신기와 수신기로 동작한다.
/// iOS가 앱을 백그라운드에서 깨울 수 있도록 상태 복원 식별자도 사용한다.
@MainActor
final class BluetoothTransport: NSObject, CallTransport {
    private static let serviceUUID = CBUUID(string: "B0770001-7A4D-4F6B-9D7A-425554544F4E")
    private static let eventUUID = CBUUID(string: "B0770002-7A4D-4F6B-9D7A-425554544F4E")
    private static let centralRestoreID = "com.armsone.button.bluetooth.central"
    private static let peripheralRestoreID = "com.armsone.button.bluetooth.peripheral"

    private(set) var status: TransportStatus = .idle {
        didSet { if status != oldValue { onStatusChange?(status) } }
    }
    var onEvent: ((CallEvent) -> Void)?
    var onStatusChange: ((TransportStatus) -> Void)?

    private var space: FamilySpace?
    private var isStarted = false
    private lazy var centralManager = CBCentralManager(
        delegate: self,
        queue: nil,
        options: [CBCentralManagerOptionRestoreIdentifierKey: Self.centralRestoreID]
    )
    private lazy var peripheralManager = CBPeripheralManager(
        delegate: self,
        queue: nil,
        options: [CBPeripheralManagerOptionRestoreIdentifierKey: Self.peripheralRestoreID]
    )
    private var eventCharacteristic: CBMutableCharacteristic?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var subscribedCharacteristics: [UUID: CBCharacteristic] = [:]
    private var subscribedCentrals: [UUID: CBCentral] = [:]
    private struct PendingFragment {
        let data: Data
        let centrals: [CBCentral]?
    }
    private struct RecentOutgoing {
        let event: CallEvent
        let expiresAt: Date
    }
    private var pendingFragments: [PendingFragment] = []
    private var recentOutgoing: [UUID: RecentOutgoing] = [:]
    private var cachedPresence: [UUID: CallEvent] = [:]
    private var retryTasks: [UUID: Task<Void, Never>] = [:]
    private var maximumPayloadLength = 160
    private var reassembler = BluetoothCallReassembler()

    func start(space: FamilySpace, displayName: String) {
        stop()
        self.space = space
        isStarted = true

        // lazy manager를 생성하면 iOS가 이전 BLE 연결 상태도 복원해 준다.
        if centralManager.state == .poweredOn { startScanning() }
        if peripheralManager.state == .poweredOn { preparePeripheral() }
        updateStatus()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        if centralManager.state == .poweredOn {
            centralManager.stopScan()
            discoveredPeripherals.values.forEach { centralManager.cancelPeripheralConnection($0) }
        }
        if peripheralManager.state == .poweredOn {
            peripheralManager.stopAdvertising()
            peripheralManager.removeAllServices()
        }
        eventCharacteristic = nil
        discoveredPeripherals.removeAll()
        subscribedCharacteristics.removeAll()
        subscribedCentrals.removeAll()
        pendingFragments.removeAll()
        retryTasks.values.forEach { $0.cancel() }
        retryTasks.removeAll()
        recentOutgoing.removeAll()
        cachedPresence.removeAll()
        reassembler = BluetoothCallReassembler()
        space = nil
        status = .idle
    }

    func send(_ event: CallEvent) throws {
        guard event.kind != .voiceMessage else { throw TransportError.noPeers }
        guard let space, event.spaceID == space.id else {
            throw TransportError.noPeers
        }
        guard peripheralManager.state != .unsupported,
              peripheralManager.state != .unauthorized,
              peripheralManager.state != .poweredOff else { throw TransportError.noPeers }

        if event.kind == .presence {
            cachedPresence[event.senderID ?? event.id] = event
            transmit(event)
            return
        }
        // updateValue는 구독 중인 central이 없으면 실제 전달 없이 성공처럼 끝난다.
        guard !subscribedCentrals.isEmpty else { throw TransportError.noPeers }
        recentOutgoing[event.id] = RecentOutgoing(event: event, expiresAt: .now.addingTimeInterval(30))
        transmit(event)
        scheduleRetries(for: event)
    }

    /// 앱이 잠기거나 다시 활성화될 때 기존 연결을 버리지 않고 BLE 수신 경로를 재확인한다.
    func refreshConnections() {
        guard isStarted else { return }
        if centralManager.state == .poweredOn {
            startScanning()
            for peripheral in discoveredPeripherals.values {
                peripheral.delegate = self
                if peripheral.state == .disconnected {
                    connect(peripheral)
                } else if peripheral.state == .connected,
                          subscribedCharacteristics[peripheral.identifier] == nil {
                    peripheral.discoverServices([Self.serviceUUID])
                }
            }
        }
        if peripheralManager.state == .poweredOn {
            if eventCharacteristic == nil {
                preparePeripheral()
            } else if !peripheralManager.isAdvertising {
                startAdvertising()
            }
        }
        updateStatus()
    }

    private func preparePeripheral() {
        guard isStarted, peripheralManager.state == .poweredOn else { return }
        peripheralManager.stopAdvertising()
        peripheralManager.removeAllServices()
        let characteristic = CBMutableCharacteristic(
            type: Self.eventUUID,
            properties: [.notify],
            value: nil,
            permissions: []
        )
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [characteristic]
        eventCharacteristic = characteristic
        peripheralManager.add(service)
    }

    private func startScanning() {
        guard isStarted, centralManager.state == .poweredOn else { return }
        centralManager.scanForPeripherals(
            withServices: [Self.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    private func startAdvertising() {
        guard isStarted, peripheralManager.state == .poweredOn else { return }
        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID]
        ])
    }

    private func connect(_ peripheral: CBPeripheral) {
        guard isStarted, centralManager.state == .poweredOn,
              peripheral.state == .disconnected else { return }
        centralManager.connect(
            peripheral,
            options: [CBConnectPeripheralOptionEnableAutoReconnect: true]
        )
    }

    private func flush(_ characteristic: CBMutableCharacteristic) {
        while let fragment = pendingFragments.first {
            guard peripheralManager.updateValue(
                fragment.data,
                for: characteristic,
                onSubscribedCentrals: fragment.centrals
            ) else { return }
            pendingFragments.removeFirst()
        }
    }

    /// 잠금 상태에서 늦게 깨어 구독하는 기기도 받을 수 있도록 짧은 시간 재전송한다.
    private func scheduleRetries(for event: CallEvent) {
        retryTasks[event.id]?.cancel()
        retryTasks[event.id] = Task { [weak self] in
            for delay in [1.0, 2.0, 4.0, 8.0, 12.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                self.transmit(event)
            }
            guard let self else { return }
            self.retryTasks.removeValue(forKey: event.id)
            self.pruneRecentOutgoing()
        }
    }

    private func transmit(_ event: CallEvent, to centrals: [CBCentral]? = nil) {
        guard let space, let characteristic = eventCharacteristic,
              let fragments = try? BluetoothCallCodec.fragments(
                for: event,
                secret: space.secret,
                maximumPayloadLength: maximumPayloadLength
              ) else { return }
        pendingFragments.append(contentsOf: fragments.map {
            PendingFragment(data: $0, centrals: centrals)
        })
        flush(characteristic)
    }

    private func pruneRecentOutgoing() {
        let now = Date()
        recentOutgoing = recentOutgoing.filter { $0.value.expiresAt > now }
    }

    private func updateStatus() {
        guard isStarted else {
            status = .idle
            return
        }
        let count = max(subscribedCentrals.count, subscribedCharacteristics.count)
        status = count > 0 ? .connected(peerCount: count) : .searching
    }

    private func accept(_ data: Data, peerID: String) {
        guard let combined = reassembler.append(data, peerID: peerID),
              let space,
              let event = try? BluetoothCallCodec.open(combined, secret: space.secret),
              event.spaceID == space.id else { return }
        onEvent?(event)
    }
}

extension BluetoothTransport: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { startScanning() }
        updateStatus()
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        for peripheral in peripherals {
            discoveredPeripherals[peripheral.identifier] = peripheral
            peripheral.delegate = self
            if peripheral.state == .connected {
                peripheral.discoverServices([Self.serviceUUID])
            } else if isStarted {
                connect(peripheral)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isStarted else { return }
        discoveredPeripherals[peripheral.identifier] = peripheral
        peripheral.delegate = self
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard isStarted else { return }
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        subscribedCharacteristics.removeValue(forKey: peripheral.identifier)
        updateStatus()
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        subscribedCharacteristics.removeValue(forKey: peripheral.identifier)
        updateStatus()
        if !isReconnecting {
            connect(peripheral)
        }
    }
}

extension BluetoothTransport: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else { return }
        peripheral.services?.filter { $0.uuid == Self.serviceUUID }.forEach {
            peripheral.discoverCharacteristics([Self.eventUUID], for: $0)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil else { return }
        for characteristic in service.characteristics ?? [] where characteristic.uuid == Self.eventUUID {
            subscribedCharacteristics[peripheral.identifier] = characteristic
            peripheral.setNotifyValue(true, for: characteristic)
        }
        updateStatus()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if error != nil || !characteristic.isNotifying {
            subscribedCharacteristics.removeValue(forKey: peripheral.identifier)
        }
        updateStatus()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == Self.eventUUID,
              let value = characteristic.value else { return }
        accept(value, peerID: peripheral.identifier.uuidString)
    }
}

extension BluetoothTransport: @preconcurrency CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .poweredOn { preparePeripheral() }
        updateStatus()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, willRestoreState dict: [String: Any]) {
        let services = dict[CBPeripheralManagerRestoredStateServicesKey] as? [CBMutableService] ?? []
        eventCharacteristic = services
            .flatMap { $0.characteristics ?? [] }
            .compactMap { $0 as? CBMutableCharacteristic }
            .first { $0.uuid == Self.eventUUID }
        if isStarted, eventCharacteristic == nil, peripheral.state == .poweredOn {
            preparePeripheral()
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard isStarted, error == nil else { return }
        startAdvertising()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        subscribedCentrals[central.identifier] = central
        maximumPayloadLength = min(maximumPayloadLength, central.maximumUpdateValueLength)
        pruneRecentOutgoing()
        for presence in cachedPresence.values {
            transmit(presence, to: [central])
        }
        for recent in recentOutgoing.values {
            transmit(recent.event, to: [central])
        }
        updateStatus()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        subscribedCentrals.removeValue(forKey: central.identifier)
        pendingFragments.removeAll { pending in
            pending.centrals?.contains(where: { $0.identifier == central.identifier }) == true
        }
        updateStatus()
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        if let characteristic = eventCharacteristic { flush(characteristic) }
    }
}

enum BluetoothCallCodecError: Error {
    case invalidFrame
}

enum BluetoothCallCodec {
    private static let headerLength = 9

    static func seal(_ event: CallEvent, secret: String) throws -> Data {
        let encoded = try CallEventCoder.encode(event)
        guard let combined = try AES.GCM.seal(encoded, using: key(secret)).combined else {
            throw BluetoothCallCodecError.invalidFrame
        }
        return combined
    }

    static func open(_ combined: Data, secret: String) throws -> CallEvent {
        let box = try AES.GCM.SealedBox(combined: combined)
        return try CallEventCoder.decode(try AES.GCM.open(box, using: key(secret)))
    }

    static func fragments(for event: CallEvent, secret: String,
                          maximumPayloadLength: Int) throws -> [Data] {
        let chunkLength = max(1, maximumPayloadLength - headerLength)
        let combined = try seal(event, secret: secret)
        let count = Int(ceil(Double(combined.count) / Double(chunkLength)))
        guard count > 0, count <= Int(UInt16.max) else {
            throw BluetoothCallCodecError.invalidFrame
        }
        let messageID = UInt32.random(in: .min ... .max)
        return (0..<count).map { index in
            let lower = index * chunkLength
            let upper = min(combined.count, lower + chunkLength)
            var fragment = Data([1])
            fragment.append(contentsOf: messageID.bigEndianBytes)
            fragment.append(contentsOf: UInt16(index).bigEndianBytes)
            fragment.append(contentsOf: UInt16(count).bigEndianBytes)
            fragment.append(combined[lower..<upper])
            return fragment
        }
    }

    private static func key(_ secret: String) -> SymmetricKey {
        let material = Data("button-ble-v1|\(secret)".utf8)
        return SymmetricKey(data: Data(SHA256.hash(data: material)))
    }
}

struct BluetoothCallReassembler {
    private struct Pending {
        let count: Int
        let createdAt: Date
        var chunks: [Int: Data]
    }
    private var pending: [String: Pending] = [:]

    mutating func append(_ fragment: Data, peerID: String, now: Date = .now) -> Data? {
        pending = pending.filter { now.timeIntervalSince($0.value.createdAt) < 15 }
        guard fragment.count >= 9, fragment[fragment.startIndex] == 1 else { return nil }
        let messageID = fragment.readUInt32(at: 1)
        let index = Int(fragment.readUInt16(at: 5))
        let count = Int(fragment.readUInt16(at: 7))
        guard count > 0, index >= 0, index < count else { return nil }

        let key = "\(peerID)|\(messageID)"
        var value = pending[key] ?? Pending(count: count, createdAt: now, chunks: [:])
        guard value.count == count else {
            pending.removeValue(forKey: key)
            return nil
        }
        value.chunks[index] = Data(fragment.dropFirst(9))
        pending[key] = value
        guard value.chunks.count == count else { return nil }

        var combined = Data()
        for chunk in 0..<count {
            guard let data = value.chunks[chunk] else { return nil }
            combined.append(data)
        }
        pending.removeValue(forKey: key)
        return combined
    }
}

private extension FixedWidthInteger {
    var bigEndianBytes: [UInt8] {
        withUnsafeBytes(of: bigEndian) { Array($0) }
    }
}

private extension Data {
    func readUInt16(at offset: Int) -> UInt16 {
        (UInt16(self[startIndex + offset]) << 8) | UInt16(self[startIndex + offset + 1])
    }

    func readUInt32(at offset: Int) -> UInt32 {
        (UInt32(self[startIndex + offset]) << 24)
            | (UInt32(self[startIndex + offset + 1]) << 16)
            | (UInt32(self[startIndex + offset + 2]) << 8)
            | UInt32(self[startIndex + offset + 3])
    }
}
