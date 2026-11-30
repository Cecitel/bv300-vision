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
                    Text(xController.sGattSummary)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundColor(Color(red: 0.2, green: 1.0, blue: 0.4))
                    Text("Bouton droit : \(xController.sButtonModeLabel)")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundColor(.yellow)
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
                    Text(xController.bFreezeDisplay ? "LOGS (ÉCRAN FIGÉ)" : "LOGS EN DIRECT")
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
    private let aDeviceNamePrefixes: [String] = ["BV300", "HeyCyan", "DA_ECHO", "MoYoung", "Glass"]
    @Published var bIsConnected: Bool = false
    @Published var bIsBusy: Bool = false
    @Published var bFreezeDisplay: Bool = false
    @Published var iTotalLogLines: Int = 0
    @Published var sStatusMessage: String = "Recherche des lunettes..."
    @Published var sGattSummary: String = "Canaux : en attente..."
    @Published var sButtonModeLabel: String = "Actif (Service 01 uniquement)"
    @Published var sLastDescription: String = ""
    @Published var aVisibleLogs: [LogLineItem] = []
    private var aAllLogsBuffer: [LogLineItem] = []
    private let xLogFileUrl: URL
    private let xTimeFormatter: DateFormatter
    private var xCentralManager: CBCentralManager!
    private var xPeripheral: CBPeripheral?
    private var aWriteCharacteristics: [CBCharacteristic] = []
    private var xPrimaryWriteCharacteristic: CBCharacteristic?
    private var aNotifyCharacteristics: [CBCharacteristic] = []
    private let xSpeechSynthesizer: AVSpeechSynthesizer = AVSpeechSynthesizer()
    private var xBleImageBuffer: Data = Data()
    private var bReceivingBleImage: Bool = false
    private var bWaitingCameraIdle: Bool = false
    private var bCameraCaptureInProgress: Bool = false
    private var bSpeakDirectlyOnFinish: Bool = true
    private var iResponseLogCount: Int = 0
    private var xCameraIdleFallbackTask: Task<Void, Never>?
    private var xProbeTask: Task<Void, Never>?
    private var xTimeoutTask: Task<Void, Never>?
    private var xIntentContinuation: CheckedContinuation<String, Never>?

    override init() {
        let zDocs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        xLogFileUrl = zDocs.appendingPathComponent("bv300_logs_v7.txt")
        xTimeFormatter = DateFormatter()
        xTimeFormatter.dateFormat = "HH:mm:ss.SSS"
        super.init()
        loadExistingLogFile()
        configureAudioSessionForGlasses()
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
        iTotalLogLines = 0
        sStatusMessage = "Logs effacés."
        appendLog("--- NOUVELLE SESSION DE LOGS ---")
    }

    func copyAllLogsToClipboard() {
        let sHeader = "=== RAPPORT DIAGNOSTIC CÉCITEL VISION ===\nÉtat : \(sStatusMessage)\n\(sGattSummary)\n--- JOURNAL ---\n"
        let sDiskLogs = (try? String(contentsOf: xLogFileUrl, encoding: .utf8)) ?? aAllLogsBuffer.map { $0.sText }.joined(separator: "\n")
        UIPasteboard.general.string = sHeader + sDiskLogs
        sStatusMessage = "Logs copiés."
        speakText("Logs copiés.")
    }

    private func configureAudioSessionForGlasses() {
        let zAudioSession = AVAudioSession.sharedInstance()
        do {
            try zAudioSession.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try zAudioSession.setActive(true)
        } catch {
            appendLog("Erreur audio : \(error.localizedDescription)")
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

    func runCaptureForSiriIntent() async -> String {
        if bIsBusy || bWaitingCameraIdle {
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

    private func buildMoYoungPacket(service bService: UInt8, cmd bCmd: UInt8, payload aPayload: [UInt8] = []) -> Data {
        let iLen = UInt16(aPayload.count)
        var aFrame: [UInt8] = [
            0x4D,
            0x59,
            UInt8(iLen & 0xFF),
            UInt8((iLen >> 8) & 0xFF),
            bService,
            bCmd
        ]
        aFrame.append(contentsOf: aPayload)
        return Data(aFrame)
    }

    private func writeMoYoungPacket(_ zData: Data, to zChar: CBCharacteristic, label sLabel: String) {
        guard let zPeripheral = xPeripheral else { return }
        let sHex = zData.map { String(format: "%02X", $0) }.joined(separator: " ")
        appendLog("Envoi [\(zChar.uuid.uuidString)] (\(sLabel)) : \(sHex)")
        let zWriteType: CBCharacteristicWriteType = zChar.properties.contains(.write) ? .withResponse : .withoutResponse
        zPeripheral.writeValue(zData, for: zChar, type: zWriteType)
    }

    private func scheduleCaptureAfterCameraReady() {
        guard bIsConnected, !bIsBusy, !bWaitingCameraIdle else { return }
        bWaitingCameraIdle = true
        sStatusMessage = "Enregistrement photo..."
        appendLog("Appui bouton droit détecté -> attente fin capture capteur...")
        playImmediateTriggerFeedback()
        xCameraIdleFallbackTask?.cancel()
        xCameraIdleFallbackTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled && self.bWaitingCameraIdle {
                self.bWaitingCameraIdle = false
                self.appendLog("Délai capteur écoulé -> lancement transfert BLE")
                self.captureAndAnalyzeViaBle(bSpeakResultDirectly: true, bAlreadyAnnounced: true)
            }
        }
    }

    func captureAndAnalyzeViaBle(bSpeakResultDirectly: Bool, bAlreadyAnnounced: Bool = false) {
        guard bIsConnected, !bIsBusy else { return }
        guard let zTargetChar = xPrimaryWriteCharacteristic else {
            finishCurrentCycle(with: "Canal écriture FE11 introuvable.")
            return
        }
        bWaitingCameraIdle = false
        bCameraCaptureInProgress = false
        xCameraIdleFallbackTask?.cancel()
        bIsBusy = true
        bSpeakDirectlyOnFinish = bSpeakResultDirectly
        xBleImageBuffer.removeAll()
        iResponseLogCount = 0
        bReceivingBleImage = true
        sStatusMessage = "Récupération photo..."
        if bSpeakResultDirectly && !bAlreadyAnnounced {
            playImmediateTriggerFeedback()
        }
        // Uniquement Service 0x01 (aucun appel au service audio 0x02)
        let aService01Steps: [(String, Data, UInt64)] = [
            ("MY_01_02_AI2", buildMoYoungPacket(service: 0x01, cmd: 0x02, payload: [0x08, 0x02]), 1_400_000_000),
            ("MY_01_02_P1", buildMoYoungPacket(service: 0x01, cmd: 0x02, payload: [0x08, 0x01]), 1_400_000_000),
            ("MY_01_02_P5", buildMoYoungPacket(service: 0x01, cmd: 0x02, payload: [0x08, 0x05]), 1_400_000_000),
            ("MY_01_0A_V2", buildMoYoungPacket(service: 0x01, cmd: 0x0A, payload: [0x08, 0x02]), 1_300_000_000),
            ("MY_01_0B_V1", buildMoYoungPacket(service: 0x01, cmd: 0x0B, payload: [0x08, 0x01]), 1_300_000_000),
            ("MY_01_0C_V1", buildMoYoungPacket(service: 0x01, cmd: 0x0C, payload: [0x08, 0x01]), 1_300_000_000),
            ("MY_01_0D_V1", buildMoYoungPacket(service: 0x01, cmd: 0x0D, payload: [0x08, 0x01]), 1_300_000_000),
            ("MY_01_0E_V1", buildMoYoungPacket(service: 0x01, cmd: 0x0E, payload: [0x08, 0x01]), 1_300_000_000),
            ("MY_01_0F_V1", buildMoYoungPacket(service: 0x01, cmd: 0x0F, payload: [0x08, 0x01]), 1_300_000_000),
            ("MY_01_10_V1", buildMoYoungPacket(service: 0x01, cmd: 0x10, payload: [0x08, 0x01]), 1_300_000_000),
            ("MY_01_11_V1", buildMoYoungPacket(service: 0x01, cmd: 0x11, payload: [0x08, 0x01]), 1_300_000_000),
            ("MY_01_12_V1", buildMoYoungPacket(service: 0x01, cmd: 0x12, payload: [0x08, 0x01]), 1_500_000_000)
        ]
        xProbeTask?.cancel()
        xProbeTask = Task {
            for zStep in aService01Steps {
                while self.bCameraCaptureInProgress && !Task.isCancelled && self.bReceivingBleImage {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                if Task.isCancelled || !self.bReceivingBleImage || !self.xBleImageBuffer.isEmpty {
                    break
                }
                self.writeMoYoungPacket(zStep.1, to: zTargetChar, label: zStep.0)
                try? await Task.sleep(nanoseconds: zStep.2)
            }
        }
        xTimeoutTask?.cancel()
        xTimeoutTask = Task {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            if !Task.isCancelled && self.bReceivingBleImage {
                self.appendLog("Timeout : \(self.xBleImageBuffer.count) octets reçus")
                self.finishCurrentCycle(with: "Aucune photo reçue des lunettes.")
            }
        }
    }

    private func isBatteryTelemetryPacket(sSource: String, sHex: String) -> Bool {
        if sSource == "2A19" {
            return true
        }
        if sSource == "FE10" && sHex.hasPrefix("4D 59 0D 00 01 01") {
            return true
        }
        return false
    }

    private func decodeMoYoungErrorIfPresent(_ zChunk: Data) -> String? {
        guard zChunk.count > 6,
              zChunk[0] == 0x4D,
              zChunk[1] == 0x59,
              zChunk[4] == 0xFF,
              zChunk[5] == 0x00 else {
            return nil
        }
        let aPrintable = zChunk.dropFirst(6).filter { $0 >= 0x20 && $0 <= 0x7E }
        guard !aPrintable.isEmpty else { return nil }
        return String(bytes: aPrintable, encoding: .ascii)
    }

    private func extractJpegPayloadFragment(from zChunk: Data, charUuid sCharUuid: String) -> Data {
        if zChunk.count > 6, zChunk[0] == 0x4D, zChunk[1] == 0x59 {
            let zWithoutHeader = zChunk.dropFirst(6)
            if !xBleImageBuffer.isEmpty || zWithoutHeader.range(of: Data([0xFF, 0xD8])) != nil {
                return Data(zWithoutHeader)
            }
        }
        return zChunk
    }

    private func processIncomingBleChunk(_ zChunk: Data, from sCharUuid: String) {
        let sHex = zChunk.map { String(format: "%02X", $0) }.joined(separator: " ")
        if !bReceivingBleImage {
            if isBatteryTelemetryPacket(sSource: sCharUuid, sHex: sHex) {
                return
            }
            appendLog("Événement [\(sCharUuid)] : \(sHex)")
            if sCharUuid == "FE10" && sHex.hasPrefix("4D 59 1A 00 01 09 08 01") {
                scheduleCaptureAfterCameraReady()
                return
            }
            if bWaitingCameraIdle && sCharUuid == "FE10" && sHex.hasPrefix("4D 59 1A 00 01 09 08 00") {
                bWaitingCameraIdle = false
                xCameraIdleFallbackTask?.cancel()
                appendLog("Capteur libre (08 00) -> stabilisation 600 ms...")
                Task {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    if !self.bIsBusy {
                        self.captureAndAnalyzeViaBle(bSpeakResultDirectly: true, bAlreadyAnnounced: true)
                    }
                }
            }
            return
        }
        if sCharUuid == "FE10" && sHex.hasPrefix("4D 59 1A 00 01 09 08 01") {
            bCameraCaptureInProgress = true
            appendLog("Capture capteur démarrée (08 01) -> pause boucle")
        } else if bCameraCaptureInProgress && sCharUuid == "FE10" && sHex.hasPrefix("4D 59 1A 00 01 09 08 00") {
            bCameraCaptureInProgress = false
            appendLog("Capture capteur terminée (08 00) -> stabilisation 600 ms")
        }
        if let sErrorText = decodeMoYoungErrorIfPresent(zChunk) {
            appendLog("Message [\(sCharUuid)] : \(sErrorText)")
        } else if iResponseLogCount < 60 {
            iResponseLogCount += 1
            let sSample = zChunk.prefix(36).map { String(format: "%02X", $0) }.joined(separator: " ")
            appendLog("Réponse [\(sCharUuid)] (\(zChunk.count) o) : \(sSample)")
        }
        let zPayloadChunk = extractJpegPayloadFragment(from: zChunk, charUuid: sCharUuid)
        let zSoiMarker = Data([0xFF, 0xD8])
        let zEoiMarker = Data([0xFF, 0xD9])
        if xBleImageBuffer.isEmpty {
            if let zSoiRange = zPayloadChunk.range(of: zSoiMarker) {
                xBleImageBuffer.append(zPayloadChunk.subdata(in: zSoiRange.lowerBound..<zPayloadChunk.endIndex))
                appendLog("Début JPEG détecté sur [\(sCharUuid)]")
            }
            return
        } else {
            xBleImageBuffer.append(zPayloadChunk)
        }
        if xBleImageBuffer.count > 1024, let zEoiRange = xBleImageBuffer.range(of: zEoiMarker, options: .backwards) {
            let zCompleteJpeg = xBleImageBuffer.subdata(in: 0..<zEoiRange.upperBound)
            xProbeTask?.cancel()
            xTimeoutTask?.cancel()
            bReceivingBleImage = false
            bCameraCaptureInProgress = false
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
        xCameraIdleFallbackTask?.cancel()
        xProbeTask?.cancel()
        xTimeoutTask?.cancel()
        bWaitingCameraIdle = false
        bCameraCaptureInProgress = false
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
            bWaitingCameraIdle = false
            bCameraCaptureInProgress = false
            xPeripheral = nil
            aWriteCharacteristics.removeAll()
            xPrimaryWriteCharacteristic = nil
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
                if zChar.properties.contains(.write) || zChar.properties.contains(.writeWithoutResponse) {
                    if !aWriteCharacteristics.contains(where: { $0.uuid == zChar.uuid }) {
                        aWriteCharacteristics.append(zChar)
                    }
                    if zChar.uuid == CBUUID(string: "FE11") {
                        xPrimaryWriteCharacteristic = zChar
                    } else if xPrimaryWriteCharacteristic == nil {
                        xPrimaryWriteCharacteristic = zChar
                    }
                }
                if zChar.properties.contains(.notify) || zChar.properties.contains(.indicate) {
                    if !aNotifyCharacteristics.contains(where: { $0.uuid == zChar.uuid }) {
                        aNotifyCharacteristics.append(zChar)
                        peripheral.setNotifyValue(true, for: zChar)
                    }
                }
            }
            let sActiveWrite = String((xPrimaryWriteCharacteristic?.uuid.uuidString ?? "AUCUN").prefix(8))
            let sAllWrites = aWriteCharacteristics.map { String($0.uuid.uuidString.prefix(8)) }.joined(separator: ",")
            let sAllNotifies = aNotifyCharacteristics.map { String($0.uuid.uuidString.prefix(8)) }.joined(separator: ",")
            sGattSummary = "Actif: \(sActiveWrite) | Écr: \(sAllWrites) | Écoute: \(sAllNotifies)"
            if xPrimaryWriteCharacteristic != nil && !aNotifyCharacteristics.isEmpty && !bIsConnected {
                bIsConnected = true
                sStatusMessage = "Lunettes connectées."
                appendLog("Prêt -> \(sGattSummary)")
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
