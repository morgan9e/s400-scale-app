@preconcurrency import CoreBluetooth
import Foundation

public enum ScaleAdvert {
    static let mibeaconDeviceID: UInt16 = 0x4FC2

    public static func matches(name: String?, serviceData: Data?) -> Bool {
        if let serviceData, serviceData.count >= 4 {
            let bytes = Array(serviceData.prefix(4))
            if UInt16(bytes[2]) | UInt16(bytes[3]) << 8 == mibeaconDeviceID { return true }
        }
        return name?.contains("Scale S400") == true
    }
}

public final class BluetoothScaleLink: NSObject, ScaleTransport, @unchecked Sendable {
    private static let serviceUUID = CBUUID(string: "FE95")
    private static let powerOnTimeout: TimeInterval = 60
    private static let scanTimeout: TimeInterval = 40
    private static let connectTimeout: TimeInterval = 30
    private static let disconnectTimeout: TimeInterval = 2
    private static let settleTime: Duration = .milliseconds(300)

    private struct PendingWrite {
        let data: Data
        let characteristic: CBCharacteristic
        let continuation: CheckedContinuation<Void, Error>
    }

    private let queue = DispatchQueue(label: "dev.m4n.s400.bluetooth")
    private let mailboxes: [ScaleChannel: Mailbox]

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var remembered: UUID?
    private var isScanning = false
    private var characteristics: [ScaleChannel: CBCharacteristic] = [:]
    private var subscriptionsLeft = 0
    private var writes: [PendingWrite] = []

    private var pending: CheckedContinuation<Void, Error>?
    private var pendingTimeout: DispatchWorkItem?
    private var disconnectWaiter: CheckedContinuation<Void, Never>?

    public override init() {
        mailboxes = Dictionary(uniqueKeysWithValues: ScaleChannel.allCases.map { ($0, Mailbox()) })
        super.init()
    }

    public func connect(
        remembered: UUID?,
        progress: @Sendable (FetchProgress) -> Void = { _ in }
    ) async throws -> UUID {
        try await waitForStep(timeout: Self.powerOnTimeout, orThrow: .bluetoothOff) { [self] in
            self.remembered = remembered
            central = CBCentralManager(delegate: self, queue: queue)
        }

        progress(.searching)
        try await waitForStep(timeout: Self.scanTimeout, orThrow: .scaleNotFound) { [self] in
            isScanning = true
            central?.scanForPeripherals(withServices: nil)
        }

        progress(.connecting)
        let identifier: UUID = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let peripheral else {
                    continuation.resume(throwing: ScaleError.scaleNotFound)
                    return
                }
                continuation.resume(returning: peripheral.identifier)
            }
        }
        try await waitForStep(timeout: Self.connectTimeout, orThrow: .connectionFailed) { [self] in
            guard let central, let peripheral else {
                finishStep(.failure(ScaleError.scaleNotFound))
                return
            }
            peripheral.delegate = self
            central.connect(peripheral)
        }

        try await Task.sleep(for: Self.settleTime)
        return identifier
    }

    public func disconnect() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                stopScanning()
                guard let central, let peripheral, peripheral.state != .disconnected else {
                    continuation.resume()
                    return
                }
                disconnectWaiter = continuation
                central.cancelPeripheralConnection(peripheral)
                queue.asyncAfter(deadline: .now() + Self.disconnectTimeout) { [self] in
                    resumeDisconnectWaiter()
                }
            }
        }
    }

    public func write(_ data: Data, to channel: ScaleChannel) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard let characteristic = characteristics[channel], peripheral?.state == .connected else {
                    continuation.resume(throwing: ScaleError.disconnected)
                    return
                }
                writes.append(PendingWrite(data: data, characteristic: characteristic, continuation: continuation))
                flushWrites()
            }
        }
    }

    public func receive(on channel: ScaleChannel, timeout: Duration) async throws -> Data {
        try await mailboxes[channel]!.next(timeout: timeout)
    }

    private func flushWrites() {
        guard let peripheral else { return }
        while let next = writes.first, peripheral.canSendWriteWithoutResponse {
            writes.removeFirst()
            peripheral.writeValue(next.data, for: next.characteristic, type: .withoutResponse)
            next.continuation.resume()
        }
    }

    private func waitForStep(
        timeout: TimeInterval,
        orThrow error: ScaleError,
        start: @escaping @Sendable () -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                pending = continuation
                let expiry = DispatchWorkItem { [weak self] in
                    self?.finishStep(.failure(error))
                }
                pendingTimeout = expiry
                queue.asyncAfter(deadline: .now() + timeout, execute: expiry)
                start()
            }
        }
    }

    private func finishStep(_ result: Result<Void, Error>) {
        stopScanning()
        pendingTimeout?.cancel()
        pendingTimeout = nil
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }

    private func stopScanning() {
        guard isScanning else { return }
        isScanning = false
        central?.stopScan()
    }

    private func failEverything(_ error: ScaleError) {
        finishStep(.failure(error))
        let waiting = writes
        writes = []
        waiting.forEach { $0.continuation.resume(throwing: error) }
        mailboxes.values.forEach { $0.fail(error) }
    }

    private func resumeDisconnectWaiter() {
        let waiter = disconnectWaiter
        disconnectWaiter = nil
        waiter?.resume()
    }
}

extension BluetoothScaleLink: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: finishStep(.success(()))
        case .poweredOff: failEverything(.bluetoothOff)
        case .unauthorized: failEverything(.bluetoothDenied)
        case .unsupported: failEverything(.bluetoothUnsupported)
        default: break
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard isScanning, remembered == nil || remembered == peripheral.identifier else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        guard ScaleAdvert.matches(name: name, serviceData: serviceData?[Self.serviceUUID]) else { return }
        self.peripheral = peripheral
        finishStep(.success(()))
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.serviceUUID])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        failEverything(.connectionFailed)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        failEverything(.disconnected)
        resumeDisconnectWaiter()
    }
}

extension BluetoothScaleLink: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            finishStep(.failure(ScaleError.unexpectedLayout))
            return
        }
        peripheral.discoverCharacteristics(nil, for: service)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let found = service.characteristics ?? []
        for channel in ScaleChannel.allCases {
            guard let match = found.first(where: { $0.uuid == CBUUID(string: channel.rawValue) }),
                  match.properties.contains(.writeWithoutResponse) else {
                finishStep(.failure(ScaleError.unexpectedLayout))
                return
            }
            characteristics[channel] = match
        }
        let notifying = found.filter { !$0.properties.isDisjoint(with: [.notify, .indicate]) }
        subscriptionsLeft = notifying.count
        notifying.forEach { peripheral.setNotifyValue(true, for: $0) }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if error != nil, characteristics.values.contains(where: { $0.uuid == characteristic.uuid }) {
            finishStep(.failure(ScaleError.connectionFailed))
            return
        }
        subscriptionsLeft -= 1
        if subscriptionsLeft == 0 { finishStep(.success(())) }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let value = characteristic.value,
              let channel = characteristics.first(where: { $0.value.uuid == characteristic.uuid })?.key else {
            return
        }
        mailboxes[channel]?.push(value)
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        flushWrites()
    }
}
