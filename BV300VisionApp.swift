import SwiftUI
import CoreBluetooth
import AVFoundation
import AppIntents
import UIKit

enum CecitelConfig {
    static let apiURL = URL(string: "https://www.cecitel.fr/BV300Vision.php")!
    static let apiToken = "jTghS4mtC7zVQi925d8fvP3WLIZRnpAw"
    static let glassesWifiSSID = "Cecitel-BV300"
    static let glassesWifiPassword = "12345678"
    static let serviceFEA8 = CBUUID(string: "FEA8")
    static let notifyCharFE10 = CBUUID(string: "FE10")
    static let writeCharFE11 = CBUUID(string: "FE11")
    static let moYoungMagic: [UInt8] = [0x4D, 0x59]
    static let takePhotoModel: UInt8 = 2
    static let takePhotoFeature: UInt8 = 0
}

@MainActor
final class SpeechManager: NSObject, ObservableObject {
    static let shared = SpeechManager()
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if synthesizer.isSpeaking {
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
final class CecitelCoordinator: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = CecitelCoordinator()

    @Published var photosHDCount: Int = 0
    @Published var connectionStatus: String = "Recherche des lunettes BV300..."
    @Published var lastDescription: String = "Prêt. Dites : Dis Siri, observer avec Cécitel Vision."
    @Published var bleLog: String = ""
    @Published var isProcessing: Bool = false

    private var centralManager: CBCentralManager!
    private var glassesPeripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var rxBuffer: [UInt8] = []
    private var hasInitialCount: Bool = false
    private var pendingWifiTransfer: Bool = false
    private var wifiTransferRequested: Bool = false
    private var wifiTimeoutTask: Task<Void, Never>?

    private var txQueue: [(data: Data, peripheral: CBPeripheral, characteristic: CBCharacteristic)] = []
    private var currentTxChunks: [Data] = []
    private var currentTxPeripheral: CBPeripheral?
    private var currentTxCharacteristic: CBCharacteristic?
    private var currentTxWriteType: CBCharacteristicWriteType = .withoutResponse
    private var isTxInFlight: Bool = false
    private var txResumeTask: Task<Void, Never>?

    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }

    private func appendLog(_ line: String) {
        let existing = bleLog.isEmpty ? [] : bleLog.components(separatedBy: "\n")
        bleLog = (existing + [line]).suffix(8).joined(separator: "\n")
    }

    func triggerAutomaticObservation() {
        guard !isProcessing else { return }
        guard let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else {
            let msg = "Les lunettes BV300 ne sont pas connectées."
            lastDescription = msg
            SpeechManager.shared.speak(msg)
            return
        }
        pendingWifiTransfer = true
        wifiTransferRequested = false
        SpeechManager.shared.speak("Prise de photo avec les lunettes.")
        let photoPacket = buildMoYoungPacket(
            model: CecitelConfig.takePhotoModel,
            feature: CecitelConfig.takePhotoFeature,
            payload: [0x08, 0x00]
        )
        writeToGlasses(photoPacket, peripheral: peripheral, characteristic: writeChar)
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self.pendingWifiTransfer && !self.wifiTransferRequested && !self.isProcessing {
                self.requestGlassesWifiTransfer()
            }
        }
    }

    func requestGlassesWifiTransfer() {
        guard !wifiTransferRequested,
              let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else { return }
        wifiTransferRequested = true
        let ssidBytes = Array(CecitelConfig.glassesWifiSSID.utf8)
        let passBytes = Array(CecitelConfig.glassesWifiPassword.utf8)
        var wifiPayload: [UInt8] = [0x08, 0x00, 0x12]
        wifiPayload.append(contentsOf: encodeVarint(UInt64(ssidBytes.count)))
        wifiPayload.append(contentsOf: ssidBytes)
        wifiPayload.append(0x1A)
        wifiPayload.append(contentsOf: encodeVarint(UInt64(passBytes.count)))
        wifiPayload.append(contentsOf: passBytes)
        wifiPayload.append(contentsOf: [0x20, 0x09])
        let packet = buildMoYoungPacket(model: 4, feature: 1, payload: wifiPayload)
        writeToGlasses(packet, peripheral: peripheral, characteristic: writeChar)

        wifiTimeoutTask?.cancel()
        wifiTimeoutTask = Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            if self.wifiTransferRequested && !self.isProcessing {
                self.disableGlassesWifi()
                let msg = "Délai dépassé pour la connexion Wi-Fi aux lunettes."
                self.lastDescription = msg
                SpeechManager.shared.speak(msg)
            }
        }
    }

    private func disableGlassesWifi() {
        wifiTimeoutTask?.cancel()
        wifiTimeoutTask = nil
        wifiTransferRequested = false
        pendingWifiTransfer = false
        guard let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else { return }
        let packet = buildMoYoungPacket(model: 4, feature: 2, payload: [])
        writeToGlasses(packet, peripheral: peripheral, characteristic: writeChar)
    }

    private func deleteRemoteMediaFile(_ fileName: String) {
        guard let peripheral = glassesPeripheral,
              peripheral.state == .connected,
              let writeChar = writeCharacteristic else { return }
        let nameBytes = Array(fileName.utf8)
        var payload: [UInt8] = [0x08, 0x01, 0x12]
        payload.append(contentsOf: encodeVarint(UInt64(nameBytes.count)))
        payload.append(contentsOf: nameBytes)
        let packet = buildMoYoungPacket(model: 4, feature: 3, payload: payload)
        writeToGlasses(packet, peripheral: peripheral, characteristic: writeChar)
    }

    private func writeToGlasses(_ data: Data, peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        let model = data.count > 4 ? data[4] : 0
        let feature = data.count > 5 ? data[5] : 0
        let writeType: CBCharacteristicWriteType = characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let rawMax = peripheral.maximumWriteValueLength(for: writeType)
        let chunkSize = rawMax > 0 ? rawMax : 20
        appendLog("TX m=\(model) f=\(feature) len=\(data.count) chunk=\(chunkSize) \(writeType == .withResponse ? "WR" : "NR")")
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
        let writeType: CBCharacteristicWriteType = item.characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let rawMax = item.peripheral.maximumWriteValueLength(for: writeType)
        let chunkSize = rawMax > 0 ? rawMax : 20
        let bytes = [UInt8](item.data)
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
                appendLog("TX attente buffer BLE...")
                return
            }
            let chunk = currentTxChunks.removeFirst()
            peripheral.writeValue(chunk, for: characteristic, type: .withoutResponse)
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
        }
    }

    private func resetTxState() {
        txResumeTask?.cancel()
        txResumeTask = nil
        txQueue.removeAll()
        currentTxChunks.removeAll()
        currentTxPeripheral = nil
        currentTxCharacteristic = nil
        isTxInFlight = false
    }

    private func buildMoYoungPacket(model: UInt8, feature: UInt8, payload: [UInt8]) -> Data {
        let len = UInt16(payload.count)
        let lenLo = UInt8(len & 0xFF)
        let lenHi = UInt8((len >> 8) & 0xFF)
        var frame: [UInt8] = [CecitelConfig.moYoungMagic[0], CecitelConfig.moYoungMagic[1], lenLo, lenHi, model, feature]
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
        rxBuffer.append(contentsOf: bytes)
        while rxBuffer.count >= 2 {
            var magicIndex: Int?
            for i in 0..<(rxBuffer.count - 1) {
                if rxBuffer[i] == CecitelConfig.moYoungMagic[0] && rxBuffer[i + 1] == CecitelConfig.moYoungMagic[1] {
                    magicIndex = i
                    break
                }
            }
            guard let start = magicIndex else {
                if rxBuffer.last == CecitelConfig.moYoungMagic[0] {
                    rxBuffer = [CecitelConfig.moYoungMagic[0]]
                } else {
                    rxBuffer.removeAll()
                }
                return
            }
            if start > 0 {
                rxBuffer.removeFirst(start)
            }
            guard rxBuffer.count >= 6 else { return }
            let payloadLen = (Int(rxBuffer[3]) << 8) | Int(rxBuffer[2])
            let totalLen = payloadLen + 6
            guard rxBuffer.count >= totalLen else { return }
            let completePacket = Array(rxBuffer.prefix(totalLen))
            rxBuffer.removeFirst(totalLen)
            decodeMoYoungPacket(completePacket)
        }
    }

    private func decodeMoYoungPacket(_ packet: [UInt8]) {
        guard packet.count >= 6 else { return }
        let model = packet[4]
        let feature = packet[5]
        let payload = Array(packet.dropFirst(6))
        let hexPreview = payload.prefix(12).map { String(format: "%02X", $0) }.joined(separator: " ")
        appendLog("RX m=\(model) f=\(feature) len=\(payload.count) [\(hexPreview)]")

        if model == 1 && feature == 4 {
            let fields = parseProtobufVarints(payload)
            let previousCount = self.photosHDCount
            let picCount = fields[2] ?? fields[1] ?? (previousCount + 1)
            self.photosHDCount = picCount
            if !hasInitialCount {
                hasInitialCount = true
                return
            }
            let msg = "Photos HD : \(self.photosHDCount)"
            self.lastDescription = msg
            SpeechManager.shared.speak(msg)
            if (picCount > previousCount || pendingWifiTransfer) && !isProcessing {
                pendingWifiTransfer = true
                requestGlassesWifiTransfer()
            }
        } else if model == 4 && feature == 6 {
            let msg = "Wi-Fi des lunettes activé, attente de l'adresse..."
            self.lastDescription = msg
            SpeechManager.shared.speak("Wi-Fi des lunettes activé.")
        } else if model == 4 && feature == 4 {
            if let baseUrl = parseProtobufString(payload, fieldNumber: 1) {
                let normalizedBase = baseUrl.hasSuffix("/") ? baseUrl : baseUrl + "/"
                appendLog("URL: \(normalizedBase)")
                Task {
                    await self.downloadLatestPhotoFromGlasses(baseUrl: normalizedBase)
                }
            } else {
                appendLog("URL Base illisible (4,4)")
            }
        }
    }

    private func downloadLatestPhotoFromGlasses(baseUrl: String) async {
        guard !isProcessing else { return }
        wifiTimeoutTask?.cancel()
        wifiTimeoutTask = nil
        isProcessing = true
        defer { self.isProcessing = false }
        guard let configURL = URL(string: baseUrl + "media.config") else {
            disableGlassesWifi()
            return
        }
        do {
            let (configData, configResponse) = try await URLSession.shared.data(from: configURL)
            let configStatus = (configResponse as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(configStatus) else {
                disableGlassesWifi()
                let errMsg = "Liste des médias inaccessible sur les lunettes (HTTP \(configStatus))."
                self.lastDescription = errMsg
                SpeechManager.shared.speak(errMsg)
                return
            }
            let configText = String(data: configData, encoding: .utf8) ?? ""
            let files = configText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let jpgFiles = files.filter { $0.lowercased().hasSuffix(".jpg") || $0.lowercased().hasSuffix(".jpeg") }
            guard let targetFile = jpgFiles.last ?? files.last,
                  let fileURL = URL(string: baseUrl + targetFile) else {
                disableGlassesWifi()
                SpeechManager.shared.speak("Aucune photo trouvée sur les lunettes.")
                return
            }
            let (imageData, fileResponse) = try await URLSession.shared.data(from: fileURL)
            let fileStatus = (fileResponse as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(fileStatus), let image = UIImage(data: imageData) else {
                disableGlassesWifi()
                SpeechManager.shared.speak("Fichier image illisible.")
                return
            }
            disableGlassesWifi()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let success = await analyzeImageWithBV300API(image)
            if success {
                deleteRemoteMediaFile(targetFile)
            }
        } catch {
            disableGlassesWifi()
            let errMsg = "Échec du transfert Wi-Fi depuis les lunettes : \(error.localizedDescription)"
            self.lastDescription = errMsg
            SpeechManager.shared.speak("Échec du transfert Wi-Fi depuis les lunettes.")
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

    private func analyzeImageWithBV300API(_ image: UIImage) async -> Bool {
        let countMessage = "Analyse de la photo HD numéro \(photosHDCount) en cours."
        lastDescription = countMessage
        SpeechManager.shared.speak(countMessage)
        guard let jpegData = resizeAndCompress(image: image, maxDimension: 1280, quality: 0.78) else {
            SpeechManager.shared.speak("Erreur de préparation de l'image.")
            return false
        }
        do {
            let result = try await sendToBV300API(jpegData: jpegData, mode: "standard")
            self.lastDescription = result.text
            SpeechManager.shared.speak(result.text)
            return result.success
        } catch {
            let errMsg = "Erreur de connexion au serveur Cécitel."
            self.lastDescription = errMsg
            SpeechManager.shared.speak(errMsg)
            return false
        }
    }

    private func sendToBV300API(jpegData: Data, mode: String) async throws -> (text: String, success: Bool) {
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

        var request = URLRequest(url: CecitelConfig.apiURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 35
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(CecitelConfig.apiToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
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

    private func resizeAndCompress(image: UIImage, maxDimension: CGFloat, quality: CGFloat) -> Data? {
        let size = image.size
        let ratio = min(maxDimension / max(size.width, size.height), 1.0)
        let targetSize = CGSize(width: size.width * ratio, height: size.height * ratio)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: quality)
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                connectionStatus = "Scan Bluetooth actif..."
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            case .poweredOff:
                connectionStatus = "Bluetooth désactivé sur l'iPhone."
            default:
                connectionStatus = "Bluetooth indisponible."
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let upper = name.uppercased()
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let hasFEA8 = serviceUUIDs.contains(CecitelConfig.serviceFEA8)
        if hasFEA8 || upper.contains("BV300") || upper.contains("GLASSES") || upper.contains("CYAN") || upper.contains("HEY") {
            Task { @MainActor in
                self.glassesPeripheral = peripheral
                self.glassesPeripheral?.delegate = self
                self.connectionStatus = "Connexion à \(name.isEmpty ? "BV300" : name)..."
                central.stopScan()
                central.connect(peripheral, options: nil)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.connectionStatus = "Lunettes connectées : \(peripheral.name ?? "BV300")"
            self.hasInitialCount = false
            self.wifiTransferRequested = false
            self.pendingWifiTransfer = false
            self.resetTxState()
            SpeechManager.shared.speak("Lunettes connectées.")
            peripheral.discoverServices([CecitelConfig.serviceFEA8])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.wifiTimeoutTask?.cancel()
            self.wifiTimeoutTask = nil
            self.resetTxState()
            self.connectionStatus = "Lunettes déconnectées. Reconnexion..."
            self.writeCharacteristic = nil
            self.rxBuffer.removeAll()
            self.hasInitialCount = false
            self.wifiTransferRequested = false
            self.pendingWifiTransfer = false
            if central.state == .poweredOn {
                central.scanForPeripherals(withServices: nil, options: nil)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for service in services where service.uuid == CecitelConfig.serviceFEA8 {
            peripheral.discoverCharacteristics([CecitelConfig.notifyCharFE10, CecitelConfig.writeCharFE11], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristics = service.characteristics else { return }
        Task { @MainActor in
            for char in characteristics {
                if char.uuid == CecitelConfig.notifyCharFE10 {
                    peripheral.setNotifyValue(true, for: char)
                } else if char.uuid == CecitelConfig.writeCharFE11 {
                    self.writeCharacteristic = char
                    let nrMax = peripheral.maximumWriteValueLength(for: .withoutResponse)
                    let wrMax = peripheral.maximumWriteValueLength(for: .withResponse)
                    self.appendLog("FE11 props=\(char.properties.rawValue) NR=\(nrMax) WR=\(wrMax)")
                    let queryPacket = self.buildMoYoungPacket(model: 1, feature: 4, payload: [])
                    self.writeToGlasses(queryPacket, peripheral: peripheral, characteristic: char)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == CecitelConfig.notifyCharFE10,
              let data = characteristic.value, !data.isEmpty else { return }
        let bytes = [UInt8](data)
        Task { @MainActor in
            self.handleIncomingBytes(bytes)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            guard self.isTxInFlight,
                  self.currentTxWriteType == .withResponse,
                  characteristic.uuid == self.currentTxCharacteristic?.uuid else { return }
            if let error = error {
                self.appendLog("TX ERR: \(error.localizedDescription)")
                self.currentTxChunks.removeAll()
            }
            self.sendNextTxChunk()
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            guard self.isTxInFlight,
                  self.currentTxWriteType == .withoutResponse,
                  self.currentTxPeripheral?.identifier == peripheral.identifier else { return }
            self.txResumeTask?.cancel()
            self.txResumeTask = nil
            self.sendNextTxChunk()
        }
    }
}

struct ObserverAvecCecitelIntent: AppIntent {
    static var title: LocalizedStringResource = "Observer avec Cécitel"
    static var description = IntentDescription("Déclenche l'analyse visuelle automatique Cécitel.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        CecitelCoordinator.shared.triggerAutomaticObservation()
        return .result()
    }
}

struct CecitelShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ObserverAvecCecitelIntent(),
            phrases: [
                "Observer avec \(.applicationName)",
                "Décrire avec \(.applicationName)",
                "Photo HD avec \(.applicationName)"
            ],
            shortTitle: "Observer",
            systemImageName: "eye.fill"
        )
    }
}

struct ContentView: View {
    @StateObject private var coordinator = CecitelCoordinator.shared

    var body: some View {
        VStack(spacing: 16) {
            Text("Cécitel")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(coordinator.connectionStatus)
                .font(.headline)
                .multilineTextAlignment(.center)
            VStack(spacing: 6) {
                Text("Photos HD")
                    .font(.title2)
                Text("\(coordinator.photosHDCount)")
                    .font(.system(size: 64, weight: .heavy, design: .rounded))
            }
            .padding()
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(16)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Compteur Photos HD : \(coordinator.photosHDCount)")
            Button(action: {
                coordinator.triggerAutomaticObservation()
            }) {
                Text(coordinator.isProcessing ? "Analyse en cours..." : "Observer maintenant")
                    .font(.title.bold())
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(coordinator.isProcessing ? Color.gray : Color.blue)
                    .cornerRadius(20)
            }
            .disabled(coordinator.isProcessing)
            .accessibilityHint("Active le comportement automatique unique de capture et description vocale.")
            Text(coordinator.lastDescription)
                .font(.body)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !coordinator.bleLog.isEmpty {
                Text(coordinator.bleLog)
                    .font(.caption2.monospaced())
                    .lineLimit(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(.tertiarySystemBackground))
                    .cornerRadius(8)
            }
        }
        .padding()
    }
}

@main
struct CecitelApp: App {
    init() {
        CecitelShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
