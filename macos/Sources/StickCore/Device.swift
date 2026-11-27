import Foundation
import CoreBluetooth
import IOKit.hid
import AppKit

/// Чтение данных с IQOS ILUMA по Bluetooth LE или USB (кабель от зарядки).
/// Своя реализация по открытому описанию протокола (UUID, команды, форматы кадров).
public final class IQOSDevice: NSObject, ObservableObject {
    public enum Phase: Equatable {
        case idle, unauthorized, poweredOff, scanning, connecting, reading
        case failed(String)
    }

    public enum Link: String, Codable { case ble = "Bluetooth", usb = "USB" }

    public struct Reading: Codable, Equatable {
        public init(battery: Int? = nil, puffCount: Int? = nil, counters: [String: Int] = [:], link: Link = .ble, date: Date,
                    holderSerial: String? = nil, caseSerial: String? = nil, holderBattery: Int? = nil, caseBattery: Int? = nil) {
            self.battery = battery; self.puffCount = puffCount; self.counters = counters; self.link = link; self.date = date
            self.holderSerial = holderSerial; self.caseSerial = caseSerial
            self.holderBattery = holderBattery; self.caseBattery = caseBattery
        }
        /// Holder serial: the stick counter is kept per holder.
        public var holderSerial: String?
        public var caseSerial: String?
        public var holderBattery: Int?
        public var caseBattery: Int?
        public var battery: Int?
        /// Счётчик с тегом 0x8E (у ILUMA i; смысл не подтверждён). Для других моделей см. counters.
        public var puffCount: Int?
        /// Все счётчики телеметрии: «адрес-тег» в hex (например C0-1E — зарядка, C9-8E — держатель?) → значение.
        public var counters: [String: Int] = [:]
        public var link: Link = .ble
        public var date: Date
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var deviceName: String? = UserDefaults.standard.string(forKey: Keys.name)
    @Published public private(set) var lastReading: Reading?
    @Published public private(set) var usbAttached = false

    /// Вызывается после удачного чтения (на главном потоке).
    public var onReading: ((Reading) -> Void)?

    /// Есть ли что опрашивать: запомненное по Bluetooth устройство или подключённый кабель.
    public var isRemembered: Bool { savedIdentifier != nil || usbAttached }
    public var isBusy: Bool { [.scanning, .connecting, .reading].contains(phase) }

    private enum UUIDs {
        static let battery = CBUUID(string: "f8a54120-b041-11e4-9be7-0002a5d5c51b")
        static let scp     = CBUUID(string: "e16c6e20-b041-11e4-a4c3-0002a5d5c51b")
        static let core    = CBUUID(string: "daebb240-b041-11e4-9e45-0002a5d5c51b")
    }
    private enum Keys { static let id = "iqos.peripheral.id", name = "iqos.peripheral.name" }

    // Общее
    private var link: Link = .ble
    private var queue: [[UInt8]] = []
    private var current: [UInt8]?
    private var replyTimeout: DispatchWorkItem?
    private var syncTimeout: DispatchWorkItem?
    private var pending = Reading(date: Date())

    // Bluetooth
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var batteryChar: CBCharacteristic?
    private var scpChar: CBCharacteristic?
    private var assembler = BLEFrameAssembler()
    private var wantsSync = false
    private var triedDirect = false
    private var seenDuringScan = Set<UUID>()

    // USB
    private var hidManager: IOHIDManager?
    private var usbDevice: IOHIDDevice?
    private let usbBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: USBFraming.reportSize)
    private var usbCollector = USBFraming.Collector()

    private var savedIdentifier: UUID? {
        get { UserDefaults.standard.string(forKey: Keys.id).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: Keys.id) }
    }

    private static let supportDir: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StickTracker", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    public static let logURL = supportDir.appendingPathComponent("ble.log")
    public static let countersURL = supportDir.appendingPathComponent("counters.jsonl")

    public init(demo: Bool = false) {
        super.init()
        if demo {
            deviceName = "IQOS ILUMA i PRIME"
            usbAttached = true
            lastReading = Reading(battery: 58, puffCount: 4605,
                                  counters: ["C9-8E": 4605, "C0-1E": 3562, "C9-20": 3557],
                                  link: .usb, date: Date().addingTimeInterval(-120))
            return
        }
        startUSBWatch()
    }

    /// Только для снимков интерфейса: подставить состояние устройства.
    public func setDemoState(reading: Reading?, usb: Bool, phase: Phase = .idle) {
        lastReading = reading
        usbAttached = usb
        self.phase = phase
    }

    // MARK: публичные действия

    /// Подключиться, прочитать данные и отключиться. Если есть кабель — читаем по USB.
    public func sync() {
        guard !isBusy else { return }
        // Колбэк подключения мог потеряться (сон Mac и т. п.) — сначала сами смотрим, нет ли кабеля.
        if usbDevice == nil { rescanUSB(syncOnFind: false) }
        pending = Reading(date: Date())
        if usbDevice != nil {
            wantsSync = false // отложенный запрос по Bluetooth больше не нужен
            link = .usb
            pending.link = .usb
            log("Reading over USB")
            armSyncTimeout(seconds: 10)
            beginReading()
            return
        }
        link = .ble
        wantsSync = true
        triedDirect = false
        if let central { startIfReady(central) }
        else { central = CBCentralManager(delegate: self, queue: .main) } // запросит доступ к Bluetooth
    }

    public func forget() {
        finishWith(phase: .idle)
        savedIdentifier = nil
        UserDefaults.standard.removeObject(forKey: Keys.name)
        deviceName = usbAttached ? deviceName : nil
        lastReading = nil
        log("Device forgotten")
    }

    // MARK: общий обмен командами

    private func beginReading() {
        phase = .reading
        if link == .ble, let b = batteryChar { peripheral?.readValue(for: b) }
        // Опрашиваем оба адреса: 0xC0 (похоже, зарядка) и 0xC9 (похоже, держатель — отвечает, только если он на связи).
        queue = [SCP.telemetryCommand, SCP.telemetryCommandAlt, SCP.holderSerial, SCP.caseSerial]
        sendNext()
    }

    private func sendNext() {
        replyTimeout?.cancel()
        guard !queue.isEmpty else { complete(); return }
        let cmd = queue.removeFirst()
        current = cmd
        log("→ \(SCP.hex(cmd))")
        let ok: Bool
        switch link {
        case .ble: ok = bleWrite(cmd)
        case .usb: ok = usbWrite(cmd)
        }
        guard ok else { current = nil; sendNext(); return }
        let work = DispatchWorkItem { [weak self] in
            self?.log("No answer to the command (address \(String(format: "%02X", cmd[1])))")
            self?.current = nil
            self?.sendNext()
        }
        replyTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// Целый кадр от устройства (с префиксом 0x00).
    private func handleFrame(_ f: [UInt8]) {
        log("← \(SCP.hex(f))")
        guard let cmd = current, SCP.matches(command: cmd, response: f) else { return } // чужое уведомление
        guard SCP.isValid(f) else { log("Bad checksum, waiting for a retry"); return }
        current = nil
        if SCP.isDeviceError(f) {
            log("The device returned an error")
        } else if let c = SCP.telemetryCounters(f) {
            let addr = String(format: "%02X", cmd[1])
            for (tag, v) in c { pending.counters["\(addr)-" + String(format: "%02X", tag)] = v }
            if let p = c[0x8E] { pending.puffCount = p }
        } else if let p = SCP.registerPayload(f) {
            switch cmd {
            case SCP.holderSerial: pending.holderSerial = SCP.payloadASCII(p)
            case SCP.caseSerial: pending.caseSerial = SCP.payloadASCII(p)
            default: break
            }
        }
        sendNext()
    }

    private func complete() {
        pending.date = Date()
        if link == .ble { pending.caseBattery = pending.battery } // the Bluetooth battery characteristic is the case
        let r = pending
        let ok = !r.counters.isEmpty || r.battery != nil
        log("Done (\(r.link.rawValue)): battery \(r.battery.map(String.init) ?? "—"), counters \(r.counters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
        finishWith(phase: ok ? .idle : .failed("Connected, but no data arrived"))
        guard ok else { return }
        lastReading = r
        appendCounters(r)
        onReading?(r)
    }

    private func armSyncTimeout(seconds: Double) {
        syncTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.syncTimedOut() }
        syncTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func syncTimedOut() {
        if link == .ble, phase == .connecting, triedDirect {
            log("The saved device did not answer, scanning")
            if let p = peripheral { central?.cancelPeripheralConnection(p) }
            peripheral = nil
            wantsSync = true
            armSyncTimeout(seconds: 20)
            if let c = central { startIfReady(c) }
            return
        }
        let msg: String
        switch phase {
        case .scanning: msg = "Not found. Wake the ILUMA (open the cap or press the button) and turn off Bluetooth in the phone app."
        default: msg = "The device did not answer"
        }
        log("Timeout: \(msg)")
        finishWith(phase: .failed(msg))
    }

    private func finishWith(phase newPhase: Phase) {
        syncTimeout?.cancel(); replyTimeout?.cancel()
        queue.removeAll(); current = nil
        assembler.reset()
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil; batteryChar = nil; scpChar = nil
        phase = newPhase
    }

    // MARK: Bluetooth

    private func startIfReady(_ c: CBCentralManager) {
        guard wantsSync else { return }
        // Пока ждали Bluetooth, появился кабель — читаем по нему.
        guard usbDevice == nil else { wantsSync = false; return }
        switch c.state {
        case .poweredOn: break
        case .unauthorized: phase = .unauthorized; wantsSync = false; return
        case .poweredOff: phase = .poweredOff; wantsSync = false; return
        default: return // ждём смены состояния
        }
        wantsSync = false
        if syncTimeout == nil || syncTimeout!.isCancelled { armSyncTimeout(seconds: 30) }
        if !triedDirect, let id = savedIdentifier, let p = c.retrievePeripherals(withIdentifiers: [id]).first {
            triedDirect = true
            log("Connecting to the saved device \(p.name ?? id.uuidString)")
            bleConnect(p)
        } else if let p = c.retrieveConnectedPeripherals(withServices: [UUIDs.core]).first {
            // Уже подключено к системе — в рекламе его не будет.
            log("Already connected to this Mac: \(p.name ?? p.identifier.uuidString)")
            deviceName = p.name ?? deviceName
            bleConnect(p)
        } else {
            log("Scanning for IQOS devices…")
            phase = .scanning
            seenDuringScan = []
            c.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    private func bleConnect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        phase = .connecting
        central?.connect(p, options: nil)
    }

    private func bleWrite(_ cmd: [UInt8]) -> Bool {
        guard let p = peripheral, let scp = scpChar else { return false }
        p.writeValue(Data(cmd), for: scp, type: .withResponse)
        return true
    }

    // MARK: USB

    private func startUSBWatch() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // Все HID-устройства Philip Morris (у разных моделей может быть разный ProductID).
        IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: USBFraming.vendorID,
                                          kIOHIDPrimaryUsagePageKey: 0xFF00] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<IQOSDevice>.fromOpaque(ctx).takeUnretainedValue().usbAdded(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<IQOSDevice>.fromOpaque(ctx).takeUnretainedValue().usbRemoved(device)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        if r != kIOReturnSuccess { log(String(format: "USB: cannot open the HID manager (0x%08X)", r)) }
        hidManager = m
        // После сна Mac USB-устройства переподключаются — проверяем кабель заново.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.rescanUSB(syncOnFind: true) }
        }
    }

    /// Найти уже подключённый по USB IQOS, даже если колбэк подключения не пришёл.
    private func rescanUSB(syncOnFind: Bool) {
        guard usbDevice == nil, let m = hidManager,
              let set = IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>, let dev = set.first else { return }
        log("USB: device found on re-check")
        usbAdded(dev, syncAfter: syncOnFind)
    }

    private func usbAdded(_ device: IOHIDDevice, syncAfter: Bool = true) {
        guard usbDevice == nil else { return }
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "IQOS (USB)"
        let r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == kIOReturnSuccess else {
            log(String(format: "USB: %@ found but could not be opened (0x%08X)", name, r))
            return
        }
        usbDevice = device
        usbAttached = true
        deviceName = name
        log("USB: connected \(name)")
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, usbBuffer, USBFraming.reportSize, { ctx, _, _, _, reportID, report, length in
            guard let ctx else { return }
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            Unmanaged<IQOSDevice>.fromOpaque(ctx).takeUnretainedValue().usbReport(id: reportID, bytes)
        }, ctx)
        // Кабель появился посреди чтения по Bluetooth — бросаем Bluetooth и читаем по USB.
        if wantsSync || (isBusy && link == .ble) {
            log("USB appeared — switching from Bluetooth")
            wantsSync = false
            finishWith(phase: .idle)
        }
        // Подключили кабель — читаем, если за пару секунд он не отвалился (разъём может «дребезжать»).
        if syncAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.usbDevice == device else { return }
                self.sync()
            }
        }
    }

    private func usbRemoved(_ device: IOHIDDevice) {
        guard device == usbDevice else { return }
        usbDevice = nil
        usbAttached = false
        usbCollector = USBFraming.Collector()
        log("USB: disconnected")
        if isBusy && link == .usb { finishWith(phase: .failed("Cable disconnected")) }
    }

    private func usbReport(id: UInt32, _ raw: [UInt8]) {
        var bytes = raw
        // В зависимости от драйвера ID отчёта может прийти отдельно от данных.
        if id != 0, bytes.first != UInt8(truncatingIfNeeded: id) { bytes = [UInt8(truncatingIfNeeded: id)] + bytes }
        if let frame = usbCollector.push(bytes) { handleFrame(frame) }
    }

    private func usbWrite(_ cmd: [UInt8]) -> Bool {
        guard let dev = usbDevice, let report = USBFraming.encode(cmd) else { return false }
        var r = report.withUnsafeBufferPointer {
            IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(report[0]), $0.baseAddress!, $0.count)
        }
        if r != kIOReturnSuccess {
            // Запасной вариант: без байта ID в буфере.
            let body = Array(report.dropFirst())
            r = body.withUnsafeBufferPointer {
                IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(report[0]), $0.baseAddress!, $0.count)
            }
        }
        if r != kIOReturnSuccess { log(String(format: "USB: send error (0x%08X)", r)) }
        return r == kIOReturnSuccess
    }

    // MARK: журнал

    private func appendCounters(_ r: Reading) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        guard var data = try? enc.encode(r) else { return }
        data.append(0x0A)
        append(data, to: Self.countersURL)
    }

    private func log(_ s: String) {
        let line = "\(Date().formatted(date: .numeric, time: .standard))  \(s)\n"
        append(Data(line.utf8), to: Self.logURL)
    }

    private func append(_ data: Data, to url: URL) {
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - CoreBluetooth

extension IQOSDevice: CBCentralManagerDelegate, CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ c: CBCentralManager) {
        log("Bluetooth: state \(c.state.rawValue)")
        if c.state == .unauthorized { phase = .unauthorized }
        else if c.state == .poweredOff { phase = .poweredOff }
        startIfReady(c)
    }

    public func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        let services = (ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (ad[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        if seenDuringScan.insert(p.identifier).inserted {
            let mfg = (ad[CBAdvertisementDataManufacturerDataKey] as? Data).map { SCP.hex([UInt8]($0.prefix(12))) } ?? "—"
            log("  seen: “\(name.isEmpty ? "no name" : name)” RSSI \(rssi) services \(services.map(\.uuidString)) manufacturer \(mfg)")
        }
        guard name.uppercased().contains("IQOS") || services.contains(UUIDs.core) else { return }
        log("Found: \(name.isEmpty ? "IQOS by service UUID" : name) (RSSI \(rssi))")
        c.stopScan()
        if !name.isEmpty { deviceName = name } else if deviceName?.isEmpty ?? true { deviceName = "IQOS ILUMA" }
        bleConnect(p)
    }

    public func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        log("Connected, discovering services")
        savedIdentifier = p.identifier
        if let n = p.name, !n.isEmpty { deviceName = n }
        UserDefaults.standard.set(deviceName, forKey: Keys.name)
        p.discoverServices(nil)
    }

    public func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log("Connection error: \(error?.localizedDescription ?? "?")")
        finishWith(phase: .failed("Could not connect"))
    }

    public func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if let error { log("Disconnected: \(error.localizedDescription)") }
        if isBusy, link == .ble, phase != .scanning { finishWith(phase: .failed("Connection lost")) }
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
    }

    public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for ch in s.characteristics ?? [] {
            if ch.uuid == UUIDs.battery { batteryChar = ch }
            if ch.uuid == UUIDs.scp, scpChar == nil {
                scpChar = ch
                log("Found the command channel, subscribing")
                p.setNotifyValue(true, for: ch) // подписка до первой команды
            }
        }
    }

    public func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard ch.uuid == UUIDs.scp else { return }
        if let error {
            log("Could not subscribe: \(error.localizedDescription)")
            finishWith(phase: .failed("The device refused the subscription"))
            return
        }
        beginReading()
    }

    public func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let data = ch.value else { return }
        let bytes = [UInt8](data)
        if ch.uuid == UUIDs.battery {
            log("Battery: \(SCP.hex(bytes))")
            if bytes.count >= 3 { pending.battery = Int(bytes[2]) }
        } else if ch.uuid == UUIDs.scp {
            if let frame = assembler.push(bytes) { handleFrame(frame) }
        }
    }
}
