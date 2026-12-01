import SwiftUI
import CoreBluetooth
import AVFoundation
import UIKit
import AppIntents
import NetworkExtension
import Darwin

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
    static var description = IntentDescription("Prend une photo rapide via Bluetooth sur les lunettes Blackview BV300 et lit la description vocale.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let sResult = await BV300VisionController.xShared.runCaptureForSiriIntent()
        return .result(dialog: IntentDialog(stringLiteral: sResult))
    }
}

struct LireDocumentHdIntent: AppIntent {
    static var title: LocalizedStringResource = "Lire un document"
    static var description = IntentDescription("Récupère la photo haute résolution 3280 par 2464 via le Wi-Fi des lunettes Blackview BV300 pour une lecture précise des textes.")
    static var openAppWhenRun: Bool = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let sResult = await BV300VisionController.xShared.runHdWifiOcrForSiriIntent()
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
        AppShortcut(
            intent: LireDocumentHdIntent(),
            phrases: [
                "Lire un document avec \(.applicationName)",
                "Mode lecture avec \(.applicationName)",
                "OCR haute résolution avec \(.applicationName)"
            ],
            shortTitle: "Lire un document HD",
            systemImageName: "doc.text.viewfinder"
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
                Button(action: {
                    Task {
                        await xController.fetchLatestHdPhotoViaWifi(bSpeakResultDirectly: true)
                    }
                }) {
                    Text("LIRE DOCUMENT HD (WI-FI)")
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity, minHeight: 66)
                        .background(Color(red: 0.2, green: 1.0, blue: 0.4))
                        .cornerRadius(12)
                }
                .disabled(xController.bIsBusy || !xController.bIsConnected)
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
                            .frame(maxWidth: .infinity, minHeight: 62)
                            .background(Color(red: 0.2, green: 0.85, blue: 1.0))
                            .cornerRadius(12)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(xController.sGattSummary)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundColor(Color(red: 0.2, green: 1.0, blue: 0.4))
                    Text("Bouton droit : analyse rapide | Siri : « Lire un document »")
                        .font(.system(size: 16, weight: .heavy))
                        .foregroundColor(.yellow)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color(red: 0.2, green: 1.0, blue: 0.4), lineWidth: 2)
                )
                .cornerRadius(12)
                HStack(spacing: 10) {
                    Button(action: {
                        xController.toggleFreezeDisplay()
                    }) {
                        Text(xController.bFreezeDisplay ? "REPRENDRE" : "FIGER ÉCRAN")
                            .font(.system(size: 18, weight: .heavy))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(xController.bFreezeDisplay ? Color(red: 0.2, green: 1.0, blue: 0.4) : Color(red: 0.2, green: 0.85, blue: 1.0))
                            .cornerRadius(12)
                    }
                    Button(action: {
                        xController.clearLogs()
                    }) {
                        Text("EFFACER LOGS")
                            .font(.system(size: 18, weight: .heavy))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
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
                VStack(alignment: .leading, spacing: 6) {
                    Text(xController.bFreezeDisplay ? "LOGS (ÉCRAN FIGÉ)" : "LOGS EN DIRECT")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundColor(.orange)
                    ForEach(xController.aVisibleLogs) { zItem in
                        Text(zItem.sText)
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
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
    @Published var sLastDescription: String = ""
    @Published var aVisibleLogs: [LogLineItem] = []
    private var aAllLogsBuffer: [LogLineItem] = []
    private let xLogFileUrl: URL
    private let xTimeFormatter: DateFormatter
    private var xCentralManager: CBCentralManager!
    private var xPeripheral: CBPeripheral?
    private var sConnectedPeripheralName: String = ""
    private var aWriteCharacteristics: [CBCharacteristic] = []
    private var xPrimaryWriteCharacteristic: CBCharacteristic?
    private var aNotifyCharacteristics: [CBCharacteristic] = []
    private let xSpeechSynthesizer: AVSpeechSynthesizer = AVSpeechSynthesizer()
    private var xBleFrameBuffer: Data = Data()
    private var xBleImageBuffer: Data = Data()
    private var iReceivedImageChunks: Int = 0
    private var bReceivingBleImage: Bool = false
    private var bWaitingCameraIdle: Bool = false
    private var bSpeakDirectlyOnFinish: Bool = true
    private var dCooldownUntil: Date = Date.distantPast
    private var dLastHardwarePhotoDate: Date = Date.distantPast
    private var sDetectedWifiSsid: String = ""
    private var sDetectedWifiPassword: String = ""
    private var xCameraIdleFallbackTask: Task<Void, Never>?
    private var xProbeTask: Task<Void, Never>?
    private var xTimeoutTask: Task<Void, Never>?
    private var xEoiFallbackTask: Task<Void, Never>?
    private var xIntentContinuation: CheckedContinuation<String, Never>?

    override init() {
        let zDocs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        xLogFileUrl = zDocs.appendingPathComponent("bv300_logs_v13.txt")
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

    func runHdWifiOcrForSiriIntent() async -> String {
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
            Task {
                await fetchLatestHdPhotoViaWifi(bSpeakResultDirectly: false)
            }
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
        appendLog("Envoi [\(String(zChar.uuid.uuidString.prefix(8)))] (\(sLabel)) : \(sHex)")
        let zWriteType: CBCharacteristicWriteType = zChar.properties.contains(.write) ? .withResponse : .withoutResponse
        zPeripheral.writeValue(zData, for: zChar, type: zWriteType)
    }

    private func scheduleCaptureAfterCameraReady() {
        guard bIsConnected, !bIsBusy, !bWaitingCameraIdle, Date() >= dCooldownUntil else { return }
        bWaitingCameraIdle = true
        dLastHardwarePhotoDate = Date()
        sStatusMessage = "Capture en cours..."
        appendLog("Simple appui bouton droit détecté -> attente fin capteur (08 00)...")
        speakText("Analyse.")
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
        xCameraIdleFallbackTask?.cancel()
        xEoiFallbackTask?.cancel()
        bIsBusy = true
        bSpeakDirectlyOnFinish = bSpeakResultDirectly
        xBleImageBuffer.removeAll()
        iReceivedImageChunks = 0
        bReceivingBleImage = true
        sStatusMessage = "Récupération de la photo..."
        if bSpeakResultDirectly && !bAlreadyAnnounced {
            speakText("Analyse.")
        }
        let zInitCmd = buildMoYoungPacket(service: 0x02, cmd: 0x00, payload: [0x08, 0x01])
        let zCapCmd = buildMoYoungPacket(service: 0x02, cmd: 0x01, payload: [0x08, 0x02])
        xProbeTask?.cancel()
        xProbeTask = Task {
            self.writeMoYoungPacket(zInitCmd, to: zTargetChar, label: "MY_02_00_V1")
            try? await Task.sleep(nanoseconds: 450_000_000)
            if !Task.isCancelled && self.bReceivingBleImage && self.xBleImageBuffer.isEmpty {
                self.writeMoYoungPacket(zCapCmd, to: zTargetChar, label: "MY_02_01_V2")
            }
        }
        xTimeoutTask?.cancel()
        xTimeoutTask = Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            if !Task.isCancelled && self.bReceivingBleImage {
                self.appendLog("Timeout : \(self.iReceivedImageChunks) paquets / \(self.xBleImageBuffer.count) octets reçus")
                self.finishCurrentCycle(with: "Aucune photo reçue des lunettes.")
            }
        }
    }

    func fetchLatestHdPhotoViaWifi(bSpeakResultDirectly: Bool) async {
        guard bIsConnected, !bIsBusy else { return }
        guard let zTargetChar = xPrimaryWriteCharacteristic else {
            finishCurrentCycle(with: "Lunettes non connectées.")
            return
        }
        bWaitingCameraIdle = false
        xCameraIdleFallbackTask?.cancel()
        xProbeTask?.cancel()
        xTimeoutTask?.cancel()
        xEoiFallbackTask?.cancel()
        bIsBusy = true
        bReceivingBleImage = false
        bSpeakDirectlyOnFinish = bSpeakResultDirectly
        sStatusMessage = "Capture HD et activation Wi-Fi..."
        appendLog("--- DÉMARRAGE MODE OCR HAUTE RÉSOLUTION WI-FI ---")
        if bSpeakResultDirectly {
            speakText("Capture haute résolution et activation du Wi-Fi.")
        }
        if Date().timeIntervalSince(dLastHardwarePhotoDate) > 15.0 {
            appendLog("Prise préalable d'une photo HD matérielle...")
            writeMoYoungPacket(buildMoYoungPacket(service: 0x02, cmd: 0x00, payload: [0x08, 0x00]), to: zTargetChar, label: "HD_SHUTTER")
            try? await Task.sleep(nanoseconds: 2_600_000_000)
        }
        let aWifiTriggerPackets: [(String, Data)] = [
            ("WIFI_02_04", buildMoYoungPacket(service: 0x02, cmd: 0x04, payload: [0x08, 0x01])),
            ("WIFI_02_03_F2_1", buildMoYoungPacket(service: 0x02, cmd: 0x03, payload: [0x08, 0x01, 0x10, 0x01])),
            ("WIFI_02_03_F2_STR", buildMoYoungPacket(service: 0x02, cmd: 0x03, payload: [0x08, 0x01, 0x12, 0x00])),
            ("WIFI_01_07", buildMoYoungPacket(service: 0x01, cmd: 0x07, payload: [0x08, 0x01]))
        ]
        for zPkt in aWifiTriggerPackets {
            writeMoYoungPacket(zPkt.1, to: zTargetChar, label: zPkt.0)
            try? await Task.sleep(nanoseconds: 550_000_000)
        }
        await triggerLocalNetworkAuthorizationPrompt()
        let sInitialGateway = detectWifiGatewayIp() ?? ""
        appendLog("Passerelle Wi-Fi en0 initiale : \(sInitialGateway.isEmpty ? "aucune" : sInitialGateway)")
        var sJoinedViaHotspotApi: String? = nil
        let aCandidateSsids = buildCandidateWifiSsids()
        if let sPrimarySsid = aCandidateSsids.first {
            let bJoined = await applyHotspotConfiguration(ssid: sPrimarySsid, passphrase: sDetectedWifiPassword.isEmpty ? "12345678" : sDetectedWifiPassword)
            if bJoined {
                sJoinedViaHotspotApi = sPrimarySsid
                appendLog("Connexion Wi-Fi automatique réussie : \(sPrimarySsid)")
            }
        }
        defer {
            if let sSsidToRemove = sJoinedViaHotspotApi {
                NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: sSsidToRemove)
                appendLog("Configuration Wi-Fi \(sSsidToRemove) libérée (retour Internet)")
            }
        }
        var zHdJpegData: Data? = nil
        if sJoinedViaHotspotApi != nil {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            zHdJpegData = await downloadLatestJpegFromGlassesHttp()
        } else {
            sStatusMessage = "Connectez l'iPhone au Wi-Fi \(aCandidateSsids.first ?? "BV300") dans Réglages (35 s)..."
            appendLog("En attente connexion Wi-Fi manuelle ou Raccourci vers \(aCandidateSsids.joined(separator: " / "))...")
            if bSpeakResultDirectly {
                speakText("Wi-Fi des lunettes activé. Connectez l'iPhone au réseau \(aCandidateSsids.first ?? "des lunettes") dans Réglages.")
            }
            for iTick in 1...18 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let sCurrentGateway = detectWifiGatewayIp() ?? ""
                if !sCurrentGateway.isEmpty && (sCurrentGateway != sInitialGateway || iTick == 1 || iTick % 3 == 0) {
                    appendLog("Test HTTP sur passerelle en0 : \(sCurrentGateway.isEmpty ? "192.168.43.1" : sCurrentGateway)")
                    if let zFoundData = await downloadLatestJpegFromGlassesHttp() {
                        zHdJpegData = zFoundData
                        break
                    }
                }
            }
        }
        guard let zFinalHdJpeg = zHdJpegData else {
            finishCurrentCycle(with: "Aucune photo haute résolution récupérée via le Wi-Fi des lunettes.")
            return
        }
        if let sSsidToRemove = sJoinedViaHotspotApi {
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: sSsidToRemove)
            sJoinedViaHotspotApi = nil
            appendLog("Attente bascule vers réseau Internet (4G/Wi-Fi)...")
            try? await Task.sleep(nanoseconds: 2_500_000_000)
        }
        if let zImage = UIImage(data: zFinalHdJpeg) {
            let iW = Int(zImage.size.width * zImage.scale)
            let iH = Int(zImage.size.height * zImage.scale)
            sStatusMessage = "Analyse HD \(iW)×\(iH)..."
            appendLog("Photo HD prête : \(iW)x\(iH) px (\(zFinalHdJpeg.count) octets)")
            if bSpeakResultDirectly {
                speakText("Photo haute résolution reçue, lecture du texte en cours.")
            }
        }
        await uploadPhotoAndFinish(zJpegData: zFinalHdJpeg, bIsOcrMode: true)
    }

    private func triggerLocalNetworkAuthorizationPrompt() async {
        guard let zProbeUrl = URL(string: "http://192.168.43.1/") else { return }
        let zConfig = URLSessionConfiguration.ephemeral
        zConfig.timeoutIntervalForRequest = 1.5
        zConfig.timeoutIntervalForResource = 1.5
        let zSession = URLSession(configuration: zConfig)
        appendLog("Sonde réseau local http://192.168.43.1/ (déclenchement autorisation iOS)...")
        _ = try? await zSession.data(from: zProbeUrl)
    }

    private func buildCandidateWifiSsids() -> [String] {
        var aList: [String] = []
        if !sDetectedWifiSsid.isEmpty {
            aList.append(sDetectedWifiSsid)
        }
        let sCleanName = sConnectedPeripheralName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sCleanName.isEmpty && !aList.contains(sCleanName) {
            aList.append(sCleanName)
        }
        for sFallback in ["BV300", "HeyCyan", "Glass_AP", "AI_Glass"] {
            if !aList.contains(sFallback) {
                aList.append(sFallback)
            }
        }
        return aList
    }

    private func applyHotspotConfiguration(ssid sSsid: String, passphrase sPassphrase: String) async -> Bool {
        let zConfig: NEHotspotConfiguration
        if sPassphrase.isEmpty {
            zConfig = NEHotspotConfiguration(ssid: sSsid)
        } else {
            zConfig = NEHotspotConfiguration(ssid: sSsid, passphrase: sPassphrase, isWEP: false)
        }
        zConfig.joinOnce = true
        return await withCheckedContinuation { zContinuation in
            NEHotspotConfigurationManager.shared.apply(zConfig) { zError in
                if let zErr = zError {
                    let iCode = (zErr as NSError).code
                    if iCode == NEHotspotConfigurationError.alreadyAssociated.rawValue {
                        zContinuation.resume(returning: true)
                    } else {
                        self.appendLog("Hotspot \(sSsid) non autorisé (code \(iCode)) : bascule manuelle active")
                        zContinuation.resume(returning: false)
                    }
                } else {
                    zContinuation.resume(returning: true)
                }
            }
        }
    }

    private func detectWifiGatewayIp() -> String? {
        var pIfAddrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pIfAddrs) == 0, let pFirst = pIfAddrs else { return nil }
        defer { freeifaddrs(pIfAddrs) }
        var pCurrent: UnsafeMutablePointer<ifaddrs>? = pFirst
        while let pAddr = pCurrent {
            let zInterface = pAddr.pointee
            if let pSockAddr = zInterface.ifa_addr, pSockAddr.pointee.sa_family == UInt8(AF_INET) {
                let sIfName = String(cString: zInterface.ifa_name)
                if sIfName == "en0" {
                    var aHostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(pSockAddr, socklen_t(pSockAddr.pointee.sa_len), &aHostBuffer, socklen_t(aHostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let sIp = String(cString: aHostBuffer)
                        let aOctets = sIp.components(separatedBy: ".")
                        if aOctets.count == 4 {
                            return "\(aOctets[0]).\(aOctets[1]).\(aOctets[2]).1"
                        }
                    }
                }
            }
            pCurrent = zInterface.ifa_next
        }
        return nil
    }

    private func downloadLatestJpegFromGlassesHttp() async -> Data? {
        var aBaseHosts: [String] = []
        if let sGateway = detectWifiGatewayIp() {
            appendLog("Passerelle Wi-Fi en0 active : http://\(sGateway)")
            aBaseHosts.append("http://\(sGateway)")
        }
        for sDefaultHost in ["http://192.168.43.1", "http://192.168.42.1", "http://192.168.1.1", "http://192.168.0.1"] {
            if !aBaseHosts.contains(sDefaultHost) {
                aBaseHosts.append(sDefaultHost)
            }
        }
        let aPaths = ["/", "/files/", "/DCIM/", "/DCIM/100MEDIA/", "/DCIM/PHOTO/", "/photo/", "/media/", "/api/files"]
        let zConfig = URLSessionConfiguration.ephemeral
        zConfig.timeoutIntervalForRequest = 3.0
        zConfig.timeoutIntervalForResource = 10.0
        let zSession = URLSession(configuration: zConfig)
        for sHost in aBaseHosts {
            for sPath in aPaths {
                guard let zDirUrl = URL(string: sHost + sPath) else { continue }
                guard let (zData, zResp) = try? await zSession.data(from: zDirUrl),
                      let zHttp = zResp as? HTTPURLResponse,
                      zHttp.statusCode == 200 else { continue }
                let sBody = String(data: zData, encoding: .utf8) ?? ""
                let sPreview = sBody.replacingOccurrences(of: "\n", with: " ").prefix(160)
                appendLog("Serveur HTTP trouvé : \(zDirUrl.absoluteString) (\(zData.count) o) -> \(sPreview)")
                let aJpgLinks = extractJpgUrls(from: sBody, baseUrl: zDirUrl)
                if let zLatestUrl = aJpgLinks.last {
                    appendLog("Téléchargement JPEG HD : \(zLatestUrl.absoluteString)")
                    if let (zImgData, zImgResp) = try? await zSession.data(from: zLatestUrl),
                       let zImgHttp = zImgResp as? HTTPURLResponse,
                       zImgHttp.statusCode == 200,
                       zImgData.count > 10_000 {
                        return zImgData
                    }
                }
            }
        }
        return nil
    }

    private func extractJpgUrls(from sContent: String, baseUrl zBaseUrl: URL) -> [URL] {
        var aFound: [URL] = []
        let sPattern = #"([A-Za-z0-9_./-]+\.(?:jpg|jpeg|JPG|JPEG))"#
        guard let zRegex = try? NSRegularExpression(pattern: sPattern) else { return [] }
        let zRange = NSRange(sContent.startIndex..<sContent.endIndex, in: sContent)
        let aMatches = zRegex.matches(in: sContent, range: zRange)
        for zMatch in aMatches {
            if let rGroup = Range(zMatch.range(at: 1), in: sContent) {
                let sRel = String(sContent[rGroup])
                if let zResolved = URL(string: sRel, relativeTo: zBaseUrl)?.absoluteURL {
                    if !aFound.contains(zResolved) {
                        aFound.append(zResolved)
                    }
                }
            }
        }
        return aFound.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func extractAsciiTokens(from zData: Data) -> [String] {
        var aTokens: [String] = []
        var aCurrent: [UInt8] = []
        for bByte in zData {
            if bByte >= 33 && bByte <= 126 {
                aCurrent.append(bByte)
            } else {
                if aCurrent.count >= 4, let sStr = String(bytes: aCurrent, encoding: .ascii) {
                    aTokens.append(sStr)
                }
                aCurrent.removeAll()
            }
        }
        if aCurrent.count >= 4, let sStr = String(bytes: aCurrent, encoding: .ascii) {
            aTokens.append(sStr)
        }
        return aTokens
    }

    private func readProtobufVarint(from zData: Data, at iOffset: inout Int) -> UInt64? {
        var iResult: UInt64 = 0
        var iShift: UInt64 = 0
        while iOffset < zData.count {
            let bByte = zData[zData.startIndex + iOffset]
            iOffset += 1
            iResult |= UInt64(bByte & 0x7F) << iShift
            if (bByte & 0x80) == 0 {
                return iResult
            }
            iShift += 7
            if iShift >= 64 {
                return nil
            }
        }
        return nil
    }

    private func parseService03ImageChunk(from zPayload: Data) -> (iChunkIndex: Int, zJpegSlice: Data)? {
        var iOffset = 0
        var iChunkIndex = 0
        var zExtractedSlice: Data?
        while iOffset < zPayload.count {
            guard let iTag = readProtobufVarint(from: zPayload, at: &iOffset) else { break }
            let iFieldNumber = Int(iTag >> 3)
            let iWireType = Int(iTag & 0x07)
            if iWireType == 0 {
                guard let iVal = readProtobufVarint(from: zPayload, at: &iOffset) else { break }
                if iFieldNumber == 1 {
                    iChunkIndex = Int(iVal)
                }
            } else if iWireType == 2 {
                guard let iLen = readProtobufVarint(from: zPayload, at: &iOffset) else { break }
                let iByteLen = Int(iLen)
                guard iOffset + iByteLen <= zPayload.count else { break }
                if iFieldNumber == 2 {
                    let iStart = zPayload.startIndex + iOffset
                    zExtractedSlice = zPayload.subdata(in: iStart..<(iStart + iByteLen))
                }
                iOffset += iByteLen
            } else {
                break
            }
        }
        if let zSlice = zExtractedSlice {
            return (iChunkIndex, zSlice)
        }
        return nil
    }

    private func processIncomingBleChunk(_ zChunk: Data, from sCharUuid: String) {
        if sCharUuid == "2A19" {
            return
        }
        if sCharUuid != "FE10" {
            let sHex = zChunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            appendLog("Notification [\(sCharUuid)] : \(sHex)")
            return
        }
        xBleFrameBuffer.append(zChunk)
        while !xBleFrameBuffer.isEmpty {
            if xBleFrameBuffer.count >= 2 && (xBleFrameBuffer[xBleFrameBuffer.startIndex] != 0x4D || xBleFrameBuffer[xBleFrameBuffer.startIndex + 1] != 0x59) {
                let zMagic = Data([0x4D, 0x59])
                if let zRange = xBleFrameBuffer.range(of: zMagic) {
                    xBleFrameBuffer.removeSubrange(xBleFrameBuffer.startIndex..<zRange.lowerBound)
                } else {
                    xBleFrameBuffer.removeAll()
                    break
                }
            }
            guard xBleFrameBuffer.count >= 6 else {
                break
            }
            let iBase = xBleFrameBuffer.startIndex
            let iPayloadLen = Int(xBleFrameBuffer[iBase + 2]) | (Int(xBleFrameBuffer[iBase + 3]) << 8)
            let iTotalFrameLen = 6 + iPayloadLen
            guard xBleFrameBuffer.count >= iTotalFrameLen else {
                break
            }
            let zFrame = xBleFrameBuffer.subdata(in: iBase..<(iBase + iTotalFrameLen))
            xBleFrameBuffer.removeSubrange(iBase..<(iBase + iTotalFrameLen))
            handleCompleteMoYoungFrame(zFrame, from: sCharUuid)
        }
    }

    private func handleCompleteMoYoungFrame(_ zFrame: Data, from sCharUuid: String) {
        let iBase = zFrame.startIndex
        let bService = zFrame[iBase + 4]
        let bCmd = zFrame[iBase + 5]
        let zPayload = zFrame.subdata(in: (iBase + 6)..<zFrame.endIndex)
        let sHex = zFrame.map { String(format: "%02X", $0) }.joined(separator: " ")
        if bService == 0x01 && bCmd == 0x01 {
            return
        }
        if bService == 0x03 && bCmd == 0x02 {
            if !bReceivingBleImage {
                bIsBusy = true
                bReceivingBleImage = true
                bSpeakDirectlyOnFinish = true
                xBleImageBuffer.removeAll()
                iReceivedImageChunks = 0
                sStatusMessage = "Réception de la photo..."
            }
            xProbeTask?.cancel()
            if let zParsed = parseService03ImageChunk(from: zPayload) {
                if zParsed.iChunkIndex == 1 || xBleImageBuffer.isEmpty {
                    xBleImageBuffer.removeAll()
                    iReceivedImageChunks = 0
                    appendLog("Début flux JPEG [03 02] (paquet #\(zParsed.iChunkIndex), \(zParsed.zJpegSlice.count) o)")
                }
                iReceivedImageChunks += 1
                xBleImageBuffer.append(zParsed.zJpegSlice)
                if iReceivedImageChunks % 25 == 0 {
                    appendLog("Flux JPEG : \(iReceivedImageChunks) paquets (\(xBleImageBuffer.count) octets)")
                }
                if xBleImageBuffer.count > 1024 && xBleImageBuffer.suffix(2) == Data([0xFF, 0xD9]) {
                    xEoiFallbackTask?.cancel()
                    xEoiFallbackTask = Task {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        if !Task.isCancelled && self.bReceivingBleImage && !self.xBleImageBuffer.isEmpty {
                            self.appendLog("Fin JPEG détectée (EOI FF D9) après \(self.iReceivedImageChunks) paquets")
                            self.finalizeReceivedBleJpeg()
                        }
                    }
                }
            } else {
                appendLog("Trame [03 02] non décodée (\(zPayload.count) o) : \(sHex.prefix(80))")
            }
            return
        }
        if bService == 0x03 && bCmd == 0x03 {
            appendLog("Fin flux JPEG confirmée [03 03] : \(iReceivedImageChunks) paquets (\(xBleImageBuffer.count) octets)")
            finalizeReceivedBleJpeg()
            return
        }
        if bService != 0xFF && !zPayload.isEmpty {
            let aTokens = extractAsciiTokens(from: zPayload)
            if !aTokens.isEmpty {
                appendLog("Chaînes détectées [\(String(format: "%02X:%02X", bService, bCmd))] : \(aTokens.joined(separator: " | "))")
                if let sFirst = aTokens.first {
                    sDetectedWifiSsid = sFirst
                }
                if aTokens.count >= 2 {
                    sDetectedWifiPassword = aTokens[1]
                }
            }
        }
        if bService == 0xFF && bCmd == 0x00 && zPayload.count > 4 {
            let zMsgData = zPayload.subdata(in: (zPayload.startIndex + 4)..<zPayload.endIndex)
            let sAscii = String(bytes: zMsgData.filter { $0 >= 32 && $0 <= 126 }, encoding: .ascii) ?? ""
            if !sAscii.isEmpty {
                appendLog("Trame [\(sCharUuid)] S:FF C:00 (\(zFrame.count) o) [\(sAscii)] : \(sHex)")
            } else {
                appendLog("Trame [\(sCharUuid)] S:FF C:00 (\(zFrame.count) o) : \(sHex)")
            }
        } else {
            appendLog("Trame [\(sCharUuid)] S:\(String(format: "%02X", bService)) C:\(String(format: "%02X", bCmd)) (\(zFrame.count) o) : \(sHex)")
        }
        if bService == 0x01 && bCmd == 0x09 && zPayload.count >= 2 {
            let bStateTag = zPayload[zPayload.startIndex]
            let bStateVal = zPayload[zPayload.startIndex + 1]
            if bStateTag == 0x08 && bStateVal == 0x01 {
                if !bIsBusy && !bReceivingBleImage {
                    scheduleCaptureAfterCameraReady()
                }
                return
            }
            if bStateTag == 0x08 && bStateVal == 0x00 && bWaitingCameraIdle {
                bWaitingCameraIdle = false
                xCameraIdleFallbackTask?.cancel()
                appendLog("Capteur libre (08 00) -> stabilisation 300 ms puis transfert BLE...")
                Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    if !self.bIsBusy {
                        self.captureAndAnalyzeViaBle(bSpeakResultDirectly: true, bAlreadyAnnounced: true)
                    }
                }
            }
        }
    }

    private func finalizeReceivedBleJpeg() {
        xEoiFallbackTask?.cancel()
        xProbeTask?.cancel()
        xTimeoutTask?.cancel()
        let zRawBuffer = xBleImageBuffer
        let iChunks = iReceivedImageChunks
        bReceivingBleImage = false
        xBleImageBuffer.removeAll()
        iReceivedImageChunks = 0
        guard !zRawBuffer.isEmpty else {
            finishCurrentCycle(with: "Photo vide reçue des lunettes.")
            return
        }
        let zSoiMarker = Data([0xFF, 0xD8])
        let zEoiMarker = Data([0xFF, 0xD9])
        guard let zSoiRange = zRawBuffer.range(of: zSoiMarker),
              let zEoiRange = zRawBuffer.range(of: zEoiMarker, options: .backwards),
              zSoiRange.lowerBound < zEoiRange.upperBound else {
            appendLog("Marqueurs JPEG absents sur \(zRawBuffer.count) octets (\(iChunks) paquets)")
            finishCurrentCycle(with: "Format photo invalide.")
            return
        }
        let zCompleteJpeg = zRawBuffer.subdata(in: zSoiRange.lowerBound..<zEoiRange.upperBound)
        if let zImage = UIImage(data: zCompleteJpeg) {
            let iW = Int(zImage.size.width * zImage.scale)
            let iH = Int(zImage.size.height * zImage.scale)
            sStatusMessage = "Analyse en cours..."
            appendLog("JPEG BLE valide (\(iW)x\(iH), \(zCompleteJpeg.count) o), envoi serveur...")
            Task {
                await uploadPhotoAndFinish(zJpegData: zCompleteJpeg, bIsOcrMode: false)
            }
        } else {
            appendLog("Échec décodage UIImage (\(zCompleteJpeg.count) o)")
            finishCurrentCycle(with: "Photo illisible.")
        }
    }

    private func extractDescriptionFromServerResponse(_ zResponseData: Data) -> String? {
        let sRaw = String(data: zResponseData, encoding: .utf8)
            ?? String(data: zResponseData, encoding: .isoLatin1)
            ?? ""
        let sClean = sRaw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sClean.isEmpty else { return nil }
        var sJsonCandidate = sClean
        if let zFirstBrace = sClean.firstIndex(of: "{"),
           let zLastBrace = sClean.lastIndex(of: "}"),
           zFirstBrace <= zLastBrace {
            sJsonCandidate = String(sClean[zFirstBrace...zLastBrace])
        }
        if let zJsonData = sJsonCandidate.data(using: .utf8),
           let zObj = try? JSONSerialization.jsonObject(with: zJsonData, options: [.fragmentsAllowed]) as? [String: Any] {
            let aCandidateKeys = ["description", "reponse", "response", "texte", "text", "message", "result", "answer"]
            for sKey in aCandidateKeys {
                if let sVal = zObj[sKey] as? String {
                    let sTrimmed = sVal.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sTrimmed.isEmpty {
                        return sTrimmed
                    }
                }
            }
            if let sErr = (zObj["error"] as? String) ?? (zObj["erreur"] as? String) {
                let sTrimmedErr = sErr.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sTrimmedErr.isEmpty {
                    return "Erreur serveur : \(sTrimmedErr)"
                }
            }
        }
        if !sClean.hasPrefix("<") {
            return sClean
        }
        return nil
    }

    private func uploadPhotoAndFinish(zJpegData: Data, bIsOcrMode: Bool, iAttempt: Int = 1) async {
        guard let zUrl = URL(string: sServerUrl) else {
            finishCurrentCycle(with: "Adresse serveur invalide.")
            return
        }
        let sBoundary = "Boundary-\(UUID().uuidString)"
        var zRequest = URLRequest(url: zUrl)
        zRequest.httpMethod = "POST"
        zRequest.timeoutInterval = 30
        zRequest.setValue("Bearer \(sApiToken)", forHTTPHeaderField: "Authorization")
        zRequest.setValue("multipart/form-data; boundary=\(sBoundary)", forHTTPHeaderField: "Content-Type")
        var zBody = Data()
        zBody.append("--\(sBoundary)\r\n".data(using: .utf8)!)
        zBody.append("Content-Disposition: form-data; name=\"mode\"\r\n\r\n".data(using: .utf8)!)
        zBody.append((bIsOcrMode ? "ocr\r\n" : "standard\r\n").data(using: .utf8)!)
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
            let sRawText = String(data: zResponseData, encoding: .utf8) ?? "<binaire \(zResponseData.count) o>"
            let sPreview = sRawText
                .replacingOccurrences(of: "\u{FEFF}", with: "")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            appendLog("Réponse HTTP \(zHttpResponse.statusCode) (essai \(iAttempt), \(zResponseData.count) o) : \(String(sPreview.prefix(160)))")
            if zResponseData.isEmpty && zHttpResponse.statusCode == 200 {
                if iAttempt < 2 {
                    appendLog("Réponse serveur vide (0 o) -> nouvelle tentative envoi photo...")
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    await uploadPhotoAndFinish(zJpegData: zJpegData, bIsOcrMode: bIsOcrMode, iAttempt: iAttempt + 1)
                    return
                }
                finishCurrentCycle(with: "Le serveur n'a renvoyé aucune description.")
                return
            }
            if zHttpResponse.statusCode == 200,
               let sDescription = extractDescriptionFromServerResponse(zResponseData) {
                sLastDescription = sDescription
                finishCurrentCycle(with: sDescription)
            } else {
                finishCurrentCycle(with: "Erreur serveur HTTP \(zHttpResponse.statusCode).")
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
        xEoiFallbackTask?.cancel()
        bWaitingCameraIdle = false
        bReceivingBleImage = false
        bIsBusy = false
        dCooldownUntil = Date().addingTimeInterval(2.0)
        xBleImageBuffer.removeAll()
        iReceivedImageChunks = 0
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
            sConnectedPeripheralName = zRestored.name ?? ""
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
            sConnectedPeripheralName = sName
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
            xBleFrameBuffer.removeAll()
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
                sStatusMessage = "Lunettes connectées. Appuyez une fois sur le bouton droit."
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
