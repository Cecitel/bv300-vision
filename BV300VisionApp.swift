import SwiftUI
import CoreBluetooth
import AVFoundation
import AppIntents
import UIKit

enum CecitelConfig {
    static let apiURL = URL(string: "https://www.cecitel.fr/api-cecitel.php")!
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
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .allowBluetoothA2DP])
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
    @Published var lastDescription: String = "Prêt. Dites : Dis Siri, observer avec Cécitel."
    @Published var isProcessing: Bool = false
    @Published var showCameraCapture: Bool = false

    private var centralManager: CBCentralManager!
    private var glassesPeripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var rxBuffer: [UInt8] = []
    private var expectedPacketLength: Int = 0
    private var hasInitialCount: Bool = false
    private var pendingWifiTransfer: Bool = false
    private var wifiTransferRequested: Bool = false

    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }

    func triggerAutomaticObservation() {
        guard !isProcessing else { return }
        if let peripheral = glassesPeripheral, peripheral.state == .connected, let writeChar = writeCharacteristic {
            pendingWifiTransfer = true
            wifiTransferRequested = false
            SpeechManager.shared.speak("Prise de photo avec les lunettes.")
            let photoPacket = buildMoYoungPacket(model: CecitelConfig.takePhotoModel, feature: CecitelConfig.takePhotoFeature, payload: [0x08, 0x00])
            writeToGlasses(photoPacket, peripheral: peripheral, characteristic: writeChar)
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if self.pendingWifiTransfer && !self.wifiTransferRequested {
                    self.requestGlassesWifiTransfer()
                }
            }
        } else {
            SpeechManager.shared.speak("Ouverture de l'appareil photo.")
            showCameraCapture = true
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
    }

    private func disableGlassesWifi() {
        wifiTransferRequested = false
        pendingWifiTransfer = false
        guard let peripheral = glassesPeripheral, peripheral.state == .connected, let writeChar = writeCharacteristic else { return }
        let packet = buildMoYoungPacket(model: 4, feature: 2, payload: [])
        writeToGlasses(packet, peripheral: peripheral, characteristic: writeChar)
    }

    private func deleteRemoteMediaFile(_ fileName: String) {
        guard let peripheral = glassesPeripheral, peripheral.state == .connected, let writeChar = writeCharacteristic else { return }
        let nameBytes = Array(fileName.utf8)
        var payload: [UInt8] = [0x08, 0x01, 0x12]
        payload.append(contentsOf: encodeVarint(UInt64(nameBytes.count)))
        payload.append(contentsOf: nameBytes)
        let packet = buildMoYoungPacket(model: 4, feature: 3, payload: payload)
        writeToGlasses(packet, peripheral: peripheral, characteristic: writeChar)
    }

    private func writeToGlasses(_ data: Data, peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        let writeType: CBCharacteristicWriteType = characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(data, for: characteristic, type: writeType)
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
        if expectedPacketLength == 0 && bytes.count >= 6 && bytes[0] == 0x4D && bytes[1] == 0x59 {
            let payloadLen = (Int(bytes[3]) << 8) | Int(bytes[2])
            expectedPacketLength = payloadLen + 6
            rxBuffer = []
        }
        guard expectedPacketLength > 0 else { return }
        rxBuffer.append(contentsOf: bytes)
        if rxBuffer.count >= expectedPacketLength {
            let completePacket = Array(rxBuffer.prefix(expectedPacketLength))
            rxBuffer.removeAll()
            expectedPacketLength = 0
            decodeMoYoungPacket(completePacket)
        }
    }

    private func decodeMoYoungPacket(_ packet: [UInt8]) {
        guard packet.count >= 6 else { return }
        let model = packet[4]
        let feature = packet[5]
        let payload = Array(packet.dropFirst(6))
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
        } else if model == 4 && feature == 4 {
            if let baseUrl = parseFirstProtobufString(payload) {
                let normalizedBase = baseUrl.hasSuffix("/") ? baseUrl : baseUrl + "/"
                Task {
                    await self.downloadLatestPhotoFromGlasses(baseUrl: normalizedBase)
                }
            }
        }
    }

    private func downloadLatestPhotoFromGlasses(baseUrl: String) async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { self.isProcessing = false }
        guard let configURL = URL(string: baseUrl + "media.config") else {
            disableGlassesWifi()
            return
        }
        do {
            let (configData, _) = try await URLSession.shared.data(from: configURL)
            let configText = String(data: configData, encoding: .utf8) ?? ""
            let files = configText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let jpgFiles = files.filter { $0.lowercased().hasSuffix(".jpg") || $0.lowercased().hasSuffix(".jpeg") }
            guard let targetFile = jpgFiles.last ?? files.last, let fileURL = URL(string: baseUrl + targetFile) else {
                disableGlassesWifi()
                SpeechManager.shared.speak("Aucune photo trouvée sur les lunettes.")
                return
            }
            let (imageData, _) = try await URLSession.shared.data(from: fileURL)
            deleteRemoteMediaFile(targetFile)
            disableGlassesWifi()
            guard let image = UIImage(data: imageData) else {
                SpeechManager.shared.speak("Fichier image illisible.")
                return
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await analyzeImageWithCecitelAPI(image)
        } catch {
            disableGlassesWifi()
            let errMsg = "Échec du transfert Wi-Fi depuis les lunettes."
            self.lastDescription = errMsg
            SpeechManager.shared.speak(errMsg)
        }
    }

    private func parseProtobufVarints(_ data: [UInt8]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var index = 0
        while index < data.count {
            let tag = data[index]
            index += 1
            let fieldNumber = Int(tag >> 3)
            let wireType = tag & 0x07
            if wireType == 0 {
                var value = 0
                var shift = 0
                while index < data.count {
                    let b = data[index]
                    index += 1
                    value |= Int(b & 0x7F) << shift
                    if (b & 0x80) == 0 { break }
                    shift += 7
                }
                result[fieldNumber] = value
            } else if wireType == 2 {
                var length = 0
                var shift = 0
                while index < data.count {
                    let b = data[index]
                    index += 1
                    length |= Int(b & 0x7F) << shift
                    if (b & 0x80) == 0 { break }
                    shift += 7
                }
                index += length
            } else {
                break
            }
        }
        return result
    }

    private func parseFirstProtobufString(_ data: [UInt8]) -> String? {
        var index = 0
        while index < data.count {
            let tag = data[index]
            index += 1
            let wireType = tag & 0x07
            if wireType == 2 {
                var length = 0
                var shift = 0
                while index < data.count {
                    let b = data[index]
                    index += 1
                    length |= Int(b & 0x7F) << shift
                    if (b & 0x80) == 0 { break }
                    shift += 7
                }
                guard index + length <= data.count else { return nil }
                return String(bytes: data[index..<(index + length)], encoding: .utf8)
            } else {
                break
            }
        }
        return nil
    }

    func processCapturedImage(_ image: UIImage) {
        guard !isProcessing else { return }
        isProcessing = true
        photosHDCount += 1
        Task {
            defer { self.isProcessing = false }
            await analyzeImageWithCecitelAPI(image)
        }
    }

    private func analyzeImageWithCecitelAPI(_ image: UIImage) async {
        let countMessage = "Analyse de la photo HD numéro \(photosHDCount) en cours."
        lastDescription = countMessage
        SpeechManager.shared.speak(countMessage)
        guard let jpegData = resizeAndCompress(image: image, maxDimension: 1280, quality: 0.78) else {
            SpeechManager.shared.speak("Erreur de préparation de l'image.")
            return
        }
        let base64Image = jpegData.base64EncodedString()
        let payload: [String: Any] = [
            "action": "observer_init",
            "image": base64Image,
            "question": "Décris précisément ce qui se trouve devant moi pour une personne aveugle, en français, de manière claire et directe."
        ]
        do {
            let responseText = try await sendToCecitelAPI(payload: payload)
            self.lastDescription = responseText
            SpeechManager.shared.speak(responseText)
        } catch {
            let errMsg = "Erreur de connexion au serveur Cécitel."
            self.lastDescription = errMsg
            SpeechManager.shared.speak(errMsg)
        }
    }

    private func sendToCecitelAPI(payload: [String: Any]) async throws -> String {
        var request = URLRequest(url: CecitelConfig.apiURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(CecitelConfig.apiToken, forHTTPHeaderField: "X-Cecitel-Token")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, _) = try await URLSession.shared.data(for: request)
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let reponse = json["reponse"] as? String { return reponse }
            if let texte = json["texte"] as? String { return texte }
            if let erreur = json["erreur"] as? String { return erreur }
        }
        return String(data: data, encoding: .utf8) ?? "Réponse vide."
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
            SpeechManager.shared.speak("Lunettes connectées.")
            peripheral.discoverServices([CecitelConfig.serviceFEA8])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.connectionStatus = "Lunettes déconnectées. Reconnexion..."
            self.writeCharacteristic = nil
            self.rxBuffer.removeAll()
            self.expectedPacketLength = 0
            self.hasInitialCount = false
            self.wifiTransferRequested = false
            central.scanForPeripherals(withServices: nil, options: nil)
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

struct AutoCameraView: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onImageCaptured: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: AutoCameraView
        init(_ parent: AutoCameraView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImageCaptured(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

struct ContentView: View {
    @StateObject private var coordinator = CecitelCoordinator.shared

    var body: some View {
        VStack(spacing: 24) {
            Text("Cécitel")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(coordinator.connectionStatus)
                .font(.headline)
                .multilineTextAlignment(.center)
            VStack(spacing: 8) {
                Text("Photos HD")
                    .font(.title2)
                Text("\(coordinator.photosHDCount)")
                    .font(.system(size: 72, weight: .heavy, design: .rounded))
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
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .sheet(isPresented: $coordinator.showCameraCapture) {
            AutoCameraView { image in
                coordinator.processCapturedImage(image)
            }
        }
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
