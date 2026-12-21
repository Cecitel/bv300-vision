import SwiftUI
import CoreBluetooth
import AVFoundation
import AppIntents
import UIKit
import NetworkExtension
import Network

enum XVisionConfig {
    static let apiURL = URL(string: "https://www.cecitel.fr/xVision.php")!
    static let apiToken = "jTghS4mtC7zVQi925d8fvP3WLIZRnpAw"
    static let glassesWifiSSID = "xVision"
    static let glassesWifiPassword = "12345678"
    static let serviceFEA8 = CBUUID(string: "FEA8")
    static let notifyCharFE10 = CBUUID(string: "FE10")
    static let writeCharFE11 = CBUUID(string: "FE11")
    static let moYoungMagic: [UInt8] = [0x4D, 0x59]
    static let takePhotoModel: UInt8 = 2
    static let takePhotoFeature: UInt8 = 0
}

enum ObservationMode: String, Sendable {
    case standard
    case ocr
    case detail

    var maxDimension: CGFloat {
        switch self {
        case .standard: return 1280
        case .ocr: return 2048
        case .detail: return 1920
        }
    }

    var jpegQuality: CGFloat {
        switch self {
        case .standard: return 0.78
        case .ocr: return 0.88
        case .detail: return 0.85
        }
    }

    var captureAnnouncement: String {
        switch self {
        case .standard: return "Prise de photo avec les lunettes."
        case .ocr: return "Prise de photo pour lecture du texte."
        case .detail: return "Prise de photo détaillée."
        }
    }

    func analysisAnnouncement(photoNumber: Int) -> String {
        switch self {
        case .standard:
            return photoNumber > 0
                ? "Analyse de la photo HD numéro \(photoNumber) en cours."
                : "Analyse de la photo HD en cours."
        case .ocr:
            return "Lecture du texte en cours."
        case .detail:
            return "Analyse détaillée en cours."
        }
    }
}

private func pathInterfaceLabel(_ path: Network.NWPath) -> String {
    if path.usesInterfaceType(.wifi) { return "wifi" }
    if path.usesInterfaceType(.cellular) { return "cellular" }
    if path.usesInterfaceType(.wiredEthernet) { return "ethernet" }
    return "autre"
}

private func isInternetPathReady(_ path: Network.NWPath, avoidingGateway: String?) -> Bool {
    guard path.status == .satisfied else { return false }
    if let gwToAvoid = avoidingGateway, !gwToAvoid.isEmpty {
        let stillOnGlassesGateway = path.gateways.contains { endpoint in
            switch endpoint {
            case .hostPort(let host, _):
                let desc = "\(host)"
                return desc == gwToAvoid || desc.hasPrefix(gwToAvoid + "%")
            default:
                return false
            }
        }
        if stillOnGlassesGateway {
            return false
        }
    }
    return true
}

private func resizeAndCompressData(_ data: Data, maxDimension: CGFloat, quality: CGFloat) -> Data? {
    guard let image = UIImage(data: data) else { return nil }
    let size = image.size
    let largest = max(size.width, size.height)
    guard largest > 0 else { return nil }
    let ratio = min(maxDimension / largest, 1.0)
    let targetSize = CGSize(width: size.width * ratio, height: size.height * ratio)
    let renderer = UIGraphicsImageRenderer(size: targetSize)
    let resized = renderer.image { _ in
        image.draw(in: CGRect(origin: .zero, size: targetSize))
    }
    return resized.jpegData(compressionQuality: quality)
}

private final class PathWaitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private let monitor: NWPathMonitor
    private let continuation: CheckedContinuation<(ready: Bool, interfaceLabel: String), Never>
    private var timeoutWorkItem: DispatchWorkItem?

    init(monitor: NWPathMonitor, continuation: CheckedContinuation<(ready: Bool, interfaceLabel: String), Never>) {
        self.monitor = monitor
        self.continuation = continuation
    }

    func start(on queue: DispatchQueue, maxDuration: TimeInterval) {
        lock.lock()
        guard !resumed else {
            lock.unlock()
            return
        }
        let item = DispatchWorkItem { [weak self] in
            self?.finish(ready: false, interfaceLabel: "timeout")
        }
        timeoutWorkItem = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + maxDuration, execute: item)
        monitor.start(queue: queue)
    }

    func finish(ready: Bool, interfaceLabel: String) {
        lock.lock()
        guard !resumed else {
            lock.unlock()
            return
        }
        resumed = true
        let item = timeoutWorkItem
        timeoutWorkItem = nil
        lock.unlock()
        item?.cancel()
        monitor.cancel()
        continuation.resume(returning: (ready, interfaceLabel))
    }
}

private final class PathWaitHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var box: PathWaitBox?
    private var cancelled = false

    func attach(_ box: PathWaitBox) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled {
            return false
        }
        self.box = box
        return true
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = box
        box = nil
        lock.unlock()
        current?.finish(ready: false, interfaceLabel: "annulé")
    }
}

@MainActor
final class SpeechManager: NSObject, ObservableObject {
    static let shared = SpeechManager()
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String, interrupt: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if interrupt && synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        } catch {}
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "fr-FR")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }
}

@MainActor
final class GlassesWiFiSwitcher {
    enum SwitchResult {
        case connected(verifiedSSID: Bool)
        case fallbackManual(reason: String)
        case failed(String)
    }

    private let ssid: String
    private let passphrase: String
    private var appliedByApp: Bool = false

    init(ssid: String, passphrase: String) {
        self.ssid = ssid
        self.passphrase = passphrase
    }

    func connectToGlasses(completion: @escaping @MainActor (SwitchResult) -> Void) {
        guard UIApplication.shared.applicationState == .active else {
            completion(.fallbackManual(reason: "App en arrière-plan lors de la demande Wi-Fi"))
            return
        }
        let config = NEHotspotConfiguration(
            ssid: ssid,
            passphrase: passphrase,
            isWEP: false
        )
        config.joinOnce = true
        let targetSSID = ssid
        NEHotspotConfigurationManager.shared.apply(config) { [weak self] error in
            Task { @MainActor in
                guard let self = self else { return }
                if let nsError = error as NSError?, nsError.domain == NEHotspotConfigurationErrorDomain {
                    switch NEHotspotConfigurationError(rawValue: nsError.code) {
                    case .alreadyAssociated:
                        self.appliedByApp = true
                        completion(.connected(verifiedSSID: true))
                    case .`internal`:
                        completion(.fallbackManual(reason: "Entitlement HotspotConfiguration absent ou refusé (code \(nsError.code))"))
                    case .applicationIsNotInForeground:
                        completion(.fallbackManual(reason: "App en arrière-plan lors de la demande Wi-Fi (code \(nsError.code))"))
                    case .pending:
                        completion(.fallbackManual(reason: "Demande Wi-Fi déjà en cours (code \(nsError.code))"))
                    case .userDenied:
                        completion(.failed("Connexion au Wi-Fi \(targetSSID) refusée par l'utilisateur (code \(nsError.code))"))
                    default:
                        completion(.failed("Erreur HotspotConfiguration (\(nsError.code)): \(nsError.localizedDescription)"))
                    }
                    return
                }
                if let error = error {
                    completion(.failed(error.localizedDescription))
                    return
                }
                self.appliedByApp = true
                self.confirmAssociationIfPossible(remainingAttempts: 4) { verified in
                    completion(.connected(verifiedSSID: verified))
                }
            }
        }
    }

    private func confirmAssociationIfPossible(remainingAttempts: Int, completion: @escaping @MainActor (Bool) -> Void) {
        NEHotspotNetwork.fetchCurrent { [weak self] network in
            Task { @MainActor in
                guard let self = self else {
                    completion(false)
                    return
                }
                if network?.ssid == self.ssid {
                    completion(true)
                    return
                }
                if network == nil && remainingAttempts <= 3 {
                    completion(false)
                    return
                }
                if remainingAttempts <= 1 {
                    completion(false)
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.confirmAssociationIfPossible(remainingAttempts: remainingAttempts - 1, completion: completion)
            }
        }
    }

    func restorePreviousNetwork() {
        guard appliedByApp else { return }
        appliedByApp = false
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }
}

@MainActor
final class XVisionCoordinator: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = XVisionCoordinator()

    private enum DeleteAckOutcome {
        case ok
        case error(UInt32)
        case timeout
        case disconnected
    }

    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let batteryTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    @Published var photosHDCount: Int = 0
    @Published var batteryLevel: Int? = nil
    @Published var batteryVoltageMv: Int? = nil
    @Published var lastBatteryUpdate: Date? = nil
    @Published var connectionStatus: String = "Recherche des lunettes BV300..."
    @Published var lastDescription: String = "Prêt. Dites : Dis Siri, observer avec xVision."
    @Published var fullLogText: String = ""
    @Published var isProcessing: Bool = false

    private let wifiSwitcher = GlassesWiFiSwitcher(
        ssid: XVisionConfig.glassesWifiSSID,
        passphrase: XVisionConfig.glassesWifiPassword
    )

    private var centralManager: CBCentralManager!
    private var glassesPeripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var rxBuffer: [UInt8] = []
    private var logEntries: [String] = []
    private var hasInitialCount: Bool = false
    private var fe10IsNotifying: Bool = false
    private var initialQuerySent: Bool = false
    private var hasRequestedInitialBattery: Bool = false

    private var batteryCharging: Bool? = nil
    private var batteryChargeFull: Bool? = nil
    private var batteryLowThreshold: Int = 20
    private var batteryPowerOffThreshold: Int = 5
    private var hasAnnouncedLowBattery: Bool = false
    private var hasAnnouncedCriticalBattery: Bool = false

    private var isGlassesBusy: Bool = false
    private var lastActiveStatusFields: [Int] = []
    private var awaitingCaptureCompletion: Bool = false
    private var sawCaptureActivity: Bool = false
    private var sawFileCountIncrement: Bool = false
    private var captureBaseCount: Int = 0
    private var wifiTransferRequested: Bool = false
    private var wifiHeartbeatAlive: Bool = false
    private var wifiHeartbeatCounter: UInt64 = 1
    private var lastWifiDisableSentAt: Date? = nil
    private var wifiDeadline: Date?
    private var hasPromptedReturnToForeground: Bool = false

    private var purgeOnlyMode: Bool = false
    private var pendingObservationAfterPurge: Bool = false
    private var pendingObservationMode: ObservationMode = .standard
    private var activeCaptureMode: ObservationMode = .standard
    private var lastCapturedImageData: Data? = nil
    private var isPurgingFiles: Bool = false
    private var pendingDeleteQueue: [String] = []
    private var currentDeletingFile: String? = nil
    private var deleteAckReceived: Bool = false
    private var deleteCommandSentAt: Date? = nil
    private var deletePushCount: Int? = nil
    private var hasAnnouncedDeleteError: Bool = false

    private var fileCountWaiter: (id: UUID, continuation: CheckedContinuation<Int?, Never>)? = nil
    private var deletePushWaiter: (id: UUID, continuation: CheckedContinuation<Int?, Never>)? = nil
    private var deleteAckWaiter: (id: UUID, continuation: CheckedContinuation<DeleteAckOutcome, Never>)? = nil
    private var idleWaiter: (id: UUID, continuation: CheckedContinuation<Void, Never>)? = nil
    private var batteryWaiter: (id: UUID, continuation: CheckedContinuation<Int?, Never>)? = nil

    private var batteryFallbackTask: Task<Void, Never>?
    private var captureFallbackTask: Task<Void, Never>?
    private var wifiScheduleTask: Task<Void, Never>?
    private var wifiTimeoutTask: Task<Void, Never>?
    private var activeSessionTask: Task<Void, Never>?
    private var currentSessionID: UUID? = nil
    private var preCaptureTask: Task<Void, Never>?
    private var pendingCaptureTask: Task<Void, Never>?

    private var txQueue: [(data: Data, peripheral: CBPeripheral, characteristic: CBCharacteristic)] = []
    private var currentTxChunks: [Data] = []
    private var currentTxPeripheral: CBPeripheral?
    private var currentTxCharacteristic: CBCharacteristic?
    private var currentTxWriteType: CBCharacteristicWriteType = .withResponse
    private var pendingAckQueue: [(model: UInt8, feature: UInt8)] = []
    private var isTxInFlight: Bool = false
    private var txResumeTask: Task<Void, Never>?

    var batteryUpdateLabel: String? {
        guard let date = lastBatteryUpdate else { return nil }
        return Self.batteryTimeFormatter.string(from: date)
    }

    var formattedBatteryVoltage: String? {
        guard let mv = batteryVoltageMv, (2500...5000).contains(mv) else { return nil }
        return String(format: "%.2f V", Double(mv) / 1000.0).replacingOccurrences(of: ".", with: ",")
    }

    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }

    private func appendLog(_ line: String) {
        let ts = Self.logTimeFormatter.string(from: Date())
        logEntries.append("[\(ts)] \(line)")
        if logEntries.count > 300 {
            logEntries.removeFirst(logEntries.count - 300)
        }
        fullLogText = logEntries.joined(separator: "\n")
    }

    func copyLog() {
        guard !fullLogText.isEmpty else { return }
        UIPasteboard.general.string = fullLogText
        SpeechManager.shared.speak("Journal copié.")
    }

    private func hexString(_ bytes: [UInt8], limit: Int = 64) -> String {
        bytes.prefix(limit).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private func appStateLabel() -> String {
        switch UIApplication.shared.applicationState {
        case .active: return "fg"
        case .inactive: return "inact"
        case .background: return "bg"
        @unknown default: return "?"
        }
    }

    private func describeProperties(_ props: CBCharacteristicProperties) -> String {
        var names: [String] = []
        if props.contains(.read) { names.append("R") }
        if props.contains(.write) { names.append("W") }
        if props.contains(.writeWithoutResponse) { names.append("NR") }
        if props.contains(.notify) { names.append("N") }
        if props.contains(.indicate) { names.append("I") }
        if props.contains(.authenticatedSignedWrites) { names.append("SW") }
        if props.contains(.extendedProperties) { names.append("EP") }
        return names.isEmpty ? "NONE" : names.joined(separator: ",")
    }

    private func describeWifiErrorCode(_ code: UInt32) -> String {
        switch code {
        case 3: return "mémoire des lunettes pleine (code 3)"
        case 8: return "batterie des lunettes trop faible (code 8)"
        case 9: return "lunettes occupées (code 9)"
        default: return "code \(code)"
        }
    }

    private func describeWifiState(_ state: Int) -> String {
        switch state {
        case 0: return "actif"
        case 1: return "batterie trop faible"
        case 2: return "délai dépassé"
        case 3: return "lunettes occupées"
        case 4: return "mémoire pleine"
        default: return "erreur (\(state))"
        }
    }

    private func isRetryableNetworkError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch nsError.code {
        case NSURLErrorNotConnectedToInternet,
             NSURLErrorTimedOut,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorResourceUnavailable,
             NSURLErrorInternationalRoamingOff,
             NSURLErrorDataNotAllowed:
            return true
        default:
            return false
        }
    }

    private func buildMediaFileURL(baseUrl: String, targetFile: String) -> URL? {
        let trimmed = targetFile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        let relative = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
        if let directURL = URL(string: baseUrl + relative) {
            return directURL
        }
        if let encoded = relative.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
            return URL(string: baseUrl + encoded)
        }
        return nil
    }

    private func preferredWriteType(for characteristic: CBCharacteristic) -> CBCharacteristicWriteType {
        if characteristic.properties.contains(.write) {
            return .withResponse
        }
        return .withoutResponse
    }

    private func alignedChunkSize(for peripheral: CBPeripheral, writeType: CBCharacteristicWriteType) -> Int {
        let rawMax = peripheral.maximumWriteValueLength(for: writeType)
        guard rawMax > 0 else { return 20 }
        let clamped = min(rawMax, 240)
        let aligned = clamped - (clamped % 4)
        return aligned >= 20 ? aligned : clamped
    }

    private func cancelCaptureTasks() {
        preCaptureTask?.cancel()
        preCaptureTask = nil
        captureFallbackTask?.cancel()
        captureFallbackTask = nil
        wifiScheduleTask?.cancel()
        wifiScheduleTask = nil
    }

    private func resolveBatteryWaiter(_ value: Int?) {
        guard let waiter = batteryWaiter else { return }
        batteryWaiter = nil
        waiter.continuation.resume(returning: value)
    }

    private func resetBatteryState() {
        resolveBatteryWaiter(nil)
        batteryFallbackTask?.cancel()
        batteryFallbackTask = nil
        hasRequestedInitialBattery = false
        batteryLevel = nil
        batteryVoltageMv = nil
        batteryCharging = nil
        batteryChargeFull = nil
        batteryLowThreshold = 20
        batteryPowerOffThreshold = 5
        hasAnnouncedLowBattery = false
        hasAnnouncedCriticalBattery = false
        lastBatteryUpdate = nil
    }

    private func resolveFileCountWaiter(_ value: Int?) {
        guard let waiter = fileCountWaiter else { return }
        fileCountWaiter = nil
        waiter.continuation.resume(returning: value)
    }

    private func resolveDeletePushWaiter(_ value: Int?) {
        guard let waiter = deletePushWaiter else { return }
        deletePushWaiter = nil
        waiter.continuation.resume(returning: value)
    }

    private func resolveDeleteAckWaiter(_ outcome: DeleteAckOutcome) {
        guard let waiter = deleteAckWaiter else { return }
        deleteAckWaiter = nil
        waiter.continuation.resume(returning: outcome)
    }

    private func resolveIdleWaiter() {
        guard let waiter = idleWaiter else { return }
        idleWaiter = nil
        waiter.continuation.resume(returning: ())
    }

    private func resetDeleteState(logIfCancelled: Bool) {
        resolveFileCountWaiter(nil)
        resolveDeletePushWaiter(nil)
        resolveDeleteAckWaiter(.disconnected)
        resolveIdleWaiter()
        if logIfCancelled && (!pendingDeleteQueue.isEmpty || currentDeletingFile != nil) {
            let names = ([currentDeletingFile].compactMap { $0 } + pendingDeleteQueue).joined(separator: ", ")
            appendLog("Suppression annulée suite à déconnexion : \(names)")
        }
        pendingDeleteQueue.removeAll()
        currentDeletingFile = nil
        deleteAckReceived = false
        deleteCommandSentAt = nil
        deletePushCount = nil
        hasAnnouncedDeleteError = false
        isPurgingFiles = false
        purgeOnlyMode = false
        pendingObservationAfterPurge = false
        pendingObservationMode = .standard
        activeCaptureMode = .standard
    }

    private func requestBatteryAndWait(
        peripheral: CBPeripheral,
        writeChar: CBCharacteristic,
        timeoutNanoseconds: UInt64
    ) async -> Int? {
        resolveBatteryWaiter(nil)
        let token = UUID()
        batteryFallbackTask?.cancel()
        batteryFallbackTask = nil
        hasRequestedInitialBattery = true
        appendLog("Demande batterie (1,1) : commande vocale")
        return await withCheckedContinuation { continuation in
            self.batteryWaiter = (id: token, continuation: continuation)
            let batteryPacket = self.buildMoYoungPacket(model: 1, feature: 1, payload: [])
            self.writeToGlasses(batteryPacket, peripheral: peripheral, characteristic: writeChar)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                if self.batteryWaiter?.id == token {
                    self.batteryWaiter = nil
                    self.appendLog("Timeout batterie (1,1)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func queryFileCountAndWait(reason: String, timeoutNanoseconds: UInt64) async -> Int? {
        guard let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else { return nil }
        resolveFileCountWaiter(nil)
        let token = UUID()
        appendLog("Requête FileCount (1,4) : \(reason)")
        return await withCheckedContinuation { continuation in
            self.fileCountWaiter = (id: token, continuation: continuation)
            let queryPacket = self.buildMoYoungPacket(model: 1, feature: 4, payload: [])
            self.writeToGlasses(queryPacket, peripheral: peripheral, characteristic: writeChar)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                if self.fileCountWaiter?.id == token {
                    self.fileCountWaiter = nil
                    self.appendLog("Timeout FileCount (1,4) : \(reason)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func waitForDeleteFileCountPush(timeoutNanoseconds: UInt64) async -> Int? {
        if let pushed = deletePushCount {
            return pushed
        }
        resolveDeletePushWaiter(nil)
        let token = UUID()
        return await withCheckedContinuation { continuation in
            self.deletePushWaiter = (id: token, continuation: continuation)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                if self.deletePushWaiter?.id == token {
                    self.deletePushWaiter = nil
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func sendDeleteAndWaitAck(
        fileName: String,
        peripheral: CBPeripheral,
        characteristic: CBCharacteristic,
        timeoutNanoseconds: UInt64
    ) async -> DeleteAckOutcome {
        resolveDeleteAckWaiter(.timeout)
        let token = UUID()
        return await withCheckedContinuation { continuation in
            self.deleteAckWaiter = (id: token, continuation: continuation)
            self.deleteRemoteMediaFile(fileName, peripheral: peripheral, characteristic: characteristic)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                if self.deleteAckWaiter?.id == token {
                    self.deleteAckWaiter = nil
                    if let idx = self.pendingAckQueue.firstIndex(where: { $0.model == 4 && $0.feature == 3 }) {
                        self.pendingAckQueue.remove(at: idx)
                    }
                    continuation.resume(returning: .timeout)
                }
            }
        }
    }

    private func waitForIdle(maxNanoseconds: UInt64) async {
        guard isGlassesBusy, glassesPeripheral?.state == .connected else { return }
        resolveIdleWaiter()
        let token = UUID()
        await withCheckedContinuation { continuation in
            self.idleWaiter = (id: token, continuation: continuation)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: maxNanoseconds)
                if self.idleWaiter?.id == token {
                    self.idleWaiter = nil
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private func waitForDeleteIdleIfNeeded(maxNanoseconds: UInt64) async {
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard isGlassesBusy else { return }
        await waitForIdle(maxNanoseconds: maxNanoseconds)
    }

    private func waitForInternetRoute(avoidingGateway: String?, maxDuration: TimeInterval) async -> (ready: Bool, elapsed: TimeInterval, interfaceLabel: String) {
        let start = Date()
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "fr.cecitel.xvision.netmon")
        let holder = PathWaitHolder()
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let box = PathWaitBox(monitor: monitor, continuation: continuation)
                if !holder.attach(box) {
                    box.finish(ready: false, interfaceLabel: "annulé")
                    return
                }
                monitor.pathUpdateHandler = { path in
                    if isInternetPathReady(path, avoidingGateway: avoidingGateway) {
                        box.finish(ready: true, interfaceLabel: pathInterfaceLabel(path))
                    }
                }
                box.start(on: queue, maxDuration: maxDuration)
            }
        } onCancel: {
            holder.cancel()
        }
        return (outcome.ready, Date().timeIntervalSince(start), outcome.interfaceLabel)
    }

    private func scheduleWifiTransfer(afterNanoseconds delay: UInt64, reason: String) {
        wifiScheduleTask?.cancel()
        appendLog("Wi-Fi planifié (\(reason), \(delay / 1_000_000)ms)")
        wifiScheduleTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self.wifiScheduleTask = nil
            guard self.awaitingCaptureCompletion,
                  !self.wifiTransferRequested,
                  !self.isProcessing,
                  !self.isPurgingFiles else { return }
            if self.isGlassesBusy {
                self.appendLog("Wi-Fi différé : lunettes encore occupées")
                return
            }
            self.requestGlassesWifiTransfer(forPurgeOnly: false)
        }
    }

    private func sendInitialFileCountIfReady() {
        guard fe10IsNotifying,
              !initialQuerySent,
              let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else { return }
        initialQuerySent = true
        let queryPacket = buildMoYoungPacket(model: 1, feature: 4, payload: [])
        writeToGlasses(queryPacket, peripheral: peripheral, characteristic: writeChar)

        batteryFallbackTask?.cancel()
        batteryFallbackTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self.batteryFallbackTask = nil
            if !self.hasRequestedInitialBattery {
                self.requestBatteryInfo(reason: "fallback 2s")
            }
        }
    }

    func requestBatteryInfo(reason: String) {
        guard !isGlassesBusy,
              !wifiTransferRequested,
              !awaitingCaptureCompletion,
              !isPurgingFiles,
              !isProcessing,
              let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else { return }
        batteryFallbackTask?.cancel()
        batteryFallbackTask = nil
        hasRequestedInitialBattery = true
        appendLog("Demande batterie (1,1) : \(reason)")
        let batteryPacket = buildMoYoungPacket(model: 1, feature: 1, payload: [])
        writeToGlasses(batteryPacket, peripheral: peripheral, characteristic: writeChar)
    }

    func refreshBatteryIfStale() {
        guard !isTxInFlight, fe10IsNotifying else { return }
        if let lastUpdate = lastBatteryUpdate, Date().timeIntervalSince(lastUpdate) < 30 {
            return
        }
        requestBatteryInfo(reason: "retour au premier plan")
    }

    func batteryStatusMessage() async -> String {
        guard glassesPeripheral?.state == .connected else {
            return "Les lunettes BV300 ne sont pas connectées."
        }
        let wasStale = lastBatteryUpdate.map { Date().timeIntervalSince($0) > 30 } ?? true
        if (batteryLevel == nil || wasStale) &&
            !isGlassesBusy &&
            !wifiTransferRequested &&
            !awaitingCaptureCompletion &&
            !isPurgingFiles &&
            !isProcessing,
           let peripheral = glassesPeripheral,
           let writeChar = writeCharacteristic {
            _ = await requestBatteryAndWait(
                peripheral: peripheral,
                writeChar: writeChar,
                timeoutNanoseconds: 1_500_000_000
            )
        }
        guard let level = batteryLevel else {
            return "Autonomie des lunettes indisponible pour le moment."
        }
        var parts: [String] = ["Batterie des lunettes à \(level) pour cent"]
        if batteryChargeFull == true {
            parts.append("charge complète")
        } else if batteryCharging == true {
            parts.append("en charge")
        }
        let isStillStale = lastBatteryUpdate.map { Date().timeIntervalSince($0) > 30 } ?? false
        let suffix = isStillStale ? " (dernière mesure connue)." : "."
        return parts.joined(separator: ", ") + suffix
    }

    func cancelCurrentOperation() -> String {
        let hasActiveWork = activeSessionTask != nil
            || preCaptureTask != nil
            || pendingCaptureTask != nil
            || wifiScheduleTask != nil
            || captureFallbackTask != nil
            || wifiTimeoutTask != nil
            || wifiTransferRequested
            || awaitingCaptureCompletion
            || isProcessing
            || isPurgingFiles
        guard hasActiveWork else {
            return "Aucune opération en cours."
        }
        let shouldStopWifi = wifiTransferRequested
        currentSessionID = nil
        activeSessionTask?.cancel()
        activeSessionTask = nil
        pendingCaptureTask?.cancel()
        pendingCaptureTask = nil
        cancelCaptureTasks()
        wifiTimeoutTask?.cancel()
        wifiTimeoutTask = nil
        wifiDeadline = nil
        hasPromptedReturnToForeground = false
        resolveFileCountWaiter(nil)
        resolveDeletePushWaiter(nil)
        resolveDeleteAckWaiter(.timeout)
        resolveIdleWaiter()
        pendingObservationAfterPurge = false
        pendingObservationMode = .standard
        purgeOnlyMode = false
        awaitingCaptureCompletion = false
        sawCaptureActivity = false
        sawFileCountIncrement = false
        currentDeletingFile = nil
        deleteAckReceived = false
        deleteCommandSentAt = nil
        deletePushCount = nil
        pendingDeleteQueue.removeAll()
        isPurgingFiles = false
        isProcessing = false
        if shouldStopWifi {
            disableGlassesWifi()
        } else {
            wifiSwitcher.restorePreviousNetwork()
        }
        let msg = "Opération annulée."
        appendLog("Opération annulée par l'utilisateur")
        lastDescription = msg
        return msg
    }

    func reanalyzeLastPhoto(mode: ObservationMode) {
        guard !isProcessing, !isPurgingFiles else {
            appendLog("Ré-analyse ignorée : opération en cours (proc=\(isProcessing) purge=\(isPurgingFiles))")
            SpeechManager.shared.speak("Une opération est déjà en cours.")
            return
        }
        if awaitingCaptureCompletion || wifiTransferRequested || pendingCaptureTask != nil || preCaptureTask != nil {
            appendLog("Ré-analyse ignorée : observation ou transfert Wi-Fi déjà en cours")
            SpeechManager.shared.speak("Une observation est déjà en cours.")
            return
        }
        guard let imageData = lastCapturedImageData else {
            let msg = "Aucune photo récente en mémoire. Dites observer avec xVision."
            appendLog("Ré-analyse refusée : aucune photo en mémoire")
            lastDescription = msg
            SpeechManager.shared.speak(msg)
            return
        }
        let sessionID = UUID()
        currentSessionID = sessionID
        isProcessing = true
        let announcement = mode.analysisAnnouncement(photoNumber: 0)
        lastDescription = announcement
        SpeechManager.shared.speak(announcement)
        appendLog("Ré-analyse dernière photo mode=\(mode.rawValue) (\(imageData.count)o)")
        activeSessionTask?.cancel()
        activeSessionTask = Task {
            let compressTask = Task.detached(priority: .userInitiated) {
                resizeAndCompressData(imageData, maxDimension: mode.maxDimension, quality: mode.jpegQuality)
            }
            defer {
                compressTask.cancel()
                if self.currentSessionID == sessionID {
                    self.isProcessing = false
                    self.activeSessionTask = nil
                    self.currentSessionID = nil
                }
            }
            guard let jpegData = await compressTask.value else {
                guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
                let msg = "Erreur de préparation de l'image."
                self.lastDescription = msg
                SpeechManager.shared.speak(msg)
                return
            }
            guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
            _ = await self.analyzeCompressedImage(
                jpegData: jpegData,
                mode: mode,
                avoidingGateway: nil
            )
        }
    }

    func triggerAutomaticObservation(mode: ObservationMode = .standard) {
        guard !isProcessing, !isPurgingFiles else {
            appendLog("OBS ignorée : opération en cours (proc=\(isProcessing) purge=\(isPurgingFiles))")
            SpeechManager.shared.speak("Une opération est déjà en cours.")
            return
        }
        if awaitingCaptureCompletion || wifiTransferRequested || pendingCaptureTask != nil || preCaptureTask != nil {
            appendLog("OBS ignorée : observation ou transfert Wi-Fi déjà en cours")
            SpeechManager.shared.speak("Une observation est déjà en cours.")
            return
        }
        if isGlassesBusy {
            appendLog("OBS ignorée : lunettes occupées")
            SpeechManager.shared.speak("Les lunettes sont occupées, réessayez dans un instant.")
            return
        }
        guard glassesPeripheral?.state == .connected,
              writeCharacteristic != nil else {
            let msg = "Les lunettes BV300 ne sont pas connectées."
            appendLog("OBS refusée : lunettes non connectées")
            lastDescription = msg
            SpeechManager.shared.speak(msg)
            return
        }
        batteryFallbackTask?.cancel()
        batteryFallbackTask = nil
        pendingObservationMode = mode
        activeCaptureMode = mode
        preCaptureTask?.cancel()
        preCaptureTask = Task {
            defer {
                if !Task.isCancelled {
                    self.preCaptureTask = nil
                }
            }
            let liveCount = await self.queryFileCountAndWait(reason: "vérification pré-capture (\(mode.rawValue))", timeoutNanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            let verifiedCount: Int
            if let liveCount = liveCount {
                self.photosHDCount = liveCount
                self.hasInitialCount = true
                verifiedCount = liveCount
            } else if self.hasInitialCount {
                verifiedCount = self.photosHDCount
            } else {
                let msg = "Impossible de vérifier la mémoire des lunettes. Réessayez."
                self.lastDescription = msg
                SpeechManager.shared.speak(msg)
                return
            }
            guard let peripheral = self.glassesPeripheral,
                  peripheral.state == .connected,
                  let writeChar = self.writeCharacteristic else {
                SpeechManager.shared.speak("Les lunettes BV300 ne sont pas connectées.")
                return
            }
            self.startObservationWithVerifiedCount(verifiedCount, mode: mode, peripheral: peripheral, writeChar: writeChar)
        }
    }

    private func startObservationWithVerifiedCount(_ count: Int, mode: ObservationMode, peripheral: CBPeripheral, writeChar: CBCharacteristic) {
        if count > 0 {
            pendingObservationAfterPurge = true
            pendingObservationMode = mode
            let label = count == 1 ? "la photo existante" : "les \(count) photos existantes"
            let msg = "Suppression de \(label) avant la prise de vue."
            appendLog("OBS différée (mode=\(mode.rawValue)) : \(count) photo(s) présente(s) -> purge pré-capture obligatoire")
            lastDescription = msg
            SpeechManager.shared.speak(msg)
            requestGlassesWifiTransfer(forPurgeOnly: true)
            return
        }
        sendTakePhotoCommand(peripheral: peripheral, writeChar: writeChar, mode: mode)
    }

    private func sendTakePhotoCommand(peripheral: CBPeripheral, writeChar: CBCharacteristic, mode: ObservationMode) {
        cancelCaptureTasks()
        wifiTimeoutTask?.cancel()
        wifiTimeoutTask = nil
        wifiDeadline = nil
        wifiTransferRequested = false
        wifiHeartbeatAlive = false
        wifiHeartbeatCounter = 1
        purgeOnlyMode = false
        pendingObservationAfterPurge = false
        activeCaptureMode = mode
        pendingObservationMode = mode
        awaitingCaptureCompletion = true
        sawCaptureActivity = false
        sawFileCountIncrement = false
        captureBaseCount = photosHDCount
        appendLog("OBS déclenchée (mode=\(mode.rawValue), busy=\(isGlassesBusy), compteur=\(captureBaseCount))")
        SpeechManager.shared.speak(mode.captureAnnouncement)
        let photoPacket = buildMoYoungPacket(
            model: XVisionConfig.takePhotoModel,
            feature: XVisionConfig.takePhotoFeature,
            payload: [0x08, 0x00]
        )
        writeToGlasses(photoPacket, peripheral: peripheral, characteristic: writeChar)

        captureFallbackTask = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self.captureFallbackTask = nil
            guard self.awaitingCaptureCompletion,
                  !self.wifiTransferRequested,
                  !self.isProcessing,
                  !self.isPurgingFiles else { return }
            if self.isGlassesBusy {
                self.appendLog("Fallback 6s ignoré : lunettes encore occupées")
            } else {
                self.verifyCaptureResultAndProceed(reason: "fallback 6s")
            }
        }
    }

    private func verifyCaptureResultAndProceed(reason: String) {
        cancelCaptureTasks()
        Task {
            let count = await self.queryFileCountAndWait(reason: "contrôle post-capture (\(reason))", timeoutNanoseconds: 2_500_000_000) ?? self.photosHDCount
            guard !Task.isCancelled else { return }
            guard self.awaitingCaptureCompletion,
                  !self.wifiTransferRequested,
                  !self.isProcessing,
                  !self.isPurgingFiles else { return }
            self.photosHDCount = count
            if count > self.captureBaseCount || self.sawFileCountIncrement {
                self.sawFileCountIncrement = true
                self.appendLog("Capture confirmée (\(self.captureBaseCount)->\(count)) -> demande Wi-Fi")
                self.requestGlassesWifiTransfer(forPurgeOnly: false)
            } else {
                self.awaitingCaptureCompletion = false
                self.sawCaptureActivity = false
                self.appendLog("Capture non confirmée (FileCount inchangé : \(count)) — Wi-Fi annulé")
                let msg = "Aucune nouvelle photo n'a été enregistrée par les lunettes."
                self.lastDescription = msg
                SpeechManager.shared.speak(msg)
            }
        }
    }

    func requestGlassesWifiTransfer(forPurgeOnly: Bool = false) {
        guard !wifiTransferRequested,
              !isProcessing,
              !isPurgingFiles,
              !isGlassesBusy,
              let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else {
            appendLog("Demande Wi-Fi ignorée (req=\(wifiTransferRequested) proc=\(isProcessing) purge=\(isPurgingFiles) busy=\(isGlassesBusy))")
            return
        }
        cancelCaptureTasks()
        awaitingCaptureCompletion = false
        purgeOnlyMode = forPurgeOnly
        wifiTransferRequested = true
        wifiHeartbeatAlive = true
        wifiHeartbeatCounter = 1
        lastWifiDisableSentAt = nil
        let ssidBytes = Array(XVisionConfig.glassesWifiSSID.utf8)
        let passBytes = Array(XVisionConfig.glassesWifiPassword.utf8)
        var wifiPayload: [UInt8] = [0x08, 0x00, 0x12]
        wifiPayload.append(contentsOf: encodeVarint(UInt64(ssidBytes.count)))
        wifiPayload.append(contentsOf: ssidBytes)
        wifiPayload.append(0x1A)
        wifiPayload.append(contentsOf: encodeVarint(UInt64(passBytes.count)))
        wifiPayload.append(contentsOf: passBytes)
        wifiPayload.append(contentsOf: [0x20, 0x09])
        let packet = buildMoYoungPacket(model: 4, feature: 1, payload: wifiPayload)
        appendLog("Wi-Fi demandé (\(forPurgeOnly ? "purge seule" : "transfert"), idle, timeout 60s) SSID=\(XVisionConfig.glassesWifiSSID)")
        writeToGlasses(packet, peripheral: peripheral, characteristic: writeChar)

        wifiDeadline = Date().addingTimeInterval(60)
        wifiTimeoutTask?.cancel()
        wifiTimeoutTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self.checkWifiTimeoutIfNeeded()
                if self.wifiDeadline == nil { return }
            }
        }
    }

    func checkWifiTimeoutIfNeeded() {
        guard let deadline = wifiDeadline,
              wifiTransferRequested,
              !isProcessing else { return }
        if Date() >= deadline {
            let elapsed = Int(Date().timeIntervalSince(deadline) + 60)
            appendLog("TIMEOUT Wi-Fi (\(elapsed)s écoulées) sans FileUrlBase (4,4)")
            pendingObservationAfterPurge = false
            disableGlassesWifi()
            let msg = "Délai dépassé pour la connexion Wi-Fi aux lunettes."
            lastDescription = msg
            SpeechManager.shared.speak(msg)
        }
    }

    private func disableGlassesWifi() {
        cancelCaptureTasks()
        wifiTimeoutTask?.cancel()
        wifiTimeoutTask = nil
        wifiDeadline = nil
        wifiTransferRequested = false
        wifiHeartbeatAlive = false
        wifiHeartbeatCounter = 1
        awaitingCaptureCompletion = false
        sawCaptureActivity = false
        sawFileCountIncrement = false
        purgeOnlyMode = false
        wifiSwitcher.restorePreviousNetwork()
        guard let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else { return }
        lastWifiDisableSentAt = Date()
        appendLog("Arrêt Wi-Fi envoyé (4,2)")
        let packet = buildMoYoungPacket(model: 4, feature: 2, payload: [])
        writeToGlasses(packet, peripheral: peripheral, characteristic: writeChar)
    }

    private func sendHeartbeatResponse() {
        guard let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else { return }
        if wifiHeartbeatAlive {
            let count = wifiHeartbeatCounter
            wifiHeartbeatCounter += 1
            var payload: [UInt8] = [0x08]
            payload.append(contentsOf: encodeVarint(count))
            appendLog("HeartBeat réponse (1,10) count=\(count)")
            let packet = buildMoYoungPacket(model: 1, feature: 10, payload: payload)
            writeToGlasses(packet, peripheral: peripheral, characteristic: writeChar)
        } else {
            if let stoppedAt = lastWifiDisableSentAt, Date().timeIntervalSince(stoppedAt) < 5.0 {
                appendLog("HeartBeat (1,10) ignoré (arrêt Wi-Fi récent)")
                return
            }
            appendLog("HeartBeat (1,10) hors session Wi-Fi -> arrêt Wi-Fi (4,2)")
            disableGlassesWifi()
        }
    }

    private func deleteRemoteMediaFile(_ fileName: String, peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        let nameBytes = Array(fileName.utf8)
        var payload: [UInt8] = [0x08, 0x01, 0x12]
        payload.append(contentsOf: encodeVarint(UInt64(nameBytes.count)))
        payload.append(contentsOf: nameBytes)
        let packet = buildMoYoungPacket(model: 4, feature: 3, payload: payload)
        writeToGlasses(packet, peripheral: peripheral, characteristic: characteristic)
    }

    private func runDeletePass(
        files: [String],
        inWifiSyncMode: Bool,
        knownInitialCount: Int? = nil
    ) async -> (deletedCount: Int, remaining: [String], latestCount: Int?) {
        var remaining: [String] = []
        var deletedCount = 0
        var consecutiveNoDecrement = 0
        let modeLabel = inWifiSyncMode ? "in-sync (avant 4,2)" : "post-4,2"
        var latestCount: Int?
        if inWifiSyncMode, let known = knownInitialCount, known == files.count {
            latestCount = known
            appendLog("Compteur initial purge réutilisé : \(known) (cohérent avec media.config)")
        } else {
            latestCount = await queryFileCountAndWait(
                reason: "début purge \(modeLabel)",
                timeoutNanoseconds: 2_000_000_000
            ) ?? photosHDCount
        }
        if let c = latestCount {
            photosHDCount = c
        }
        for (idx, fileName) in files.enumerated() {
            guard !Task.isCancelled, glassesPeripheral?.state == .connected else {
                remaining.append(contentsOf: files[idx...])
                break
            }
            if let known = latestCount, known == 0 {
                appendLog("Purge \(modeLabel) : compteur déjà à 0, arrêt anticipé")
                break
            }
            guard let peripheral = glassesPeripheral, let writeChar = writeCharacteristic else {
                remaining.append(contentsOf: files[idx...])
                break
            }
            let countBefore = latestCount ?? photosHDCount
            currentDeletingFile = fileName
            deleteAckReceived = false
            deleteCommandSentAt = Date()
            deletePushCount = nil
            appendLog("Suppression \(modeLabel) (\(idx + 1)/\(files.count)) : \(fileName) (avant=\(countBefore))")
            let ackOutcome = await sendDeleteAndWaitAck(
                fileName: fileName,
                peripheral: peripheral,
                characteristic: writeChar,
                timeoutNanoseconds: 4_000_000_000
            )
            if Task.isCancelled {
                currentDeletingFile = nil
                deleteAckReceived = false
                deleteCommandSentAt = nil
                deletePushCount = nil
                remaining.append(contentsOf: files[idx...])
                break
            }
            switch ackOutcome {
            case .ok:
                let ackMs = deleteCommandSentAt.map { "\(Int(Date().timeIntervalSince($0) * 1000))ms" } ?? "?"
                deleteAckReceived = true
                appendLog("ACK suppression OK (\(ackMs)) : \(fileName)")
                var countAfter: Int? = nil
                var verifiedByPush = false
                if inWifiSyncMode {
                    if let pushed = deletePushCount, pushed < countBefore {
                        countAfter = pushed
                        verifiedByPush = true
                    } else if let pushed = await waitForDeleteFileCountPush(timeoutNanoseconds: 900_000_000), pushed < countBefore {
                        countAfter = pushed
                        verifiedByPush = true
                    }
                    guard !Task.isCancelled else {
                        currentDeletingFile = nil
                        deleteAckReceived = false
                        deleteCommandSentAt = nil
                        deletePushCount = nil
                        remaining.append(contentsOf: files[idx...])
                        return (deletedCount, remaining, latestCount)
                    }
                    if !verifiedByPush {
                        countAfter = await queryFileCountAndWait(
                            reason: "vérif suppression \(fileName)",
                            timeoutNanoseconds: 2_500_000_000
                        )
                    }
                } else {
                    await waitForDeleteIdleIfNeeded(maxNanoseconds: 8_000_000_000)
                    guard !Task.isCancelled else {
                        currentDeletingFile = nil
                        deleteAckReceived = false
                        deleteCommandSentAt = nil
                        deletePushCount = nil
                        remaining.append(contentsOf: files[idx...])
                        return (deletedCount, remaining, latestCount)
                    }
                    countAfter = await queryFileCountAndWait(
                        reason: "vérif suppression \(fileName)",
                        timeoutNanoseconds: 2_500_000_000
                    )
                }
                if !verifiedByPush, let c = countAfter, c >= countBefore {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard !Task.isCancelled else {
                        currentDeletingFile = nil
                        deleteAckReceived = false
                        deleteCommandSentAt = nil
                        deletePushCount = nil
                        remaining.append(contentsOf: files[idx...])
                        return (deletedCount, remaining, latestCount)
                    }
                    countAfter = await queryFileCountAndWait(
                        reason: "revérif suppression \(fileName)",
                        timeoutNanoseconds: 2_500_000_000
                    ) ?? c
                }
                let activeSummary = lastActiveStatusFields.map { String($0) }.joined(separator: ",")
                if let c = countAfter {
                    latestCount = c
                    photosHDCount = c
                    if c < countBefore {
                        deletedCount += 1
                        consecutiveNoDecrement = 0
                        let sourceTag = verifiedByPush ? "push (1,4)" : "(1,4)"
                        appendLog("Suppression vérifiée \(sourceTag) : \(fileName) (\(countBefore)->\(c)) actifs=[\(activeSummary)]")
                    } else {
                        consecutiveNoDecrement += 1
                        remaining.append(fileName)
                        appendLog("Suppression NON décrémentée (1,4) : \(fileName) (\(countBefore)->\(c)) actifs=[\(activeSummary)]")
                    }
                } else {
                    consecutiveNoDecrement += 1
                    remaining.append(fileName)
                    appendLog("Suppression non vérifiable (timeout 1,4) : \(fileName) actifs=[\(activeSummary)]")
                }
                currentDeletingFile = nil
                deleteAckReceived = false
                deleteCommandSentAt = nil
                deletePushCount = nil
                if inWifiSyncMode && consecutiveNoDecrement >= 2 {
                    appendLog("Purge in-sync sans décrémentation sur 2 fichiers -> bascule après arrêt Wi-Fi (4,2)")
                    if idx + 1 < files.count {
                        remaining.append(contentsOf: files[(idx + 1)...])
                    }
                    return (deletedCount, remaining, latestCount)
                }
                if idx + 1 < files.count {
                    try? await Task.sleep(nanoseconds: inWifiSyncMode ? 300_000_000 : 600_000_000)
                }
            case .error(let code):
                appendLog("Échec ACK suppression (\(fileName)) code=\(code) [\(modeLabel)]")
                currentDeletingFile = nil
                deleteAckReceived = false
                deleteCommandSentAt = nil
                deletePushCount = nil
                remaining.append(fileName)
                consecutiveNoDecrement += 1
                if inWifiSyncMode && deletedCount == 0 {
                    appendLog("ACK ERR in-sync (4,3) -> bascule après arrêt Wi-Fi (4,2)")
                    if idx + 1 < files.count {
                        remaining.append(contentsOf: files[(idx + 1)...])
                    }
                    return (deletedCount, remaining, latestCount)
                }
                if idx + 1 < files.count {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
            case .timeout:
                appendLog("Timeout ACK suppression (\(fileName)) [\(modeLabel)]")
                currentDeletingFile = nil
                deleteAckReceived = false
                deleteCommandSentAt = nil
                deletePushCount = nil
                remaining.append(fileName)
                consecutiveNoDecrement += 1
                if inWifiSyncMode && consecutiveNoDecrement >= 2 {
                    appendLog("Timeout ACK in-sync -> bascule après arrêt Wi-Fi (4,2)")
                    if idx + 1 < files.count {
                        remaining.append(contentsOf: files[(idx + 1)...])
                    }
                    return (deletedCount, remaining, latestCount)
                }
                if idx + 1 < files.count {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
            case .disconnected:
                appendLog("Suppression interrompue : déconnexion BLE")
                currentDeletingFile = nil
                deleteAckReceived = false
                deleteCommandSentAt = nil
                deletePushCount = nil
                remaining.append(contentsOf: files[idx...])
                return (deletedCount, remaining, latestCount)
            }
        }
        return (deletedCount, remaining, latestCount)
    }

    private func writeToGlasses(_ data: Data, peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        let bytes = [UInt8](data)
        let model = bytes.count > 4 ? bytes[4] : 0
        let feature = bytes.count > 5 ? bytes[5] : 0
        let writeType = preferredWriteType(for: characteristic)
        let chunkSize = alignedChunkSize(for: peripheral, writeType: writeType)
        appendLog("TX m=\(model) f=\(feature) len=\(bytes.count) chunk=\(chunkSize) \(writeType == .withResponse ? "WR" : "NR") [\(hexString(bytes))]")
        txQueue.append((data: data, peripheral: peripheral, characteristic: characteristic))
        if !isTxInFlight {
            pumpNextTxMessage()
        }
    }

    private func pumpNextTxMessage() {
        guard !isTxInFlight, !txQueue.isEmpty else { return }
        let item = txQueue.removeFirst()
        guard item.peripheral.state == .connected else {
            appendLog("TX annulé : déconnecté")
            pumpNextTxMessage()
            return
        }
        let writeType = preferredWriteType(for: item.characteristic)
        let chunkSize = alignedChunkSize(for: item.peripheral, writeType: writeType)
        let bytes = [UInt8](item.data)
        if bytes.count >= 6 {
            let cmdModel = bytes[4]
            let cmdFeature = bytes[5]
            if !(cmdModel == 1 && (cmdFeature == 1 || cmdFeature == 4)) {
                pendingAckQueue.append((model: cmdModel, feature: cmdFeature))
            }
        }
        var chunks: [Data] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + chunkSize, bytes.count)
            chunks.append(Data(bytes[offset..<end]))
            offset = end
        }
        currentTxChunks = chunks
        currentTxPeripheral = item.peripheral
        currentTxCharacteristic = item.characteristic
        currentTxWriteType = writeType
        isTxInFlight = true
        sendNextTxChunk()
    }

    private func sendNextTxChunk() {
        guard isTxInFlight,
              let peripheral = currentTxPeripheral,
              let characteristic = currentTxCharacteristic,
              peripheral.state == .connected else {
            resetTxState()
            return
        }
        guard !currentTxChunks.isEmpty else {
            isTxInFlight = false
            currentTxPeripheral = nil
            currentTxCharacteristic = nil
            pumpNextTxMessage()
            return
        }
        if currentTxWriteType == .withoutResponse {
            guard peripheral.canSendWriteWithoutResponse else {
                appendLog("TX NR attente buffer BLE...")
                return
            }
            let chunk = currentTxChunks.removeFirst()
            peripheral.writeValue(chunk, for: characteristic, type: .withoutResponse)
            appendLog("TX NR envoyé (\(chunk.count)o, reste \(currentTxChunks.count))")
            if !currentTxChunks.isEmpty {
                txResumeTask?.cancel()
                txResumeTask = Task {
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    guard !Task.isCancelled else { return }
                    self.sendNextTxChunk()
                }
            } else {
                isTxInFlight = false
                currentTxPeripheral = nil
                currentTxCharacteristic = nil
                pumpNextTxMessage()
            }
        } else {
            let chunk = currentTxChunks.removeFirst()
            peripheral.writeValue(chunk, for: characteristic, type: .withResponse)
            appendLog("TX WR envoyé (\(chunk.count)o, reste \(currentTxChunks.count))")
        }
    }

    private func resetTxState() {
        txResumeTask?.cancel()
        txResumeTask = nil
        txQueue.removeAll()
        currentTxChunks.removeAll()
        currentTxPeripheral = nil
        currentTxCharacteristic = nil
        pendingAckQueue.removeAll()
        isTxInFlight = false
    }

    private func buildMoYoungPacket(model: UInt8, feature: UInt8, payload: [UInt8]) -> Data {
        let len = UInt16(payload.count)
        let lenLo = UInt8(len & 0xFF)
        let lenHi = UInt8((len >> 8) & 0xFF)
        var frame: [UInt8] = [XVisionConfig.moYoungMagic[0], XVisionConfig.moYoungMagic[1], lenLo, lenHi, model, feature]
        frame.append(contentsOf: payload)
        return Data(frame)
    }

    private func encodeVarint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
        return out
    }

    private func handleIncomingBytes(_ bytes: [UInt8]) {
        appendLog("RX brut len=\(bytes.count) [\(hexString(bytes, limit: 32))]")
        rxBuffer.append(contentsOf: bytes)
        while rxBuffer.count >= 2 {
            var magicIndex: Int?
            for i in 0..<(rxBuffer.count - 1) {
                if rxBuffer[i] == XVisionConfig.moYoungMagic[0] && rxBuffer[i + 1] == XVisionConfig.moYoungMagic[1] {
                    magicIndex = i
                    break
                }
            }
            guard let start = magicIndex else {
                if rxBuffer.last == XVisionConfig.moYoungMagic[0] {
                    let dropped = Array(rxBuffer.dropLast())
                    if !dropped.isEmpty {
                        appendLog("RX écarté: [\(hexString(dropped, limit: 24))]")
                    }
                    rxBuffer = [XVisionConfig.moYoungMagic[0]]
                } else {
                    appendLog("RX écarté: [\(hexString(rxBuffer, limit: 24))]")
                    rxBuffer.removeAll()
                }
                return
            }
            if start > 0 {
                let dropped = Array(rxBuffer.prefix(start))
                appendLog("RX aligné, écarté: [\(hexString(dropped, limit: 24))]")
                rxBuffer.removeFirst(start)
            }
            guard rxBuffer.count >= 6 else { return }
            let payloadLen = (Int(rxBuffer[3]) << 8) | Int(rxBuffer[2])
            let totalLen = payloadLen + 6
            guard rxBuffer.count >= totalLen else {
                appendLog("RX partiel \(rxBuffer.count)/\(totalLen)")
                return
            }
            let completePacket = Array(rxBuffer.prefix(totalLen))
            rxBuffer.removeFirst(totalLen)
            decodeMoYoungPacket(completePacket)
        }
    }

    private func evaluateLowBatteryAlert(level: Int) {
        let lowThreshold = batteryLowThreshold
        let criticalThreshold = min(max(batteryPowerOffThreshold + 5, 10), max(lowThreshold - 1, 1))
        let isCharging = (batteryCharging == true)

        if level >= lowThreshold + 5 {
            hasAnnouncedLowBattery = false
            hasAnnouncedCriticalBattery = false
            return
        }
        if level >= criticalThreshold + 5 {
            hasAnnouncedCriticalBattery = false
        }
        if isCharging {
            return
        }
        guard !isProcessing, !isPurgingFiles, !awaitingCaptureCompletion, !wifiTransferRequested else {
            return
        }
        if level <= criticalThreshold {
            if !hasAnnouncedCriticalBattery {
                hasAnnouncedCriticalBattery = true
                hasAnnouncedLowBattery = true
                let msg = "Alerte critique : batterie des lunettes à \(level) pour cent. Rechargez-les immédiatement."
                appendLog("Alerte batterie critique (\(level)%, seuil=\(criticalThreshold)%)")
                SpeechManager.shared.speak(msg, interrupt: false)
            }
        } else if level <= lowThreshold {
            if !hasAnnouncedLowBattery {
                hasAnnouncedLowBattery = true
                let msg = "Attention, batterie des lunettes faible : \(level) pour cent. Pensez à les recharger."
                appendLog("Alerte batterie faible (\(level)%, seuil=\(lowThreshold)%)")
                SpeechManager.shared.speak(msg, interrupt: false)
            }
        }
    }

    private func decodeBatteryInfo(_ payload: [UInt8]) {
        let fields = parseProtobufVarints(payload)
        if let chargingRaw = fields[1] {
            batteryCharging = (chargingRaw != 0)
        }
        if let lowRaw = fields[4], (1...50).contains(lowRaw) {
            batteryLowThreshold = lowRaw
        }
        if let offRaw = fields[5], (1...25).contains(offRaw) {
            batteryPowerOffThreshold = offRaw
        }
        if let fullRaw = fields[7] {
            batteryChargeFull = (fullRaw != 0)
        }
        if let rawVoltage = fields[3], (2500...5000).contains(rawVoltage) {
            batteryVoltageMv = rawVoltage
        }
        if let level = fields[2], (0...100).contains(level) {
            batteryLevel = level
        }
        let lvlText = batteryLevel.map { "\($0)%" } ?? "?"
        let voltText = batteryVoltageMv.map { "\($0)mV" } ?? "?"
        let chargeText = fields[1].map { "\($0)" } ?? "?"
        let fullText = fields[7].map { "\($0)" } ?? "?"
        appendLog("BatteryInfo: \(lvlText) \(voltText) charge=\(chargeText) plein=\(fullText) seuilBas=\(batteryLowThreshold) seuilOff=\(batteryPowerOffThreshold)")
        lastBatteryUpdate = Date()
        batteryFallbackTask?.cancel()
        batteryFallbackTask = nil
        resolveBatteryWaiter(batteryLevel)
        if let level = batteryLevel {
            evaluateLowBatteryAlert(level: level)
        }
    }

    private func decodeMoYoungPacket(_ packet: [UInt8]) {
        guard packet.count >= 6 else { return }
        let model = packet[4]
        let feature = packet[5]
        let payload = Array(packet.dropFirst(6))
        appendLog("RX trame m=\(model) f=\(feature) len=\(payload.count) [\(hexString(payload, limit: 40))]")

        if model == 0xFF && feature == 0 {
            let cmd = pendingAckQueue.isEmpty ? nil : pendingAckQueue.removeFirst()
            let cmdLabel = cmd.map { "(\($0.model),\($0.feature))" } ?? "(?)"
            if payload.isEmpty {
                appendLog("ACK OK pour \(cmdLabel)")
                if cmd?.model == 4 && cmd?.feature == 3 {
                    if deleteAckWaiter != nil {
                        resolveDeleteAckWaiter(.ok)
                    } else {
                        appendLog("ACK OK tardif ignoré pour (4,3)")
                    }
                }
            } else if payload.count == 4 {
                let code = UInt32(payload[0])
                    | (UInt32(payload[1]) << 8)
                    | (UInt32(payload[2]) << 16)
                    | (UInt32(payload[3]) << 24)
                appendLog("ACK ERR code=\(code) pour \(cmdLabel)")
                if cmd?.model == 4 && cmd?.feature == 1 {
                    pendingObservationAfterPurge = false
                    wifiTimeoutTask?.cancel()
                    wifiTimeoutTask = nil
                    wifiDeadline = nil
                    wifiTransferRequested = false
                    wifiHeartbeatAlive = false
                    wifiHeartbeatCounter = 1
                    purgeOnlyMode = false
                    awaitingCaptureCompletion = false
                    wifiSwitcher.restorePreviousNetwork()
                    let msg = "Commande Wi-Fi refusée : \(describeWifiErrorCode(code))."
                    lastDescription = msg
                    SpeechManager.shared.speak(msg)
                } else if cmd?.model == 4 && cmd?.feature == 3 {
                    if deleteAckWaiter != nil {
                        resolveDeleteAckWaiter(.error(code))
                    } else {
                        appendLog("ACK ERR tardif code=\(code) ignoré pour (4,3)")
                    }
                } else if cmd?.model == XVisionConfig.takePhotoModel && cmd?.feature == XVisionConfig.takePhotoFeature {
                    cancelCaptureTasks()
                    awaitingCaptureCompletion = false
                    let msg = "Prise de photo refusée par les lunettes (code \(code))."
                    lastDescription = msg
                    SpeechManager.shared.speak(msg)
                }
            } else {
                appendLog("ACK inattendu len=\(payload.count) pour \(cmdLabel)")
                if cmd?.model == 4 && cmd?.feature == 3 {
                    resolveDeleteAckWaiter(.error(UInt32.max))
                }
            }
            return
        }

        if model == 1 && feature == 1 {
            decodeBatteryInfo(payload)
        } else if model == 1 && feature == 4 {
            let fields = parseProtobufVarints(payload)
            let previousCount = self.photosHDCount
            let picCount = fields[2] ?? fields[1] ?? previousCount
            self.photosHDCount = picCount
            if fileCountWaiter != nil {
                resolveFileCountWaiter(picCount)
                return
            }
            if isPurgingFiles && currentDeletingFile != nil {
                self.deletePushCount = picCount
                appendLog("FileCount push pendant purge : \(previousCount)->\(picCount)")
                if deletePushWaiter != nil {
                    resolveDeletePushWaiter(picCount)
                }
                return
            }
            if !hasInitialCount {
                hasInitialCount = true
                appendLog("Compteur initial Photos HD = \(picCount)")
                if !hasRequestedInitialBattery {
                    requestBatteryInfo(reason: "init après FileCount")
                }
                return
            }
            if picCount > previousCount {
                if isProcessing || isPurgingFiles {
                    appendLog("FileCount \(previousCount)->\(picCount) pendant traitement")
                    return
                }
                sawFileCountIncrement = true
                let msg = "Photos HD : \(self.photosHDCount)"
                self.lastDescription = msg
                SpeechManager.shared.speak(msg)
                if !wifiTransferRequested {
                    awaitingCaptureCompletion = true
                    if isGlassesBusy {
                        appendLog("FileCount \(previousCount)->\(picCount) pendant activité -> attente RunningStatus=idle")
                    } else {
                        scheduleWifiTransfer(afterNanoseconds: 300_000_000, reason: "FileCount idle")
                    }
                }
            } else if picCount < previousCount {
                appendLog("FileCount mis à jour : \(previousCount)->\(picCount)")
            } else {
                appendLog("FileCount inchangé : \(picCount)")
            }
        } else if model == 1 && feature == 9 {
            let fields = parseProtobufVarints(payload)
            let activeFields = fields.filter { $0.value != 0 }.sorted { $0.key < $1.key }
            let wasBusy = isGlassesBusy
            isGlassesBusy = !activeFields.isEmpty
            lastActiveStatusFields = activeFields.map { $0.key }
            if activeFields.isEmpty {
                appendLog("RunningStatus: idle")
                resolveIdleWaiter()
            } else {
                let summary = activeFields.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
                appendLog("RunningStatus: actifs=[\(summary)]")
            }
            if isGlassesBusy {
                if awaitingCaptureCompletion {
                    sawCaptureActivity = true
                }
                if wifiScheduleTask != nil {
                    wifiScheduleTask?.cancel()
                    wifiScheduleTask = nil
                    appendLog("Planification Wi-Fi annulée : lunettes actives")
                }
            } else {
                if awaitingCaptureCompletion && (sawCaptureActivity || sawFileCountIncrement) && !wifiTransferRequested && !isProcessing && !isPurgingFiles {
                    if sawFileCountIncrement {
                        scheduleWifiTransfer(afterNanoseconds: 200_000_000, reason: "idle après FileCount")
                    } else if wasBusy {
                        verifyCaptureResultAndProceed(reason: "idle après capture")
                    }
                }
            }
        } else if model == 1 && feature == 10 {
            sendHeartbeatResponse()
        } else if model == 4 && feature == 6 {
            let fields = parseProtobufVarints(payload)
            let wifiState = fields[1] ?? 0
            appendLog("Wi-Fi lunettes (4,6) état=\(wifiState) (\(describeWifiState(wifiState)))")
            if wifiState == 0 {
                let msg = "Wi-Fi des lunettes activé, connexion..."
                self.lastDescription = msg
                self.wifiSwitcher.connectToGlasses { [weak self] result in
                    guard let self = self else { return }
                    switch result {
                    case .connected(let verifiedSSID):
                        if verifiedSSID {
                            self.appendLog("Wi-Fi auto associé (SSID vérifié : \(XVisionConfig.glassesWifiSSID))")
                        } else {
                            self.appendLog("Wi-Fi auto appliqué pour \(XVisionConfig.glassesWifiSSID) (attente 4,4)")
                        }
                        SpeechManager.shared.speak("Connexion au Wi-Fi des lunettes.")
                    case .fallbackManual(let reason):
                        self.appendLog("Wi-Fi auto indisponible -> bascule manuelle : \(reason)")
                        let manualMsg = "Wi-Fi des lunettes activé. Connectez l'iPhone au réseau \(XVisionConfig.glassesWifiSSID)."
                        self.lastDescription = manualMsg
                        SpeechManager.shared.speak(manualMsg)
                    case .failed(let errorText):
                        self.appendLog("Wi-Fi auto échec : \(errorText)")
                        let manualMsg = "Connexion automatique refusée. Connectez l'iPhone au réseau \(XVisionConfig.glassesWifiSSID)."
                        self.lastDescription = manualMsg
                        SpeechManager.shared.speak(manualMsg)
                    }
                }
            } else {
                pendingObservationAfterPurge = false
                wifiTimeoutTask?.cancel()
                wifiTimeoutTask = nil
                wifiDeadline = nil
                wifiTransferRequested = false
                wifiHeartbeatAlive = false
                wifiHeartbeatCounter = 1
                purgeOnlyMode = false
                awaitingCaptureCompletion = false
                wifiSwitcher.restorePreviousNetwork()
                let msg = "Échec d'activation du Wi-Fi des lunettes : \(describeWifiState(wifiState))."
                self.lastDescription = msg
                SpeechManager.shared.speak(msg)
            }
        } else if model == 4 && feature == 4 {
            if let baseUrl = parseProtobufString(payload, fieldNumber: 1) {
                let normalizedBase = baseUrl.hasSuffix("/") ? baseUrl : baseUrl + "/"
                let isPurgeOnly = self.purgeOnlyMode
                let mode = self.activeCaptureMode
                appendLog("URL FileUrlBase: \(normalizedBase) [\(appStateLabel()), \(isPurgeOnly ? "purge" : "transfert"), mode=\(mode.rawValue)]")
                activeSessionTask?.cancel()
                activeSessionTask = Task {
                    await self.handleGlassesWifiSession(baseUrl: normalizedBase, purgeOnly: isPurgeOnly, mode: mode)
                }
            } else {
                appendLog("URL Base illisible (4,4)")
            }
        }
    }

    private func fetchFromGlassesWithRetry(
        url: URL,
        label: String,
        maxDuration: TimeInterval,
        initialDelayNanoseconds: UInt64
    ) async throws -> (data: Data, statusCode: Int) {
        if initialDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: initialDelayNanoseconds)
        }
        let deadline = Date().addingTimeInterval(maxDuration)
        var attempt = 0
        while true {
            guard !Task.isCancelled, glassesPeripheral?.state == .connected else {
                throw CancellationError()
            }
            attempt += 1
            let config = URLSessionConfiguration.ephemeral
            config.allowsCellularAccess = false
            config.waitsForConnectivity = false
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 10
            let session = URLSession(configuration: config)
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.timeoutInterval = 6
            request.setValue("close", forHTTPHeaderField: "Connection")
            do {
                let (data, response) = try await session.data(for: request)
                session.invalidateAndCancel()
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 503 && Date() < deadline {
                    appendLog("HTTP \(label) essai \(attempt) = 503 [\(appStateLabel())], nouvelle tentative")
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    continue
                }
                if attempt > 1 {
                    appendLog("HTTP \(label) réussi à l'essai \(attempt) [\(appStateLabel())]")
                }
                return (data, status)
            } catch {
                session.invalidateAndCancel()
                let nsError = error as NSError
                let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).map { " sub=\($0.domain):\($0.code)" } ?? ""
                appendLog("HTTP \(label) essai \(attempt) ERR \(nsError.code)\(underlying) [\(appStateLabel())] : \(nsError.localizedDescription)")
                if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorAppTransportSecurityRequiresSecureConnection {
                    appendLog("ATS bloque HTTP local (vérifiez NSAllowsLocalNetworking dans Info.plist)")
                    throw error
                }
                if nsError.domain == NSURLErrorDomain &&
                    nsError.code == NSURLErrorNotConnectedToInternet &&
                    UIApplication.shared.applicationState != .active &&
                    !hasPromptedReturnToForeground {
                    hasPromptedReturnToForeground = true
                    SpeechManager.shared.speak("Revenez dans xVision pour transférer la photo.", interrupt: false)
                }
                if !isRetryableNetworkError(error) || Date() >= deadline {
                    throw error
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func handleGlassesWifiSession(baseUrl: String, purgeOnly: Bool, mode: ObservationMode) async {
        guard !isProcessing else { return }
        let sessionID = UUID()
        currentSessionID = sessionID
        let glassesHost = URL(string: baseUrl)?.host
        wifiTimeoutTask?.cancel()
        wifiTimeoutTask = nil
        wifiDeadline = nil
        hasPromptedReturnToForeground = false
        isProcessing = true
        isPurgingFiles = true
        var pendingCaptureToTrigger = false
        let modeForNextCapture = pendingObservationMode
        var compressTask: Task<Data?, Never>? = nil
        defer {
            compressTask?.cancel()
            if self.currentSessionID == sessionID {
                self.isPurgingFiles = false
                self.isProcessing = false
                self.activeSessionTask = nil
                self.currentSessionID = nil
            }
            if pendingCaptureToTrigger && !Task.isCancelled {
                self.pendingCaptureTask?.cancel()
                self.pendingCaptureTask = Task { @MainActor in
                    defer {
                        if !Task.isCancelled {
                            self.pendingCaptureTask = nil
                        }
                    }
                    if self.isGlassesBusy {
                        self.appendLog("Prise de photo post-purge différée : attente RunningStatus=idle")
                        await self.waitForIdle(maxNanoseconds: 10_000_000_000)
                    }
                    guard !Task.isCancelled else { return }
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard !Task.isCancelled else { return }
                    if self.isGlassesBusy {
                        self.appendLog("Prise de photo post-purge : lunettes encore occupées, nouvelle attente")
                        await self.waitForIdle(maxNanoseconds: 5_000_000_000)
                        guard !Task.isCancelled else { return }
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        guard !Task.isCancelled else { return }
                    }
                    guard !self.isProcessing,
                          !self.isPurgingFiles,
                          !self.wifiTransferRequested,
                          !self.awaitingCaptureCompletion,
                          let peripheral = self.glassesPeripheral,
                          peripheral.state == .connected,
                          let writeChar = self.writeCharacteristic else { return }
                    guard !self.isGlassesBusy else {
                        let msg = "Les lunettes sont encore occupées après la suppression. Réessayez."
                        self.appendLog("OBS post-purge annulée : lunettes toujours busy")
                        self.lastDescription = msg
                        SpeechManager.shared.speak(msg)
                        return
                    }
                    SpeechManager.shared.speak("Mémoire vidée.")
                    self.sendTakePhotoCommand(peripheral: peripheral, writeChar: writeChar, mode: modeForNextCapture)
                }
            }
        }

        guard let configURL = URL(string: baseUrl + "media.config") else {
            pendingObservationAfterPurge = false
            disableGlassesWifi()
            return
        }

        do {
            let (configData, configStatus) = try await fetchFromGlassesWithRetry(
                url: configURL,
                label: "media.config",
                maxDuration: 25,
                initialDelayNanoseconds: 200_000_000
            )
            appendLog("HTTP media.config = \(configStatus) (\(configData.count)o)")
            guard (200...299).contains(configStatus) else {
                pendingObservationAfterPurge = false
                disableGlassesWifi()
                let errMsg = "Liste des médias inaccessible sur les lunettes (HTTP \(configStatus))."
                self.lastDescription = errMsg
                SpeechManager.shared.speak(errMsg)
                return
            }

            let configText = String(data: configData, encoding: .utf8) ?? ""
            let preview = configText
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: " | ")
                .prefix(120)
            let files = configText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let jpgFiles = files.filter { $0.lowercased().hasSuffix(".jpg") || $0.lowercased().hasSuffix(".jpeg") }
            appendLog("media.config: \(jpgFiles.count) photo(s) / \(files.count) entrée(s) : \(preview)")

            var targetFile: String? = nil
            var hasDownloadedPhoto = false
            let photoNumberForSpeech = photosHDCount

            if !purgeOnly {
                guard let chosenFile = jpgFiles.last ?? files.last,
                      let fileURL = buildMediaFileURL(baseUrl: baseUrl, targetFile: chosenFile) else {
                    disableGlassesWifi()
                    SpeechManager.shared.speak("Aucune photo trouvée sur les lunettes.")
                    return
                }
                let (imageData, fileStatus) = try await fetchFromGlassesWithRetry(
                    url: fileURL,
                    label: chosenFile,
                    maxDuration: 15,
                    initialDelayNanoseconds: 0
                )
                appendLog("HTTP photo \(chosenFile) = \(fileStatus) (\(imageData.count)o)")
                guard (200...299).contains(fileStatus), UIImage(data: imageData) != nil else {
                    disableGlassesWifi()
                    SpeechManager.shared.speak("Fichier image illisible.")
                    return
                }
                targetFile = chosenFile
                hasDownloadedPhoto = true
                lastCapturedImageData = imageData
                compressTask = Task.detached(priority: .userInitiated) {
                    resizeAndCompressData(imageData, maxDimension: mode.maxDimension, quality: mode.jpegQuality)
                }
            } else if jpgFiles.isEmpty {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
                disableGlassesWifi()
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
                let finalCount = await queryFileCountAndWait(reason: "vérification media.config vide", timeoutNanoseconds: 2_500_000_000) ?? photosHDCount
                photosHDCount = finalCount
                let shouldObserve = pendingObservationAfterPurge
                pendingObservationAfterPurge = false
                if finalCount == 0 && shouldObserve {
                    pendingCaptureToTrigger = true
                } else if finalCount > 0 {
                    let msg = "Le compteur indique \(finalCount) photo\(finalCount > 1 ? "s" : ""), mais la liste des lunettes est vide. Prise de photo annulée."
                    lastDescription = msg
                    SpeechManager.shared.speak(msg)
                }
                return
            }

            var filesToDelete: [String] = []
            if let targetFile = targetFile {
                filesToDelete.append(targetFile)
            }
            for file in jpgFiles.reversed() where !filesToDelete.contains(file) {
                filesToDelete.append(file)
            }
            pendingDeleteQueue = filesToDelete
            hasAnnouncedDeleteError = false
            appendLog("Purge planifiée avant (4,2) : \(filesToDelete.count) photo(s)" + (targetFile.map { " (cible prioritaire : \($0))" } ?? " (purge pré-capture)"))

            let knownInitialCount = hasInitialCount ? photosHDCount : nil
            let pass1 = await runDeletePass(files: filesToDelete, inWifiSyncMode: true, knownInitialCount: knownInitialCount)
            pendingDeleteQueue = pass1.remaining
            guard !Task.isCancelled, self.currentSessionID == sessionID else { return }

            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
            disableGlassesWifi()

            var latestCount = pass1.latestCount ?? photosHDCount
            if !pass1.remaining.isEmpty && latestCount > 0 && glassesPeripheral?.state == .connected {
                try? await Task.sleep(nanoseconds: 700_000_000)
                await waitForIdle(maxNanoseconds: 6_000_000_000)
                guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
                let pass2 = await runDeletePass(files: pass1.remaining, inWifiSyncMode: false)
                pendingDeleteQueue = pass2.remaining
                latestCount = pass2.latestCount ?? latestCount
            }

            let finalCount: Int
            if pendingDeleteQueue.isEmpty && latestCount == 0 {
                finalCount = 0
                photosHDCount = 0
                appendLog("Bilan purge : reste compteur=0, non confirmés=0")
            } else {
                finalCount = await queryFileCountAndWait(reason: "bilan final purge", timeoutNanoseconds: 2_500_000_000) ?? latestCount
                photosHDCount = finalCount
                appendLog("Bilan purge : reste compteur=\(finalCount), non confirmés=\(pendingDeleteQueue.count)")
            }

            if finalCount > 0 && !hasAnnouncedDeleteError {
                hasAnnouncedDeleteError = true
            }

            if purgeOnly {
                let shouldObserve = pendingObservationAfterPurge
                pendingObservationAfterPurge = false
                if finalCount == 0 && shouldObserve && glassesPeripheral?.state == .connected {
                    pendingCaptureToTrigger = true
                } else if finalCount > 0 {
                    let msg = finalCount == 1
                        ? "Attention, une photo n'a pas pu être supprimée des lunettes. Prise de photo annulée."
                        : "Attention, \(finalCount) photos n'ont pas pu être supprimées des lunettes. Prise de photo annulée."
                    lastDescription = msg
                    SpeechManager.shared.speak(msg)
                }
                return
            }

            if finalCount > 0 {
                SpeechManager.shared.speak("Attention, il reste \(finalCount) photo\(finalCount > 1 ? "s" : "") sur les lunettes.", interrupt: false)
            }

            isPurgingFiles = false
            if hasDownloadedPhoto, let activeCompressTask = compressTask {
                let countMessage = mode.analysisAnnouncement(photoNumber: photoNumberForSpeech)
                lastDescription = countMessage
                SpeechManager.shared.speak(countMessage)
                guard let jpegData = await activeCompressTask.value else {
                    guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
                    SpeechManager.shared.speak("Erreur de préparation de l'image.")
                    return
                }
                guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
                _ = await analyzeCompressedImage(
                    jpegData: jpegData,
                    mode: mode,
                    avoidingGateway: glassesHost
                )
            }
        } catch is CancellationError {
            guard self.currentSessionID == sessionID else { return }
            pendingObservationAfterPurge = false
            appendLog("Transfert Wi-Fi annulé")
            disableGlassesWifi()
        } catch {
            guard self.currentSessionID == sessionID else { return }
            pendingObservationAfterPurge = false
            let nsError = error as NSError
            appendLog("ERR transfert Wi-Fi final (\(nsError.code)): \(nsError.localizedDescription)")
            disableGlassesWifi()
            let errMsg = "Échec du transfert Wi-Fi depuis les lunettes : \(nsError.localizedDescription)"
            self.lastDescription = errMsg
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorAppTransportSecurityRequiresSecureConnection {
                SpeechManager.shared.speak("Accès HTTP local bloqué par la configuration Info.plist.")
            } else if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorNotConnectedToInternet {
                SpeechManager.shared.speak("Transfert Wi-Fi impossible. Vérifiez l'autorisation Réseau local dans les réglages de l'iPhone.")
            } else {
                SpeechManager.shared.speak("Échec du transfert Wi-Fi depuis les lunettes.")
            }
        }
    }

    private func readVarint(_ data: [UInt8], index: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < data.count && shift < 64 {
            let b = data[index]
            index += 1
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 {
                return result
            }
            shift += 7
        }
        return nil
    }

    private func parseProtobufVarints(_ data: [UInt8]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var index = 0
        while index < data.count {
            guard let tag = readVarint(data, index: &index) else { break }
            let fieldNumber = Int(tag >> 3)
            let wireType = Int(tag & 0x07)
            switch wireType {
            case 0:
                guard let val = readVarint(data, index: &index) else { return result }
                result[fieldNumber] = Int(truncatingIfNeeded: val)
            case 1:
                guard index + 8 <= data.count else { return result }
                index += 8
            case 2:
                guard let len64 = readVarint(data, index: &index),
                      len64 <= UInt64(data.count - index) else { return result }
                index += Int(len64)
            case 5:
                guard index + 4 <= data.count else { return result }
                index += 4
            default:
                return result
            }
        }
        return result
    }

    private func parseProtobufString(_ data: [UInt8], fieldNumber targetField: Int) -> String? {
        var index = 0
        while index < data.count {
            guard let tag = readVarint(data, index: &index) else { return nil }
            let fieldNumber = Int(tag >> 3)
            let wireType = Int(tag & 0x07)
            switch wireType {
            case 0:
                guard readVarint(data, index: &index) != nil else { return nil }
            case 1:
                guard index + 8 <= data.count else { return nil }
                index += 8
            case 2:
                guard let len64 = readVarint(data, index: &index),
                      len64 <= UInt64(data.count - index) else { return nil }
                let length = Int(len64)
                if fieldNumber == targetField {
                    return String(bytes: data[index..<(index + length)], encoding: .utf8)
                }
                index += length
            case 5:
                guard index + 4 <= data.count else { return nil }
                index += 4
            default:
                return nil
            }
        }
        return nil
    }

    private func analyzeCompressedImage(jpegData: Data, mode: ObservationMode, avoidingGateway: String?) async -> Bool {
        if let gw = avoidingGateway, !gw.isEmpty {
            let route = await waitForInternetRoute(avoidingGateway: gw, maxDuration: 10)
            guard !Task.isCancelled else { return false }
            let elapsedStr = String(format: "%.2f", route.elapsed)
            if route.ready {
                appendLog("Réseau internet prêt (\(elapsedStr)s, \(route.interfaceLabel))")
            } else {
                appendLog("Attente réseau internet expirée (\(elapsedStr)s, \(route.interfaceLabel))")
            }
        }
        do {
            let result = try await sendToXVisionAPIWithRetry(jpegData: jpegData, mode: mode.rawValue)
            guard !Task.isCancelled else { return false }
            self.lastDescription = result.text
            SpeechManager.shared.speak(result.text)
            return result.success
        } catch is CancellationError {
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            let errMsg = "Erreur de connexion au serveur xVision."
            self.lastDescription = errMsg
            SpeechManager.shared.speak(errMsg)
            return false
        }
    }

    private func sendToXVisionAPIWithRetry(jpegData: Data, mode: String) async throws -> (text: String, success: Bool) {
        let deadline = Date().addingTimeInterval(30)
        var attempt = 0
        while true {
            guard !Task.isCancelled else { throw CancellationError() }
            attempt += 1
            do {
                return try await sendToXVisionAPI(jpegData: jpegData, mode: mode)
            } catch {
                guard !Task.isCancelled else { throw CancellationError() }
                let nsError = error as NSError
                let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).map { " sub=\($0.domain):\($0.code)" } ?? ""
                appendLog("API essai \(attempt) ERR \(nsError.code)\(underlying) [\(appStateLabel())] : \(nsError.localizedDescription)")
                if !isRetryableNetworkError(error) || Date() >= deadline {
                    throw error
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
    }

    private func sendToXVisionAPI(jpegData: Data, mode: String) async throws -> (text: String, success: Bool) {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"mode\"\r\n\r\n".data(using: .utf8)!)
        body.append("\(mode)\r\n".data(using: .utf8)!)
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"photo\"; filename=\"photo.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n".data(using: .utf8)!)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: XVisionConfig.apiURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(XVisionConfig.apiToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 35
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let apiStart = Date()
        let (data, response) = try await session.data(for: request)
        let elapsed = Date().timeIntervalSince(apiStart)
        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        appendLog("API HTTP \(httpCode) mode=\(mode) jpeg=\(jpegData.count)o (\(String(format: "%.2f", elapsed))s)")
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let description = json["description"] as? String {
                return (description, httpCode == 200)
            }
            if let errorMsg = json["error"] as? String {
                return (errorMsg, false)
            }
        }
        return ("Réponse invalide du serveur (HTTP \(httpCode)).", false)
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                connectionStatus = "Scan Bluetooth actif..."
                appendLog("BLE poweredOn -> scan")
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            case .poweredOff:
                connectionStatus = "Bluetooth désactivé sur l'iPhone."
                appendLog("BLE poweredOff")
            default:
                connectionStatus = "Bluetooth indisponible."
                appendLog("BLE state=\(central.state.rawValue)")
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let upper = name.uppercased()
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let hasFEA8 = serviceUUIDs.contains(XVisionConfig.serviceFEA8)
        if hasFEA8 || upper.contains("BV300") || upper.contains("GLASSES") || upper.contains("CYAN") || upper.contains("HEY") {
            Task { @MainActor in
                self.glassesPeripheral = peripheral
                self.glassesPeripheral?.delegate = self
                self.connectionStatus = "Connexion à \(name.isEmpty ? "BV300" : name)..."
                self.appendLog("Découvert: \(name.isEmpty ? "(sans nom)" : name) RSSI=\(RSSI) FEA8=\(hasFEA8)")
                central.stopScan()
                central.connect(peripheral, options: nil)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.connectionStatus = "Lunettes connectées : \(peripheral.name ?? "BV300")"
            self.appendLog("Connecté: \(peripheral.name ?? "BV300")")
            self.currentSessionID = nil
            self.activeSessionTask?.cancel()
            self.activeSessionTask = nil
            self.pendingCaptureTask?.cancel()
            self.pendingCaptureTask = nil
            self.hasInitialCount = false
            self.fe10IsNotifying = false
            self.initialQuerySent = false
            self.resetBatteryState()
            self.resetDeleteState(logIfCancelled: false)
            self.isGlassesBusy = false
            self.lastActiveStatusFields.removeAll()
            self.awaitingCaptureCompletion = false
            self.sawCaptureActivity = false
            self.sawFileCountIncrement = false
            self.captureBaseCount = 0
            self.wifiTransferRequested = false
            self.wifiHeartbeatAlive = false
            self.wifiHeartbeatCounter = 1
            self.lastWifiDisableSentAt = nil
            self.wifiDeadline = nil
            self.hasPromptedReturnToForeground = false
            self.cancelCaptureTasks()
            self.wifiTimeoutTask?.cancel()
            self.wifiTimeoutTask = nil
            self.resetTxState()
            SpeechManager.shared.speak("Lunettes connectées.")
            peripheral.discoverServices([XVisionConfig.serviceFEA8])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let errText = error?.localizedDescription
        Task { @MainActor in
            self.currentSessionID = nil
            self.activeSessionTask?.cancel()
            self.activeSessionTask = nil
            self.pendingCaptureTask?.cancel()
            self.pendingCaptureTask = nil
            self.cancelCaptureTasks()
            self.wifiTimeoutTask?.cancel()
            self.wifiTimeoutTask = nil
            self.wifiDeadline = nil
            self.hasPromptedReturnToForeground = false
            self.wifiSwitcher.restorePreviousNetwork()
            self.resetBatteryState()
            self.resetDeleteState(logIfCancelled: true)
            self.resetTxState()
            self.isProcessing = false
            self.appendLog("Déconnecté" + (errText.map { ": \($0)" } ?? ""))
            self.connectionStatus = "Lunettes déconnectées. Reconnexion..."
            self.writeCharacteristic = nil
            self.rxBuffer.removeAll()
            self.hasInitialCount = false
            self.fe10IsNotifying = false
            self.initialQuerySent = false
            self.isGlassesBusy = false
            self.lastActiveStatusFields.removeAll()
            self.awaitingCaptureCompletion = false
            self.sawCaptureActivity = false
            self.sawFileCountIncrement = false
            self.captureBaseCount = 0
            self.wifiTransferRequested = false
            self.wifiHeartbeatAlive = false
            self.wifiHeartbeatCounter = 1
            self.lastWifiDisableSentAt = nil
            if central.state == .poweredOn {
                central.scanForPeripherals(withServices: nil, options: nil)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let errText = error?.localizedDescription
        if let errText = errText {
            Task { @MainActor in self.appendLog("ERR services: \(errText)") }
            return
        }
        guard let services = peripheral.services else { return }
        for service in services where service.uuid == XVisionConfig.serviceFEA8 {
            peripheral.discoverCharacteristics([XVisionConfig.notifyCharFE10, XVisionConfig.writeCharFE11], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let errText = error?.localizedDescription
        if let errText = errText {
            Task { @MainActor in self.appendLog("ERR chars: \(errText)") }
            return
        }
        guard let characteristics = service.characteristics else { return }
        Task { @MainActor in
            for char in characteristics {
                let propsDesc = self.describeProperties(char.properties)
                if char.uuid == XVisionConfig.notifyCharFE10 {
                    self.appendLog("FE10 props=\(propsDesc) (\(char.properties.rawValue))")
                    peripheral.setNotifyValue(true, for: char)
                } else if char.uuid == XVisionConfig.writeCharFE11 {
                    self.writeCharacteristic = char
                    let nrMax = peripheral.maximumWriteValueLength(for: .withoutResponse)
                    let wrMax = peripheral.maximumWriteValueLength(for: .withResponse)
                    self.appendLog("FE11 props=\(propsDesc) (\(char.properties.rawValue)) NR=\(nrMax) WR=\(wrMax)")
                }
            }
            self.sendInitialFileCountIfReady()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let isNotifying = characteristic.isNotifying
        let uuidStr = characteristic.uuid.uuidString
        let isFE10 = characteristic.uuid == XVisionConfig.notifyCharFE10
        let errText = error?.localizedDescription
        Task { @MainActor in
            if let errText = errText {
                self.appendLog("NOTIFY ERR \(uuidStr): \(errText)")
            } else {
                self.appendLog("NOTIFY \(uuidStr)=\(isNotifying ? "ON" : "OFF")")
                if isFE10 {
                    self.fe10IsNotifying = isNotifying
                    self.sendInitialFileCountIfReady()
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let errText = error?.localizedDescription
        if let errText = errText {
            let uuidStr = characteristic.uuid.uuidString
            Task { @MainActor in self.appendLog("RX ERR \(uuidStr): \(errText)") }
            return
        }
        guard characteristic.uuid == XVisionConfig.notifyCharFE10,
              let data = characteristic.value, !data.isEmpty else { return }
        let bytes = [UInt8](data)
        Task { @MainActor in
            self.handleIncomingBytes(bytes)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let errText = error?.localizedDescription
        let charUUID = characteristic.uuid
        let periphID = peripheral.identifier
        Task { @MainActor in
            guard self.isTxInFlight,
                  self.currentTxWriteType == .withResponse,
                  charUUID == self.currentTxCharacteristic?.uuid,
                  periphID == self.currentTxPeripheral?.identifier else { return }
            if let errText = errText {
                self.appendLog("TX WR ERR: \(errText)")
                self.currentTxChunks.removeAll()
            } else {
                self.appendLog("TX WR OK (reste \(self.currentTxChunks.count))")
            }
            self.sendNextTxChunk()
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        let periphID = peripheral.identifier
        Task { @MainActor in
            guard self.isTxInFlight,
                  self.currentTxWriteType == .withoutResponse,
                  self.currentTxPeripheral?.identifier == periphID else { return }
            self.txResumeTask?.cancel()
            self.txResumeTask = nil
            self.sendNextTxChunk()
        }
    }
}

struct ObserverAvecXVisionIntent: AppIntent {
    static var title: LocalizedStringResource = "Observer avec xVision"
    static var description = IntentDescription("Déclenche l'analyse visuelle automatique xVision.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        XVisionCoordinator.shared.triggerAutomaticObservation(mode: .standard)
        return .result()
    }
}

struct LireAvecXVisionIntent: AppIntent {
    static var title: LocalizedStringResource = "Lire avec xVision"
    static var description = IntentDescription("Prend une photo haute résolution et lit le texte avec xVision.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        XVisionCoordinator.shared.triggerAutomaticObservation(mode: .ocr)
        return .result()
    }
}

struct RelireTexteXVisionIntent: AppIntent {
    static var title: LocalizedStringResource = "Relire le texte avec xVision"
    static var description = IntentDescription("Relance une lecture de texte précise sur la dernière photo capturée.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        XVisionCoordinator.shared.reanalyzeLastPhoto(mode: .ocr)
        return .result()
    }
}

struct DetaillerXVisionIntent: AppIntent {
    static var title: LocalizedStringResource = "Détailler avec xVision"
    static var description = IntentDescription("Demande une description plus détaillée de la dernière photo capturée.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        XVisionCoordinator.shared.reanalyzeLastPhoto(mode: .detail)
        return .result()
    }
}

struct BatterieXVisionIntent: AppIntent {
    static var title: LocalizedStringResource = "Batterie avec xVision"
    static var description = IntentDescription("Annonce le niveau d'autonomie des lunettes BV300.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await XVisionCoordinator.shared.batteryStatusMessage()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct RepeterXVisionIntent: AppIntent {
    static var title: LocalizedStringResource = "Répéter avec xVision"
    static var description = IntentDescription("Relit la dernière description ou le dernier message de xVision.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = XVisionCoordinator.shared.lastDescription
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct AnnulerXVisionIntent: AppIntent {
    static var title: LocalizedStringResource = "Annuler avec xVision"
    static var description = IntentDescription("Annule la capture, le transfert Wi-Fi ou l'analyse en cours.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = XVisionCoordinator.shared.cancelCurrentOperation()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct XVisionShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ObserverAvecXVisionIntent(),
            phrases: [
                "Observer avec \(.applicationName)",
                "Décrire avec \(.applicationName)",
                "Photo HD avec \(.applicationName)"
            ],
            shortTitle: "Observer",
            systemImageName: "eye.fill"
        )
        AppShortcut(
            intent: LireAvecXVisionIntent(),
            phrases: [
                "Lire avec \(.applicationName)",
                "Lire le texte avec \(.applicationName)"
            ],
            shortTitle: "Lire le texte",
            systemImageName: "doc.text.viewfinder"
        )
        AppShortcut(
            intent: RelireTexteXVisionIntent(),
            phrases: [
                "Relire le texte avec \(.applicationName)"
            ],
            shortTitle: "Relire le texte",
            systemImageName: "text.magnifyingglass"
        )
        AppShortcut(
            intent: DetaillerXVisionIntent(),
            phrases: [
                "Détailler avec \(.applicationName)",
                "Plus de détails avec \(.applicationName)"
            ],
            shortTitle: "Détailler",
            systemImageName: "plus.magnifyingglass"
        )
        AppShortcut(
            intent: BatterieXVisionIntent(),
            phrases: [
                "Batterie avec \(.applicationName)",
                "Autonomie avec \(.applicationName)"
            ],
            shortTitle: "Batterie",
            systemImageName: "battery.75"
        )
        AppShortcut(
            intent: RepeterXVisionIntent(),
            phrases: [
                "Répéter avec \(.applicationName)"
            ],
            shortTitle: "Répéter",
            systemImageName: "repeat"
        )
        AppShortcut(
            intent: AnnulerXVisionIntent(),
            phrases: [
                "Annuler avec \(.applicationName)"
            ],
            shortTitle: "Annuler",
            systemImageName: "xmark.circle.fill"
        )
    }
}

struct ContentView: View {
    @StateObject private var coordinator = XVisionCoordinator.shared
    @Environment(\.scenePhase) private var scenePhase

    private var batteryColor: Color {
        guard let level = coordinator.batteryLevel else { return .secondary }
        if level <= 20 { return .red }
        if level <= 50 { return .orange }
        return .green
    }

    private var batteryIconName: String {
        guard let level = coordinator.batteryLevel else { return "battery.0" }
        if level <= 15 { return "battery.0" }
        if level <= 35 { return "battery.25" }
        if level <= 60 { return "battery.50" }
        if level <= 85 { return "battery.75" }
        return "battery.100"
    }

    private var batteryAccessibilityLabel: String {
        guard let level = coordinator.batteryLevel else {
            return "Autonomie des lunettes indisponible, en attente de lecture."
        }
        var label = "Autonomie des lunettes : \(level) pour cent."
        if let time = coordinator.batteryUpdateLabel {
            label += " Mis à jour à \(time)."
        }
        return label
    }

    var body: some View {
        VStack(spacing: 10) {
            Text("xVision")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text(coordinator.connectionStatus)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            VStack(spacing: 4) {
                Text("Photos HD")
                    .font(.headline)
                Text("\(coordinator.photosHDCount)")
                    .font(.system(size: 48, weight: .heavy, design: .rounded))
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(14)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Compteur Photos HD : \(coordinator.photosHDCount)")
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: batteryIconName)
                        .font(.title2.bold())
                        .foregroundColor(batteryColor)
                    Text("Autonomie des lunettes")
                        .font(.headline)
                }
                Text(coordinator.batteryLevel.map { "\($0) %" } ?? "-- %")
                    .font(.system(size: 46, weight: .heavy, design: .rounded))
                    .foregroundColor(batteryColor)
                ProgressView(value: Double(coordinator.batteryLevel ?? 0), total: 100)
                    .tint(batteryColor)
                    .scaleEffect(x: 1, y: 2, anchor: .center)
                    .padding(.horizontal, 12)
                if let level = coordinator.batteryLevel {
                    let details = [
                        coordinator.formattedBatteryVoltage,
                        coordinator.batteryUpdateLabel.map { "Mis à jour à \($0)" }
                    ].compactMap { $0 }.joined(separator: " • ")
                    if !details.isEmpty {
                        Text(details)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else if level >= 0 {
                        EmptyView()
                    }
                } else {
                    Text("Lecture automatique dès la connexion")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 110, maxHeight: .infinity)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(18)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(batteryAccessibilityLabel)
            HStack(spacing: 8) {
                if coordinator.isProcessing {
                    ProgressView()
                }
                Text(coordinator.lastDescription)
                    .font(.footnote)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                Text(coordinator.fullLogText.isEmpty ? "Journal BLE vide." : coordinator.fullLogText)
                    .font(.caption2.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(8)
            }
            .frame(height: 110)
            .background(Color(.tertiarySystemBackground))
            .cornerRadius(8)
            HStack(spacing: 10) {
                Button(action: {
                    coordinator.copyLog()
                }) {
                    Label("Copier le journal", systemImage: "doc.on.doc")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(coordinator.fullLogText.isEmpty)
                ShareLink(item: coordinator.fullLogText) {
                    Label("Partager le journal", systemImage: "square.and.arrow.up")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .disabled(coordinator.fullLogText.isEmpty)
            }
        }
        .padding()
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                coordinator.checkWifiTimeoutIfNeeded()
                coordinator.refreshBatteryIfStale()
            }
        }
    }
}

@main
struct xVisionApp: App {
    init() {
        XVisionShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
