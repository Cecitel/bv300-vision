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
        VStack(spacing: 20) {
            Text("CÉCITEL VISION")
                .font(.system(size: 30, weight: .heavy))
                .foregroundColor(Color(red: 0.2, green: 0.85, blue: 1.0))
                .accessibilityAddTraits(.isHeader)
            Text(xController.sStatusMessage)
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(.yellow)
                .multilineTextAlignment(.center)
                .padding(18)
                .frame(maxWidth: .infinity)
                .background(Color(white: 0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.yellow, lineWidth: 3)
                )
                .cornerRadius(14)
            if !xController.sLastDescription.isEmpty {
                ScrollView {
                    Text(xController.sLastDescription)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color(red: 0.2, green: 0.85, blue: 1.0), lineWidth: 3)
                )
                .cornerRadius(14)
                Button(action: {
                    xController.speakText(xController.sLastDescription)
                }) {
                    Text("RELIRE")
                        .font(.system(size: 26, weight: .heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity, minHeight: 72)
                        .background(Color(red: 0.2, green: 0.85, blue: 1.0))
                        .cornerRadius(14)
                }
            } else {
                Spacer()
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    @Published var sStatusMessage: String = "Recherche des lunettes..."
    @Published var sLastDescription: String = ""
    private var xCentralManager: CBCentralManager!
    private var xPeripheral: CBPeripheral?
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
    private var xCameraIdleFallbackTask: Task<Void, Never>?
    private var xProbeTask: Task<Void, Never>?
    private var xTimeoutTask: Task<Void, Never>?
    private var xEoiFallbackTask: Task<Void, Never>?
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
            try zAudioSession.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try zAudioSession.setActive(true)
        } catch {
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
            captureAndAnalyzeViaBle(bSpeakResultDirectly: false, bAlreadyAnnounced: true, bFromHardwareButton: false)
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

    private func writeMoYoungPacket(_ zData: Data, to zChar: CBCharacteristic) {
        guard let zPeripheral = xPeripheral else { return }
        let zWriteType: CBCharacteristicWriteType = zChar.properties.contains(.write) ? .withResponse : .withoutResponse
        zPeripheral.writeValue(zData, for: zChar, type: zWriteType)
    }

    private func scheduleCaptureAfterCameraReady() {
        guard bIsConnected, !bIsBusy, !bWaitingCameraIdle, Date() >= dCooldownUntil else { return }
        bWaitingCameraIdle = true
        sStatusMessage = "Enregistrement photo..."
        playImmediateTriggerFeedback()
        xCameraIdleFallbackTask?.cancel()
        xCameraIdleFallbackTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled && self.bWaitingCameraIdle {
                self.bWaitingCameraIdle = false
                self.captureAndAnalyzeViaBle(bSpeakResultDirectly: true, bAlreadyAnnounced: true, bFromHardwareButton: true)
            }
        }
    }

    func captureAndAnalyzeViaBle(bSpeakResultDirectly: Bool, bAlreadyAnnounced: Bool = false, bFromHardwareButton: Bool = false) {
        guard bIsConnected, !bIsBusy else { return }
        guard let zTargetChar = xPrimaryWriteCharacteristic else {
            finishCurrentCycle(with: "Lunettes non prêtes.")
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
            playImmediateTriggerFeedback()
        }
        let zPullOnlyCmd = buildMoYoungPacket(service: 0x02, cmd: 0x01, payload: [0x08, 0x02])
        let zCaptureAndPullCmd = buildMoYoungPacket(service: 0x02, cmd: 0x01, payload: [0x08, 0x01])
        xProbeTask?.cancel()
        xProbeTask = Task {
            if bFromHardwareButton {
                // La photo a déjà été prise par le bouton droit : on demande d'abord uniquement le transfert (08 02)
                self.writeMoYoungPacket(zPullOnlyCmd, to: zTargetChar)
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
            if !Task.isCancelled && self.bReceivingBleImage && self.xBleImageBuffer.isEmpty && self.iReceivedImageChunks == 0 {
                self.writeMoYoungPacket(zCaptureAndPullCmd, to: zTargetChar)
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            if !Task.isCancelled && self.bReceivingBleImage && self.xBleImageBuffer.isEmpty && self.iReceivedImageChunks == 0 {
                self.writeMoYoungPacket(zPullOnlyCmd, to: zTargetChar)
            }
        }
        xTimeoutTask?.cancel()
        xTimeoutTask = Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            if !Task.isCancelled && self.bReceivingBleImage {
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
        guard sCharUuid == "FE10" else { return }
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
            handleCompleteMoYoungFrame(zFrame)
        }
    }

    private func handleCompleteMoYoungFrame(_ zFrame: Data) {
        let iBase = zFrame.startIndex
        let bService = zFrame[iBase + 4]
        let bCmd = zFrame[iBase + 5]
        let zPayload = zFrame.subdata(in: (iBase + 6)..<zFrame.endIndex)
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
                }
                iReceivedImageChunks += 1
                xBleImageBuffer.append(zParsed.zJpegSlice)
                if xBleImageBuffer.count > 1024 && xBleImageBuffer.suffix(2) == Data([0xFF, 0xD9]) {
                    xEoiFallbackTask?.cancel()
                    xEoiFallbackTask = Task {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        if !Task.isCancelled && self.bReceivingBleImage && !self.xBleImageBuffer.isEmpty {
                            self.finalizeReceivedBleJpeg()
                        }
                    }
                }
            }
            return
        }
        if bService == 0x03 && bCmd == 0x03 {
            finalizeReceivedBleJpeg()
            return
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
                Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    if !self.bIsBusy {
                        self.captureAndAnalyzeViaBle(bSpeakResultDirectly: true, bAlreadyAnnounced: true, bFromHardwareButton: true)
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
            finishCurrentCycle(with: "Format photo invalide.")
            return
        }
        let zCompleteJpeg = zRawBuffer.subdata(in: zSoiRange.lowerBound..<zEoiRange.upperBound)
        if let zImage = UIImage(data: zCompleteJpeg), let zNormalizedJpeg = zImage.jpegData(compressionQuality: 0.85) {
            sStatusMessage = "Analyse en cours..."
            Task {
                await uploadPhotoAndFinish(zJpegData: zNormalizedJpeg)
            }
        } else {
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
            if let zJson = try JSONSerialization.jsonObject(with: zResponseData) as? [String: Any],
               zHttpResponse.statusCode == 200,
               let sDescription = zJson["description"] as? String {
                sLastDescription = sDescription
                finishCurrentCycle(with: sDescription)
            } else {
                finishCurrentCycle(with: "Erreur d'analyse serveur.")
            }
        } catch {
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
        dCooldownUntil = Date().addingTimeInterval(1.5)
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
            bWaitingCameraIdle = false
            xBleFrameBuffer.removeAll()
            xPeripheral = nil
            xPrimaryWriteCharacteristic = nil
            aNotifyCharacteristics.removeAll()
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
            if xPrimaryWriteCharacteristic != nil && !aNotifyCharacteristics.isEmpty && !bIsConnected {
                bIsConnected = true
                sStatusMessage = "Lunettes connectées. Appuyez une fois sur le bouton droit."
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
