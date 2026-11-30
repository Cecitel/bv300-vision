import SwiftUI
import CoreBluetooth
import AVFoundation
import AudioToolbox
import UIKit
import AppIntents

@main
struct BV300VisionApp: App {
    @StateObject private var xController = BV300VisionController.xShared
    var body: some Scene {
        WindowGroup {
            ContentView(xController: xController)
                .onAppear {
                    xController.startBluetooth()
                }
        }
    }
}

struct ObserverEnvironnementIntent: AppIntent {
    static var title: LocalizedStringResource = "Observer"
    static var description = IntentDescription("Prend une photo via les lunettes Blackview BV300 et lit la description vocale.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let sResult = await BV300VisionController.xShared.runCaptureForSiriIntent()
        return .result(dialog: IntentDialog(stringLiteral: sResult))
    }
}

struct BV300ShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ObserverEnvironnementIntent(),
            phrases: [
                "Observer avec \(.applicationName)",
                "Décrire avec \(.applicationName)"
            ],
            shortTitle: "Observer",
            systemImageName: "eyeglasses"
        )
    }
}

struct ContentView: View {
    @ObservedObject var xController: BV300VisionController
    var body: some View {
        VStack(spacing: 14) {
            Text("Cécitel Vision BV300")
                .font(.title2.bold())
                .foregroundColor(.blue)
                .accessibilityAddTraits(.isHeader)
            Text(xController.sStatusMessage)
                .font(.body)
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity)
                .background(Color(white: 0.12))
                .cornerRadius(12)
                .accessibilityLabel("État : \(xController.sStatusMessage)")
            Button(action: {
                xController.captureAndAnalyzeViaBle(bSpeakResultDirectly: true)
            }) {
                Text("Analyser avec les lunettes")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 58)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(!xController.bIsConnected || xController.bIsBusy)
            Toggle("Annoncer les trames bouton (réglage)", isOn: $xController.bAnnounceBlePackets)
                .foregroundColor(.white)
                .padding(.horizontal, 8)
            if !xController.sLastDescription.isEmpty {
                ScrollView {
                    Text(xController.sLastDescription)
                        .font(.body)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .background(Color(white: 0.12))
                .cornerRadius(12)
                Button(action: {
                    xController.speakText(xController.sLastDescription)
                }) {
                    Text("Relire la description")
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .tint(.blue)
            }
            if !xController.sLastBleHexPacket.isEmpty {
                Text("Dernière trame BLE : \(xController.sLastBleHexPacket)")
                    .font(.caption.monospaced())
                    .foregroundColor(.yellow)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !xController.sDiscoveredGattSummary.isEmpty {
                Text(xController.sDiscoveredGattSummary)
                    .font(.caption2.monospaced())
                    .foregroundColor(.gray)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer()
        }
        .padding()
        .background(Color.black.ignoresSafeArea())
    }
}

@MainActor
final class BV300VisionController: NSObject, ObservableObject {
    static let xShared = BV300VisionController()
    private let sServerUrl: String = "https://www.cecitel.fr/bv300/analyse-bv300.php"
    private let sApiToken: String = "jTghS4mtC7zVQi925d8fvP3WLIZRnpAw"
    private let aDeviceNamePrefixes: [String] = ["BV300", "HeyCyan", "DA_ECHO", "MoYoung", "Glass"]
    // Inscrire ici la suite hexadécimale exacte relevée lors de l'appui bouton (ex: "BC 02 01 00")
    private let sButtonTriggerHex: String = ""
    private let aPreferredWriteUuids: [CBUUID] = [
        CBUUID(string: "DE5BF72A-D711-4E47-AF26-65E3012A5DC7"),
        CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"),
        CBUUID(string: "FFF2")
    ]
    @Published var bIsConnected: Bool = false
    @Published var bIsBusy: Bool = false
    @Published var bAnnounceBlePackets: Bool = false
    @Published var sStatusMessage: String = "Initialisation Bluetooth..."
    @Published var sLastDescription: String = ""
    @Published var sLastBleHexPacket: String = ""
    @Published var sDiscoveredGattSummary: String = ""
    private var xCentralManager: CBCentralManager!
    private var xPeripheral: CBPeripheral?
    private var xWriteCharacteristic: CBCharacteristic?
    private var aNotifyCharacteristics: [CBCharacteristic] = []
    private let xSpeechSynthesizer: AVSpeechSynthesizer = AVSpeechSynthesizer()
    private var xBleImageBuffer: Data = Data()
    private var bReceivingBleImage: Bool = false
    private var bSpeakDirectlyOnFinish: Bool = true
    private var xTimeoutTask: Task<Void, Never>?
    private var xIntentContinuation: CheckedContinuation<String, Never>?

    override init() {
        super.init()
        configureAudioSessionForGlasses()
        xCentralManager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "fr.cecitel.bv300.bleonly"]
        )
    }

    private func configureAudioSessionForGlasses() {
        let zAudioSession = AVAudioSession.sharedInstance()
        do {
            try zAudioSession.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothA2DP, .duckOthers])
            try zAudioSession.setActive(true)
        } catch {
            sStatusMessage = "Erreur audio : \(error.localizedDescription)"
        }
    }

    private func playImmediateTriggerFeedback() {
        configureAudioSessionForGlasses()
        AudioServicesPlaySystemSound(1113)
        speakText("Photo.")
    }

    func speakText(_ sText: String) {
        configureAudioSessionForGlasses()
        if xSpeechSynthesizer.isSpeaking {
            xSpeechSynthesizer.stopSpeaking(at: .immediate)
        }
        let zUtterance = AVSpeechUtterance(string: sText)
        zUtterance.voice = AVSpeechSynthesisVoice(language: "fr-FR")
        zUtterance.rate = AVSpeechUtteranceDefaultSpeechRate
        zUtterance.volume = 1.0
        xSpeechSynthesizer.speak(zUtterance)
    }

    func startBluetooth() {
        if xCentralManager.state == .poweredOn && xPeripheral == nil {
            sStatusMessage = "Recherche des lunettes BV300..."
            xCentralManager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    func runCaptureForSiriIntent() async -> String {
        if bIsBusy {
            return "Une analyse est déjà en cours."
        }
        if !bIsConnected {
            startBluetooth()
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !bIsConnected {
                return "Les lunettes BV300 ne sont pas connectées."
            }
        }
        return await withCheckedContinuation { zContinuation in
            xIntentContinuation = zContinuation
            captureAndAnalyzeViaBle(bSpeakResultDirectly: false, bAlreadyAnnounced: true)
        }
    }

    func captureAndAnalyzeViaBle(bSpeakResultDirectly: Bool, bAlreadyAnnounced: Bool = false) {
        guard bIsConnected, !bIsBusy else { return }
        guard let zPeripheral = xPeripheral, let zCharacteristic = xWriteCharacteristic else {
            finishCurrentCycle(with: "Canal Bluetooth des lunettes indisponible.")
            return
        }
        bIsBusy = true
        bSpeakDirectlyOnFinish = bSpeakResultDirectly
        xBleImageBuffer.removeAll()
        bReceivingBleImage = true
        sStatusMessage = "Capture photo Bluetooth en cours..."
        if bSpeakResultDirectly && !bAlreadyAnnounced {
            playImmediateTriggerFeedback()
        }
        let zCommandData = Data([0xBC, 0x06, 0x01, 0x00])
        let zWriteType: CBCharacteristicWriteType = zCharacteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        zPeripheral.writeValue(zCommandData, for: zCharacteristic, type: zWriteType)
        xTimeoutTask?.cancel()
        xTimeoutTask = Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            if !Task.isCancelled && self.bReceivingBleImage {
                self.finishCurrentCycle(with: "Délai dépassé pour la réception de la photo.")
            }
        }
    }

    private func processIncomingBleChunk(_ zChunk: Data, from sCharUuid: String) {
        if !bReceivingBleImage || zChunk.count <= 20 {
            let sHex = zChunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let sFormattedPacket = "[\(sCharUuid)] \(sHex)"
            sLastBleHexPacket = sFormattedPacket
            if !bReceivingBleImage && bAnnounceBlePackets {
                speakText("Trame : \(sHex)")
            }
            let sNormalizedTrigger = sButtonTriggerHex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if !bReceivingBleImage && !bIsBusy && !sNormalizedTrigger.isEmpty && (sHex == sNormalizedTrigger || sFormattedPacket.uppercased() == sNormalizedTrigger) {
                playImmediateTriggerFeedback()
                captureAndAnalyzeViaBle(bSpeakResultDirectly: true, bAlreadyAnnounced: true)
                return
            }
        }
        guard bReceivingBleImage else { return }
        let zSoiMarker = Data([0xFF, 0xD8])
        let zEoiMarker = Data([0xFF, 0xD9])
        if xBleImageBuffer.isEmpty {
            if let zSoiRange = zChunk.range(of: zSoiMarker) {
                xBleImageBuffer.append(zChunk.subdata(in: zSoiRange.lowerBound..<zChunk.endIndex))
            }
            return
        } else {
            xBleImageBuffer.append(zChunk)
        }
        if xBleImageBuffer.count > 1024, let zEoiRange = xBleImageBuffer.range(of: zEoiMarker, options: .backwards) {
            let zCompleteJpeg = xBleImageBuffer.subdata(in: 0..<zEoiRange.upperBound)
            xTimeoutTask?.cancel()
            bReceivingBleImage = false
            xBleImageBuffer.removeAll()
            if let zImage = UIImage(data: zCompleteJpeg), let zNormalizedJpeg = zImage.jpegData(compressionQuality: 0.82) {
                sStatusMessage = "Image \(Int(zImage.size.width))x\(Int(zImage.size.height)) reçue. Envoi..."
                Task {
                    await uploadPhotoAndFinish(zJpegData: zNormalizedJpeg)
                }
            } else {
                finishCurrentCycle(with: "Image Bluetooth illisible.")
            }
        }
    }

    private func uploadPhotoAndFinish(zJpegData: Data) async {
        guard let zUrl = URL(string: sServerUrl) else {
            finishCurrentCycle(with: "Adresse du serveur invalide.")
            return
        }
        let sBoundary = "Boundary-\(UUID().uuidString)"
        var zRequest = URLRequest(url: zUrl)
        zRequest.httpMethod = "POST"
        zRequest.timeoutInterval = 25
        zRequest.setValue("Bearer \(sApiToken)", forHTTPHeaderField: "Authorization")
        zRequest.setValue("multipart/form-data; boundary=\(sBoundary)", forHTTPHeaderField: "Content-Type")
        var zBody = Data()
        zBody.append("--\(sBoundary)\r\n".data(using: .utf8)!)
        zBody.append("Content-Disposition: form-data; name=\"photo\"; filename=\"bv300.jpg\"\r\n".data(using: .utf8)!)
        zBody.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        zBody.append(zJpegData)
        zBody.append("\r\n--\(sBoundary)--\r\n".data(using: .utf8)!)
        zRequest.httpBody = zBody
        do {
            let (zResponseData, zResponse) = try await URLSession.shared.data(for: zRequest)
            guard let zHttpResponse = zResponse as? HTTPURLResponse else {
                finishCurrentCycle(with: "Réponse serveur invalide.")
                return
            }
            if let zJson = try JSONSerialization.jsonObject(with: zResponseData) as? [String: Any],
               zHttpResponse.statusCode == 200,
               let sDescription = zJson["description"] as? String {
                sLastDescription = sDescription
                finishCurrentCycle(with: sDescription)
            } else {
                finishCurrentCycle(with: "Erreur lors de l'analyse sur le serveur.")
            }
        } catch {
            finishCurrentCycle(with: "Erreur de connexion Internet.")
        }
    }

    private func finishCurrentCycle(with sMessage: String) {
        xTimeoutTask?.cancel()
        bReceivingBleImage = false
        bIsBusy = false
        xBleImageBuffer.removeAll()
        sStatusMessage = sMessage
        if let zContinuation = xIntentContinuation {
            xIntentContinuation = nil
            zContinuation.resume(returning: sMessage)
        } else if bSpeakDirectlyOnFinish {
            speakText(sMessage)
        }
    }
}

extension BV300VisionController: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let aPeripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let zRestored = aPeripherals.first else { return }
        Task { @MainActor in
            xPeripheral = zRestored
            zRestored.delegate = self
            if zRestored.state == .connected {
                zRestored.discoverServices(nil)
            }
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            if central.state == .poweredOn {
                startBluetooth()
            } else if central.state == .poweredOff {
                bIsConnected = false
                sStatusMessage = "Bluetooth désactivé sur l'iPhone."
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let sName = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        Task { @MainActor in
            let bMatches = aDeviceNamePrefixes.contains { sPrefix in
                sName.localizedCaseInsensitiveContains(sPrefix)
            }
            guard bMatches else { return }
            xCentralManager.stopScan()
            xPeripheral = peripheral
            peripheral.delegate = self
            xCentralManager.connect(peripheral, options: nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            bIsConnected = false
            xPeripheral = nil
            xWriteCharacteristic = nil
            aNotifyCharacteristics.removeAll()
            sDiscoveredGattSummary = ""
            if bReceivingBleImage {
                finishCurrentCycle(with: "Connexion Bluetooth perdue avec les lunettes.")
            }
            startBluetooth()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let aServices = peripheral.services else { return }
        for zService in aServices {
            peripheral.discoverCharacteristics(nil, for: zService)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let aCharacteristics = service.characteristics else { return }
        Task { @MainActor in
            for zChar in aCharacteristics {
                if aPreferredWriteUuids.contains(zChar.uuid) {
                    xWriteCharacteristic = zChar
                } else if xWriteCharacteristic == nil && (zChar.properties.contains(.write) || zChar.properties.contains(.writeWithoutResponse)) {
                    xWriteCharacteristic = zChar
                }
                if zChar.properties.contains(.notify) || zChar.properties.contains(.indicate) {
                    if !aNotifyCharacteristics.contains(where: { $0.uuid == zChar.uuid }) {
                        aNotifyCharacteristics.append(zChar)
                        peripheral.setNotifyValue(true, for: zChar)
                    }
                }
            }
            let sWriteId = xWriteCharacteristic?.uuid.uuidString ?? "aucun"
            let sNotifyList = aNotifyCharacteristics.map { $0.uuid.uuidString }.joined(separator: ", ")
            sDiscoveredGattSummary = "Écriture : \(sWriteId) | Écoute : \(sNotifyList)"
            if xWriteCharacteristic != nil && !aNotifyCharacteristics.isEmpty && !bIsConnected {
                bIsConnected = true
                sStatusMessage = "Lunettes BV300 connectées."
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let zData = characteristic.value else { return }
        let sShortUuid = String(characteristic.uuid.uuidString.prefix(8))
        Task { @MainActor in
            processIncomingBleChunk(zData, from: sShortUuid)
        }
    }
}
