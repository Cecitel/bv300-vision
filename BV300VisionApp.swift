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
    @Published var sButtonModeLabel: String = "Simple ou double appui (Flux 03 02)"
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
    private var xBleFrameBuffer: Data = Data()
    private var xBleImageBuffer: Data = Data()
    private var iReceivedImageChunks: Int = 0
    private var bReceivingBleImage: Bool = false
    private var bWaitingCameraIdle: Bool = false
    private var bCameraCaptureInProgress: Bool = false
    private var bSpeakDirectlyOnFinish: Bool = true
    private var xCameraIdleFallbackTask: Task<Void, Never>?
    private var xProbeTask: Task<Void, Never>?
    private var xTimeoutTask: Task<Void, Never>?
    private var xEoiFallbackTask: Task<Void, Never>?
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
        appendLog("Envoi [\(String(zChar.uuid.uuidString.prefix(8)))] (\(sLabel)) : \(sHex)")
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
                self.appendLog("Délai capteur écoulé -> lancement déclencheur IA")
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
        xEoiFallbackTask?.cancel()
        bIsBusy = true
        bSpeakDirectlyOnFinish = bSpeakResultDirectly
        xBleImageBuffer.removeAll()
        iReceivedImageChunks = 0
        bReceivingBleImage = true
        sStatusMessage = "Récupération photo..."
        if bSpeakResultDirectly && !bAlreadyAnnounced {
            playImmediateTriggerFeedback()
        }
        // Sonde ciblée des commandes ayant renvoyé erreur 5 (paramètre attendu) :
        // 03 01 (paramètres 08 03..05 et 08 xx 10 yy), 01 06, et commandes caméra 01 02/05/0A/0B et 02 00..02
        let aTriggerSteps: [(String, Data, UInt64)] = [
            ("MY_03_01_V3", buildMoYoungPacket(service: 0x03, cmd: 0x01, payload: [0x08, 0x03]), 700_000_000),
            ("MY_03_01_V4", buildMoYoungPacket(service: 0x03, cmd: 0x01, payload: [0x08, 0x04]), 700_000_000),
            ("MY_03_01_V5", buildMoYoungPacket(service: 0x03, cmd: 0x01, payload: [0x08, 0x05]), 700_000_000),
            ("MY_03_01_1_1", buildMoYoungPacket(service: 0x03, cmd: 0x01, payload: [0x08, 0x01, 0x10, 0x01]), 700_000_000),
            ("MY_03_01_1_2", buildMoYoungPacket(service: 0x03, cmd: 0x01, payload: [0x08, 0x01, 0x10, 0x02]), 700_000_000),
            ("MY_03_01_2_1", buildMoYoungPacket(service: 0x03, cmd: 0x01, payload: [0x08, 0x02, 0x10, 0x01]), 700_000_000),
            ("MY_03_01_F2", buildMoYoungPacket(service: 0x03, cmd: 0x01, payload: [0x10, 0x01]), 700_000_000),
            ("MY_01_06_V0", buildMoYoungPacket(service: 0x01, cmd: 0x06, payload: [0x08, 0x00]), 650_000_000),
            ("MY_01_06_V2", buildMoYoungPacket(service: 0x01, cmd: 0x06, payload: [0x08, 0x02]), 650_000_000),
            ("MY_01_06_1_1", buildMoYoungPacket(service: 0x01, cmd: 0x06, payload: [0x08, 0x01, 0x10, 0x01]), 650_000_000),
            ("MY_01_02_V1", buildMoYoungPacket(service: 0x01, cmd: 0x02, payload: [0x08, 0x01]), 650_000_000),
            ("MY_01_02_V2", buildMoYoungPacket(service: 0x01, cmd: 0x02, payload: [0x08, 0x02]), 650_000_000),
            ("MY_01_05_V1", buildMoYoungPacket(service: 0x01, cmd: 0x05, payload: [0x08, 0x01]), 650_000_000),
            ("MY_01_0A_V1", buildMoYoungPacket(service: 0x01, cmd: 0x0A, payload: [0x08, 0x01]), 650_000_000),
            ("MY_01_0B_V1", buildMoYoungPacket(service: 0x01, cmd: 0x0B, payload: [0x08, 0x01]), 650_000_000),
            ("MY_02_00_V1", buildMoYoungPacket(service: 0x02, cmd: 0x00, payload: [0x08, 0x01]), 650_000_000),
            ("MY_02_01_V1", buildMoYoungPacket(service: 0x02, cmd: 0x01, payload: [0x08, 0x01]), 650_000_000),
            ("MY_02_01_V2", buildMoYoungPacket(service: 0x02, cmd: 0x01, payload: [0x08, 0x02]), 650_000_000),
            ("MY_02_02_V1", buildMoYoungPacket(service: 0x02, cmd: 0x02, payload: [0x08, 0x01]), 650_000_000)
        ]
        xProbeTask?.cancel()
        xProbeTask = Task {
            for zStep in aTriggerSteps {
                while self.bCameraCaptureInProgress && !Task.isCancelled && self.bReceivingBleImage {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                if Task.isCancelled || !self.bReceivingBleImage || !self.xBleImageBuffer.isEmpty || self.iReceivedImageChunks > 0 {
                    break
                }
                self.writeMoYoungPacket(zStep.1, to: zTargetChar, label: zStep.0)
                try? await Task.sleep(nanoseconds: zStep.2)
            }
        }
        xTimeoutTask?.cancel()
        xTimeoutTask = Task {
            try? await Task.sleep(nanoseconds: 18_000_000_000)
            if !Task.isCancelled && self.bReceivingBleImage {
                self.appendLog("Timeout : \(self.iReceivedImageChunks) paquets / \(self.xBleImageBuffer.count) octets reçus")
                self.finishCurrentCycle(with: "Aucune photo reçue des lunettes.")
            }
        }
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
                sStatusMessage = "Réception photo..."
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
            if let zWriteChar = xPrimaryWriteCharacteristic {
                let zAck = buildMoYoungPacket(service: 0x03, cmd: 0x03, payload: [])
                writeMoYoungPacket(zAck, to: zWriteChar, label: "ACK_03_03")
            }
            finalizeReceivedBleJpeg()
            return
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
                if bReceivingBleImage {
                    bCameraCaptureInProgress = true
                    appendLog("Capture capteur en cours (08 01) -> pause boucle")
                } else {
                    scheduleCaptureAfterCameraReady()
                }
                return
            }
            if bStateTag == 0x08 && bStateVal == 0x00 {
                if bCameraCaptureInProgress {
                    bCameraCaptureInProgress = false
                    appendLog("Capture capteur terminée (08 00)")
                } else if bWaitingCameraIdle {
                    bWaitingCameraIdle = false
                    xCameraIdleFallbackTask?.cancel()
                    appendLog("Capteur libre (08 00) -> stabilisation 500 ms puis déclencheur IA...")
                    Task {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if !self.bIsBusy {
                            self.captureAndAnalyzeViaBle(bSpeakResultDirectly: true, bAlreadyAnnounced: true)
                        }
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
        bCameraCaptureInProgress = false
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
        if let zImage = UIImage(data: zCompleteJpeg), let zNormalizedJpeg = zImage.jpegData(compressionQuality: 0.85) {
            sStatusMessage = "Analyse en cours..."
            appendLog("JPEG valide (\(Int(zImage.size.width))x\(Int(zImage.size.height)), \(zCompleteJpeg.count) o), envoi serveur...")
            Task {
                await uploadPhotoAndFinish(zJpegData: zNormalizedJpeg)
            }
        } else {
            appendLog("Échec décodage UIImage (\(zCompleteJpeg.count) o)")
            finishCurrentCycle(with: "Photo illisible.")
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
        xEoiFallbackTask?.cancel()
        bWaitingCameraIdle = false
        bCameraCaptureInProgress = false
        bReceivingBleImage = false
        bIsBusy = false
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
