import SwiftUI
import CoreBluetooth
import AVFoundation
import AudioToolbox
import MediaPlayer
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

struct LogLineItem: Identifiable, Hashable {
    let id = UUID()
    let sText: String
}

struct ContentView: View {
    @ObservedObject var xController: BV300VisionController
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("CÉCITEL VISION")
                    .font(.system(size: 28, weight: .heavy))
                    .foregroundColor(Color(red: 0.2, green: 0.85, blue: 1.0))
                    .accessibilityAddTraits(.isHeader)
                Text(xController.sStatusMessage)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.yellow)
                    .multilineTextAlignment(.center)
                    .padding(14)
                    .frame(maxWidth: .infinity)
                    .background(Color(white: 0.1))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.yellow, lineWidth: 3)
                    )
                    .cornerRadius(12)
                VStack(alignment: .leading, spacing: 8) {
                    Text("SIGNAUX UNIQUES DÉTECTÉS (\(xController.aUniqueSignalKeys.count))")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundColor(Color(red: 0.2, green: 1.0, blue: 0.4))
                    if xController.aUniqueSignalKeys.isEmpty {
                        Text("Aucun signal reçu pour le moment.")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                    } else {
                        ForEach(xController.aUniqueSignalKeys, id: \.self) { sKey in
                            let iCount = xController.dUniqueSignals[sKey] ?? 1
                            Text("\(sKey)  (\(iCount) fois)")
                                .font(.system(size: 18, weight: .heavy, design: .monospaced))
                                .foregroundColor(iCount <= 3 ? .yellow : Color(red: 0.2, green: 0.85, blue: 1.0))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Text(xController.sGattSummary)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.top, 4)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color(red: 0.2, green: 1.0, blue: 0.4), lineWidth: 3)
                )
                .cornerRadius(12)
                Button(action: {
                    xController.captureAndAnalyzeViaBle(bSpeakResultDirectly: true)
                }) {
                    Text("ANALYSER MAINTENANT")
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(xController.bIsConnected && !xController.bIsBusy ? Color(red: 0.0, green: 0.45, blue: 1.0) : Color(white: 0.25))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color(red: 0.4, green: 0.85, blue: 1.0), lineWidth: 3)
                        )
                        .cornerRadius(12)
                }
                .disabled(!xController.bIsConnected || xController.bIsBusy)
                Button(action: {
                    xController.startButtonCalibration()
                }) {
                    Text(xController.bLearningButton ? "APPUYEZ SUR LE BOUTON..." : "ENREGISTRER LE BOUTON")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(xController.bLearningButton ? Color(red: 0.2, green: 1.0, blue: 0.4) : Color.yellow)
                        .cornerRadius(12)
                }
                .disabled(!xController.bIsConnected || xController.bIsBusy)
                HStack(spacing: 10) {
                    Button(action: {
                        xController.toggleFreezeDisplay()
                    }) {
                        Text(xController.bFreezeDisplay ? "REPRENDRE" : "FIGER ÉCRAN")
                            .font(.system(size: 18, weight: .heavy))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .background(xController.bFreezeDisplay ? Color(red: 0.2, green: 1.0, blue: 0.4) : Color(red: 0.2, green: 0.85, blue: 1.0))
                            .cornerRadius(12)
                    }
                    Button(action: {
                        xController.clearLogs()
                    }) {
                        Text("EFFACER LOGS")
                            .font(.system(size: 18, weight: .heavy))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .background(Color.red)
                            .cornerRadius(12)
                    }
                }
                Button(action: {
                    xController.copyAllLogsToClipboard()
                }) {
                    Text("COPIER TOUS LES LOGS (\(xController.iTotalLogLines))")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(Color.orange)
                        .cornerRadius(12)
                }
                Button(action: {
                    xController.shareLogFile()
                }) {
                    Text("PARTAGER LE FICHIER LOG")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(Color(red: 0.45, green: 0.2, blue: 0.85))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color(red: 0.7, green: 0.5, blue: 1.0), lineWidth: 2)
                        )
                        .cornerRadius(12)
                }
                if !xController.sLastDescription.isEmpty {
                    Text(xController.sLastDescription)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color(white: 0.1))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color(red: 0.2, green: 0.85, blue: 1.0), lineWidth: 3)
                        )
                        .cornerRadius(12)
                    Button(action: {
                        xController.speakText(xController.sLastDescription)
                    }) {
                        Text("RELIRE")
                            .font(.system(size: 22, weight: .heavy))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity, minHeight: 60)
                            .background(Color(red: 0.2, green: 0.85, blue: 1.0))
                            .cornerRadius(12)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(xController.bFreezeDisplay ? "LOGS CHRONOLOGIQUES (ÉCRAN FIGÉ)" : "LOGS CHRONOLOGIQUES EN DIRECT")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundColor(.orange)
                    ForEach(xController.aVisibleLogs) { zItem in
                        Text(zItem.sText)
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.orange, lineWidth: 2)
                )
                .cornerRadius(12)
            }
            .padding(14)
        }
        .background(Color.black.ignoresSafeArea())
    }
}

@MainActor
final class BV300VisionController: NSObject, ObservableObject {
    static let xShared = BV300VisionController()
    private let sServerUrl: String = "https://www.cecitel.fr/bv300/analyse-bv300.php"
    private let sApiToken: String = "jTghS4mtC7zVQi925d8fvP3WLIZRnpAw"
    private let sSavedTriggerKey: String = "bv300_saved_button_trigger"
    private let aDeviceNamePrefixes: [String] = ["BV300", "HeyCyan", "DA_ECHO", "MoYoung", "Glass"]
    private let aPreferredWriteUuids: [CBUUID] = [
        CBUUID(string: "DE5BF72A-D711-4E47-AF26-65E3012A5DC7"),
        CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"),
        CBUUID(string: "FFF2")
    ]
    @Published var bIsConnected: Bool = false
    @Published var bIsBusy: Bool = false
    @Published var bLearningButton: Bool = false
    @Published var bFreezeDisplay: Bool = false
    @Published var iTotalLogLines: Int = 0
    @Published var sStatusMessage: String = "Recherche des lunettes..."
    @Published var sGattSummary: String = "Canaux : en attente..."
    @Published var sLastDescription: String = ""
    @Published var aUniqueSignalKeys: [String] = []
    @Published var dUniqueSignals: [String: Int] = [:]
    @Published var aVisibleLogs: [LogLineItem] = []
    private var aAllLogsBuffer: [LogLineItem] = []
    private let xLogFileUrl: URL
    private let xTimeFormatter: DateFormatter
    private var xCentralManager: CBCentralManager!
    private var xPeripheral: CBPeripheral?
    private var xWriteCharacteristic: CBCharacteristic?
    private var aNotifyCharacteristics: [CBCharacteristic] = []
    private let xSpeechSynthesizer: AVSpeechSynthesizer = AVSpeechSynthesizer()
    private var xVolumeObservation: NSKeyValueObservation?
    private var xBleImageBuffer: Data = Data()
    private var bReceivingBleImage: Bool = false
    private var bSpeakDirectlyOnFinish: Bool = true
    private var xTimeoutTask: Task<Void, Never>?
    private var xIntentContinuation: CheckedContinuation<String, Never>?

    override init() {
        let zDocs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        xLogFileUrl = zDocs.appendingPathComponent("bv300_logs.txt")
        xTimeFormatter = DateFormatter()
        xTimeFormatter.dateFormat = "HH:mm:ss.SSS"
        super.init()
        loadExistingLogFile()
        configureAudioSessionForGlasses()
        setupHardwareButtonObservers()
        xCentralManager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "fr.cecitel.bv300.bleonly"]
        )
    }

    private func loadExistingLogFile() {
        guard let sContent = try? String(contentsOf: xLogFileUrl, encoding: .utf8), !sContent.isEmpty else { return }
        let aLines = sContent.components(separatedBy: .newlines).filter { !$0.isEmpty }
        aAllLogsBuffer = aLines.suffix(500).map { LogLineItem(sText: $0) }
        aVisibleLogs = aAllLogsBuffer
        iTotalLogLines = aLines.count
    }

    private func appendLog(_ sMessage: String) {
        let sLine = "[\(xTimeFormatter.string(from: Date()))] \(sMessage)"
        let zItem = LogLineItem(sText: sLine)
        aAllLogsBuffer.append(zItem)
        if aAllLogsBuffer.count > 500 {
            aAllLogsBuffer.removeFirst()
        }
        iTotalLogLines += 1
        if !bFreezeDisplay {
            aVisibleLogs = aAllLogsBuffer
        }
        if let zData = (sLine + "\n").data(using: .utf8) {
            if FileManager.default.fileExists(atPath: xLogFileUrl.path) {
                if let zHandle = try? FileHandle(forWritingTo: xLogFileUrl) {
                    zHandle.seekToEndOfFile()
                    zHandle.write(zData)
                    try? zHandle.close()
                }
            } else {
                try? zData.write(to: xLogFileUrl, options: .atomic)
            }
        }
    }

    func toggleFreezeDisplay() {
        bFreezeDisplay.toggle()
        if !bFreezeDisplay {
            aVisibleLogs = aAllLogsBuffer
        }
    }

    func clearLogs() {
        try? "".write(to: xLogFileUrl, atomically: true, encoding: .utf8)
        aAllLogsBuffer.removeAll()
        aVisibleLogs.removeAll()
        aUniqueSignalKeys.removeAll()
        dUniqueSignals.removeAll()
        iTotalLogLines = 0
        sStatusMessage = "Logs effacés."
        appendLog("--- NOUVELLE SESSION DE LOGS ---")
    }

    private func buildCompleteReportText() -> String {
        let sSaved = UserDefaults.standard.string(forKey: sSavedTriggerKey) ?? "aucun"
        var aHeaderLines: [String] = [
            "=== RAPPORT DIAGNOSTIC CÉCITEL VISION ===",
            "État : \(sStatusMessage)",
            "Bouton enregistré : \(sSaved)",
            "\(sGattSummary)",
            "--- SIGNAUX UNIQUES DÉTECTÉS ---"
        ]
        for sKey in aUniqueSignalKeys {
            let iCount = dUniqueSignals[sKey] ?? 1
            aHeaderLines.append("\(sKey) -> \(iCount) fois")
        }
        aHeaderLines.append("--- JOURNAL CHRONOLOGIQUE COMPLET ---")
        let sDiskLogs = (try? String(contentsOf: xLogFileUrl, encoding: .utf8)) ?? aAllLogsBuffer.map { $0.sText }.joined(separator: "\n")
        return aHeaderLines.joined(separator: "\n") + "\n" + sDiskLogs
    }

    func copyAllLogsToClipboard() {
        UIPasteboard.general.string = buildCompleteReportText()
        sStatusMessage = "Tous les logs copiés."
        speakText("Tous les logs copiés.")
    }

    func shareLogFile() {
        let sFullText = buildCompleteReportText()
        try? sFullText.write(to: xLogFileUrl, atomically: true, encoding: .utf8)
        let zActivityVC = UIActivityViewController(activityItems: [xLogFileUrl], applicationActivities: nil)
        guard let zWindowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let zRootVC = zWindowScene.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? zWindowScene.windows.first?.rootViewController else {
            copyAllLogsToClipboard()
            return
        }
        var zTopVC = zRootVC
        while let zPresented = zTopVC.presentedViewController {
            zTopVC = zPresented
        }
        if let zPopover = zActivityVC.popoverPresentationController {
            zPopover.sourceView = zTopVC.view
            zPopover.sourceRect = CGRect(x: zTopVC.view.bounds.midX, y: zTopVC.view.bounds.midY, width: 0, height: 0)
            zPopover.permittedArrowDirections = []
        }
        zTopVC.present(zActivityVC, animated: true)
    }

    private func configureAudioSessionForGlasses() {
        let zAudioSession = AVAudioSession.sharedInstance()
        do {
            try zAudioSession.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothA2DP, .duckOthers])
            try zAudioSession.setActive(true)
        } catch {
            appendLog("Erreur audio : \(error.localizedDescription)")
        }
    }

    private func setupHardwareButtonObservers() {
        xVolumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.old, .new]) { [weak self] _, zChange in
            guard let zNew = zChange.newValue, let zOld = zChange.oldValue, zNew != zOld else { return }
            let sDirection = zNew > zOld ? "VOLUME_HAUT" : "VOLUME_BAS"
            Task { @MainActor in
                self?.handleDiscreteSignal(sSource: "HID", sCode: sDirection)
            }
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
            sStatusMessage = "Recherche des lunettes..."
            appendLog("Scan Bluetooth démarré")
            xCentralManager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    func startButtonCalibration() {
        guard bIsConnected, !bIsBusy else { return }
        bLearningButton = true
        sStatusMessage = "Appuyez sur le bouton des lunettes."
        appendLog("Mode enregistrement bouton activé")
        speakText("Appuyez sur le bouton des lunettes.")
    }

    func runCaptureForSiriIntent() async -> String {
        if bIsBusy {
            return "Une analyse est déjà en cours."
        }
        if !bIsConnected {
            startBluetooth()
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !bIsConnected {
                return "Les lunettes ne sont pas connectées."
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
            finishCurrentCycle(with: "Lunettes indisponibles.")
            return
        }
        bLearningButton = false
        bIsBusy = true
        bSpeakDirectlyOnFinish = bSpeakResultDirectly
        xBleImageBuffer.removeAll()
        bReceivingBleImage = true
        sStatusMessage = "Prise de photo..."
        appendLog("Envoi commande photo -> \(zCharacteristic.uuid.uuidString)")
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
                self.appendLog("Timeout : \(self.xBleImageBuffer.count) octets reçus")
                self.finishCurrentCycle(with: "Aucune photo reçue des lunettes.")
            }
        }
    }

    private func handleDiscreteSignal(sSource: String, sCode: String) {
        let sSignature = "\(sSource):\(sCode)"
        let sDisplayKey = "[\(sSource)] \(sCode)"
        if dUniqueSignals[sDisplayKey] == nil {
            aUniqueSignalKeys.append(sDisplayKey)
            dUniqueSignals[sDisplayKey] = 1
        } else {
            dUniqueSignals[sDisplayKey] = (dUniqueSignals[sDisplayKey] ?? 0) + 1
        }
        appendLog("Signal \(sDisplayKey)")
        if bLearningButton {
            UserDefaults.standard.set(sSignature, forKey: sSavedTriggerKey)
            bLearningButton = false
            sStatusMessage = "Bouton enregistré."
            appendLog("Bouton mémorisé -> \(sSignature)")
            speakText("Bouton enregistré.")
            return
        }
        if !bIsBusy, let sSavedSignature = UserDefaults.standard.string(forKey: sSavedTriggerKey), !sSavedSignature.isEmpty, sSignature == sSavedSignature {
            playImmediateTriggerFeedback()
            captureAndAnalyzeViaBle(bSpeakResultDirectly: true, bAlreadyAnnounced: true)
        }
    }

    private func processIncomingBleChunk(_ zChunk: Data, from sCharUuid: String) {
        if !bReceivingBleImage {
            let sHex = zChunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            handleDiscreteSignal(sSource: sCharUuid, sCode: sHex)
            return
        }
        if zChunk.count <= 24 {
            let sHex = zChunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            appendLog("Réponse BLE [\(sCharUuid)] (\(zChunk.count) o) : \(sHex)")
        }
        let zSoiMarker = Data([0xFF, 0xD8])
        let zEoiMarker = Data([0xFF, 0xD9])
        if xBleImageBuffer.isEmpty {
            if let zSoiRange = zChunk.range(of: zSoiMarker) {
                xBleImageBuffer.append(zChunk.subdata(in: zSoiRange.lowerBound..<zChunk.endIndex))
                appendLog("Début JPEG détecté (\(zChunk.count) o)")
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
                sStatusMessage = "Analyse en cours..."
                appendLog("JPEG complet (\(Int(zImage.size.width))x\(Int(zImage.size.height))), envoi serveur...")
                Task {
                    await uploadPhotoAndFinish(zJpegData: zNormalizedJpeg)
                }
            } else {
                finishCurrentCycle(with: "Photo illisible.")
            }
        }
    }

    private func uploadPhotoAndFinish(zJpegData: Data) async {
        guard let zUrl = URL(string: sServerUrl) else {
            finishCurrentCycle(with: "Adresse serveur invalide.")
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
            appendLog("Réponse HTTP \(zHttpResponse.statusCode)")
            if let zJson = try JSONSerialization.jsonObject(with: zResponseData) as? [String: Any],
               zHttpResponse.statusCode == 200,
               let sDescription = zJson["description"] as? String {
                sLastDescription = sDescription
                finishCurrentCycle(with: sDescription)
            } else {
                finishCurrentCycle(with: "Erreur d'analyse serveur.")
            }
        } catch {
            appendLog("Erreur réseau : \(error.localizedDescription)")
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
                sStatusMessage = "Bluetooth désactivé."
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
            appendLog("Lunettes trouvées : \(sName)")
            xCentralManager.stopScan()
            xPeripheral = peripheral
            peripheral.delegate = self
            xCentralManager.connect(peripheral, options: nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            appendLog("Connexion GATT établie")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            bIsConnected = false
            bLearningButton = false
            xPeripheral = nil
            xWriteCharacteristic = nil
            aNotifyCharacteristics.removeAll()
            sGattSummary = "Canaux : déconnecté"
            appendLog("Lunettes déconnectées")
            if bReceivingBleImage {
                finishCurrentCycle(with: "Lunettes déconnectées.")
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
            let sWriteShort = String((xWriteCharacteristic?.uuid.uuidString ?? "AUCUN").prefix(8))
            let sNotifyShorts = aNotifyCharacteristics.map { String($0.uuid.uuidString.prefix(8)) }.joined(separator: ",")
            sGattSummary = "Écriture: \(sWriteShort) | Écoute: \(sNotifyShorts)"
            if xWriteCharacteristic != nil && !aNotifyCharacteristics.isEmpty && !bIsConnected {
                bIsConnected = true
                sStatusMessage = "Lunettes connectées."
                appendLog("Prêt (\(sGattSummary))")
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
