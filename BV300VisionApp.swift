import SwiftUI
import CoreBluetooth
import AVFoundation
import UIKit

// ============================================================================
// CONFIGURATION API CÉCITEL
// ============================================================================
private let sApiUrl: String = "https://www.cecitel.fr/api-cecitel.php"
private let sApiToken: String = "jTghS4mtC7zVQi925d8fvP3WLIZRnpAw"

private let sVisionPrompt: String = """
Tu es l'assistant visuel d'une personne aveugle portant des lunettes connectées. \
Décris la scène en français de manière claire, factuelle, concise et structurée \
(obstacles immédiats, personnes, textes lisibles, environnement général), \
sans astérisques ni mise en forme Markdown pour une lecture vocale fluide.
"""

// ============================================================================
// UTILITAIRE HEXADÉCIMAL
// ============================================================================
private extension Data {
    var hexString: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

// ============================================================================
// GESTIONNAIRE BLE BV300 + RECONSTRUCTION JPEG + API CÉCITEL + SYNTHÈSE VOCALE
// ============================================================================
final class BV300Manager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate, AVSpeechSynthesizerDelegate {
    @Published var sStatus: String = "Initialisation Bluetooth..."
    @Published var sAiDescription: String = ""
    @Published var sLogs: String = ""
    @Published var xLastImage: UIImage?
    @Published var bIsConnected: Bool = false
    @Published var bHasSavedTrigger: Bool = false

    private var xCentral: CBCentralManager!
    private var xPeripheral: CBPeripheral?
    private var xCharNotify: CBCharacteristic?
    private var xCharWrite: CBCharacteristic?

    private let xUuidFE10 = CBUUID(string: "FE10")
    private let xUuidFE11 = CBUUID(string: "FE11")
    private let xUuidFE12 = CBUUID(string: "FE12")

    private let sSavedPeripheralKey = "bv300_peripheral_uuid"
    private let sSavedCmdKey = "bv300_valid_trigger_cmd"

    // Tampons de réassemblage BLE et JPEG
    private var xRxBuffer = Data()
    private var xJpegBuffer = Data()
    private var iChunkCount: Int = 0

    // Gestion simple appui et sondage automatique sur FE11
    private var bPendingSingleClick: Bool = false
    private var xProbeTimer: Timer?
    private var iProbeIndex: Int = 0
    private var xLastProbeCommand: Data?

    // Liste ordonnée des commandes candidates non encore testées (groupes 03, 01, 02)
    private let aCandidateCommands: [(label: String, packet: Data)] = [
        ("03 01 (déclenchement média sans param)", Data([0x4D, 0x59, 0x00, 0x00, 0x03, 0x01])),
        ("03 01 08 01 (déclenchement photo IA)", Data([0x4D, 0x59, 0x02, 0x00, 0x03, 0x01, 0x08, 0x01])),
        ("03 04 08 01 (capture flux 03 04)", Data([0x4D, 0x59, 0x02, 0x00, 0x03, 0x04, 0x08, 0x01])),
        ("01 02 08 03 (action système 03)", Data([0x4D, 0x59, 0x02, 0x00, 0x01, 0x02, 0x08, 0x03])),
        ("01 02 08 04 (action système 04)", Data([0x4D, 0x59, 0x02, 0x00, 0x01, 0x02, 0x08, 0x04])),
        ("01 02 08 06 (action système 06)", Data([0x4D, 0x59, 0x02, 0x00, 0x01, 0x02, 0x08, 0x06])),
        ("02 01 08 01 (assistant IA 02 01)", Data([0x4D, 0x59, 0x02, 0x00, 0x02, 0x01, 0x08, 0x01])),
        ("02 02 08 01 (assistant IA 02 02)", Data([0x4D, 0x59, 0x02, 0x00, 0x02, 0x02, 0x08, 0x01]))
    ]

    private let xSynthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        bHasSavedTrigger = (UserDefaults.standard.data(forKey: sSavedCmdKey) != nil)
        configureAudioSession()
        xSynthesizer.delegate = self
        xCentral = CBCentralManager(delegate: self, queue: nil)
    }

    // ------------------------------------------------------------------------
    // 1. AUDIO BLUETOOTH (ROUTAGE VERS HAUT-PARLEURS DES LUNETTES)
    // ------------------------------------------------------------------------
    private func configureAudioSession() {
        do {
            let xSession = AVAudioSession.sharedInstance()
            try xSession.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
            )
            try xSession.setActive(true)
        } catch {
            log("Erreur session audio : \(error.localizedDescription)")
        }
    }

    func speak(_ sText: String) {
        DispatchQueue.main.async {
            if self.xSynthesizer.isSpeaking {
                self.xSynthesizer.stopSpeaking(at: .immediate)
            }
            let xUtterance = AVSpeechUtterance(string: sText)
            xUtterance.voice = AVSpeechSynthesisVoice(language: "fr-FR")
            xUtterance.rate = 0.52
            self.xSynthesizer.speak(xUtterance)
        }
    }

    private func log(_ sMessage: String) {
        let xFormatter = DateFormatter()
        xFormatter.dateFormat = "HH:mm:ss.SSS"
        let sLine = "[\(xFormatter.string(from: Date()))] \(sMessage)"
        DispatchQueue.main.async {
            self.sLogs = sLine + "\n" + String(self.sLogs.prefix(6000))
        }
    }

    // ------------------------------------------------------------------------
    // 2. CONNEXION COREBLUETOOTH
    // ------------------------------------------------------------------------
    func startScan() {
        guard xCentral.state == .poweredOn else {
            sStatus = "Bluetooth désactivé"
            return
        }
        if let sSavedUuid = UserDefaults.standard.string(forKey: sSavedPeripheralKey),
           let xUuid = UUID(uuidString: sSavedUuid) {
            let aKnown = xCentral.retrievePeripherals(withIdentifiers: [xUuid])
            if let xKnown = aKnown.first {
                sStatus = "Reconnexion à \(xKnown.name ?? "BV300")..."
                log(sStatus)
                xPeripheral = xKnown
                xKnown.delegate = self
                xCentral.connect(xKnown, options: nil)
                return
            }
        }
        sStatus = "Recherche des lunettes BV300..."
        log(sStatus)
        xCentral.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func resetSavedTrigger() {
        UserDefaults.standard.removeObject(forKey: sSavedCmdKey)
        bHasSavedTrigger = false
        xLastProbeCommand = nil
        sStatus = "Commande simple appui réinitialisée"
        log(sStatus)
        speak("Commande simple appui réinitialisée.")
    }

    func triggerManualProbeOrCapture() {
        guard bIsConnected, xCharWrite != nil else {
            speak("Lunettes non connectées.")
            return
        }
        if let xSavedCmd = UserDefaults.standard.data(forKey: sSavedCmdKey) {
            log("Envoi commande mémorisée : \(xSavedCmd.hexString)")
            writeToFE11(xSavedCmd)
        } else {
            startSingleClickProbe()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            startScan()
        } else {
            bIsConnected = false
            sStatus = "Bluetooth indisponible (\(central.state.rawValue))"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let sName = (peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? "").uppercased()
        if sName.contains("BV300") || sName.contains("BV") || sName.contains("GLASS") || sName.contains("SMART") {
            xCentral.stopScan()
            xPeripheral = peripheral
            peripheral.delegate = self
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: sSavedPeripheralKey)
            sStatus = "Connexion à \(peripheral.name ?? "BV300")..."
            log(sStatus)
            xCentral.connect(peripheral, options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        bIsConnected = true
        xRxBuffer.removeAll(keepingCapacity: true)
        xJpegBuffer.removeAll(keepingCapacity: true)
        sStatus = "Connecté à \(peripheral.name ?? "BV300") — découverte services..."
        log(sStatus)
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        bIsConnected = false
        xCharNotify = nil
        xCharWrite = nil
        stopProbeTimer()
        sStatus = "Lunettes déconnectées — reconnexion..."
        log(sStatus)
        xCentral.connect(peripheral, options: nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let aServices = peripheral.services else { return }
        for xService in aServices {
            peripheral.discoverCharacteristics([xUuidFE10, xUuidFE11, xUuidFE12], for: xService)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let aChars = service.characteristics else { return }
        for xChar in aChars {
            if xChar.uuid == xUuidFE10 {
                xCharNotify = xChar
                peripheral.setNotifyValue(true, for: xChar)
                log("Notification activée sur FE10")
            } else if xChar.uuid == xUuidFE11 {
                xCharWrite = xChar
                log("Canal d'écriture prêt sur FE11")
            } else if xChar.uuid == xUuidFE12 && xChar.properties.contains(.notify) {
                peripheral.setNotifyValue(true, for: xChar)
                log("Notification activée sur FE12")
            }
        }
        if xCharNotify != nil && xCharWrite != nil {
            sStatus = "Lunettes BV300 prêtes (appuyez sur le bouton)"
            speak("Lunettes prêtes.")
        }
    }

    private func writeToFE11(_ xPacket: Data) {
        guard let xP = xPeripheral, let xW = xCharWrite else { return }
        let eWriteType: CBCharacteristicWriteType = xW.properties.contains(.write) ? .withResponse : .withoutResponse
        xP.writeValue(xPacket, for: xW, type: eWriteType)
    }

    // ------------------------------------------------------------------------
    // 3. RÉASSEMBLAGE DES TRAMES 4D 59 (GESTION DU DÉCOUPAGE MTU BLE)
    // ------------------------------------------------------------------------
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let xIncoming = characteristic.value, !xIncoming.isEmpty else { return }
        xRxBuffer.append(xIncoming)
        parseRxBuffer()
    }

    private func parseRxBuffer() {
        while xRxBuffer.count >= 6 {
            // Synchronisation sur l'en-tête 4D 59
            if xRxBuffer[0] != 0x4D || xRxBuffer[1] != 0x59 {
                if let xRange = xRxBuffer.firstRange(of: Data([0x4D, 0x59])) {
                    xRxBuffer = Data(xRxBuffer.dropFirst(xRange.lowerBound))
                    if xRxBuffer.count < 6 { break }
                } else {
                    xRxBuffer.removeAll(keepingCapacity: true)
                    break
                }
            }

            // Longueur Protobuf après les 2 octets de commande => taille totale = 6 + payloadLen
            let iPayloadLen = Int(xRxBuffer[2]) | (Int(xRxBuffer[3]) << 8)
            let iTotalFrameLen = 6 + iPayloadLen

            if iTotalFrameLen > 65535 {
                xRxBuffer = Data(xRxBuffer.dropFirst(1))
                continue
            }

            if xRxBuffer.count < iTotalFrameLen {
                // Trame coupée par le MTU BLE : attendre la notification suivante
                break
            }

            let bCmdGroup = xRxBuffer[4]
            let bCmdId = xRxBuffer[5]
            let xPayload = iPayloadLen > 0 ? Data(xRxBuffer[6..<iTotalFrameLen]) : Data()
            xRxBuffer = Data(xRxBuffer.dropFirst(iTotalFrameLen))

            handleFrame(cmdGroup: bCmdGroup, cmdId: bCmdId, payload: xPayload)
        }
    }

    // ------------------------------------------------------------------------
    // 4. ROUTAGE DES COMMANDES PROTOBUF DU PROTOCOLE 4D 59
    // ------------------------------------------------------------------------
    private func handleFrame(cmdGroup bGroup: UInt8, cmdId bId: UInt8, payload xPayload: Data) {
        switch (bGroup, bId) {
        case (0x01, 0x09):
            handleButtonEvent(payload: xPayload)
        case (0x03, 0x02):
            handleJpegChunk(payload: xPayload)
        case (0x03, 0x03):
            handleJpegComplete()
        case (0xFF, 0x00):
            log("NACK (FF 00) reçu : \(xPayload.hexString)")
        default:
            log(String(format: "Trame %02X %02X (%d octets) : %@", bGroup, bId, xPayload.count, xPayload.hexString))
        }
    }

    private func readVarint(from xData: Data, offset iOffset: inout Int) -> UInt64? {
        var uResult: UInt64 = 0
        var uShift: UInt64 = 0
        while iOffset < xData.count {
            let uByte = xData[iOffset]
            iOffset += 1
            uResult |= UInt64(uByte & 0x7F) << uShift
            if (uByte & 0x80) == 0 {
                return uResult
            }
            uShift += 7
            if uShift >= 64 { return nil }
        }
        return nil
    }

    private func handleButtonEvent(payload xPayload: Data) {
        var iOffset = 0
        var iField1: UInt64?
        var iField2: UInt64?

        while iOffset < xPayload.count {
            guard let uTag = readVarint(from: xPayload, offset: &iOffset) else { break }
            let iField = Int(uTag >> 3)
            let iWire = Int(uTag & 0x07)
            if iWire == 0 {
                guard let uVal = readVarint(from: xPayload, offset: &iOffset) else { break }
                if iField == 1 { iField1 = uVal }
                if iField == 2 { iField2 = uVal }
            } else if iWire == 2 {
                guard let uLen = readVarint(from: xPayload, offset: &iOffset) else { break }
                iOffset += Int(uLen)
            } else {
                break
            }
        }

        if iField2 == 1 {
            // Double appui rapide (10 01) : les lunettes poussent spontanément le flux JPEG 03 02
            bPendingSingleClick = false
            sStatus = "Double appui détecté — réception photo en cours..."
            log(sStatus)
            return
        }

        if iField1 == 1 {
            // Simple appui détecté (08 01) : attendre la libération du capteur (08 00)
            bPendingSingleClick = true
            sStatus = "Simple appui détecté — attente fin capture capteur..."
            log(sStatus)
        } else if iField1 == 0 && bPendingSingleClick {
            // Capteur libéré (08 00) après simple appui : déclencher le flux IA sur FE11
            bPendingSingleClick = false
            if let xSavedCmd = UserDefaults.standard.data(forKey: sSavedCmdKey) {
                sStatus = "Simple appui -> envoi commande IA mémorisée..."
                log("\(sStatus) (\(xSavedCmd.hexString))")
                writeToFE11(xSavedCmd)
            } else {
                startSingleClickProbe()
            }
        }
    }

    // ------------------------------------------------------------------------
    // 5. SONDAGE AUTOMATIQUE DE LA COMMANDE SIMPLE APPUI SUR FE11
    // ------------------------------------------------------------------------
    private func startSingleClickProbe() {
        stopProbeTimer()
        iProbeIndex = 0
        sStatus = "Recherche commande photo IA sur FE11..."
        log(sStatus)
        sendNextProbeCommand()
        xProbeTimer = Timer.scheduledTimer(withTimeInterval: 0.85, repeats: true) { [weak self] _ in
            self?.sendNextProbeCommand()
        }
    }

    private func sendNextProbeCommand() {
        guard iProbeIndex < aCandidateCommands.count else {
            stopProbeTimer()
            xLastProbeCommand = nil
            sStatus = "Aucune commande BLE acceptée — utilisez le double appui"
            log(sStatus)
            speak("Commande simple appui non prise en charge par ce micrologiciel. Utilisez le double appui.")
            return
        }
        let xCandidate = aCandidateCommands[iProbeIndex]
        iProbeIndex += 1
        xLastProbeCommand = xCandidate.packet
        log("Test [\(iProbeIndex)/\(aCandidateCommands.count)] \(xCandidate.label) -> \(xCandidate.packet.hexString)")
        writeToFE11(xCandidate.packet)
    }

    private func stopProbeTimer() {
        xProbeTimer?.invalidate()
        xProbeTimer = nil
    }

    // ------------------------------------------------------------------------
    // 6. RECONSTRUCTION DU JPEG (PAQUETS 03 02 -> FIN 03 03)
    // ------------------------------------------------------------------------
    private func handleJpegChunk(payload xPayload: Data) {
        var iOffset = 0
        var iChunkIndex = 0
        var xChunkBytes: Data?

        while iOffset < xPayload.count {
            guard let uTag = readVarint(from: xPayload, offset: &iOffset) else { break }
            let iField = Int(uTag >> 3)
            let iWire = Int(uTag & 0x07)
            if iWire == 0 {
                guard let uVal = readVarint(from: xPayload, offset: &iOffset) else { break }
                if iField == 1 { iChunkIndex = Int(uVal) }
            } else if iWire == 2 {
                guard let uLen = readVarint(from: xPayload, offset: &iOffset) else { break }
                let iLen = Int(uLen)
                guard iOffset + iLen <= xPayload.count else { break }
                if iField == 2 {
                    xChunkBytes = Data(xPayload[iOffset..<(iOffset + iLen)])
                }
                iOffset += iLen
            } else {
                break
            }
        }

        guard let xBytes = xChunkBytes, !xBytes.isEmpty else { return }

        if iChunkIndex == 1 {
            xJpegBuffer.removeAll(keepingCapacity: true)
            iChunkCount = 0
            // Si un sondage simple-clic vient de déclencher ce flux, mémoriser définitivement la commande
            if let xWinningCmd = xLastProbeCommand {
                stopProbeTimer()
                UserDefaults.standard.set(xWinningCmd, forKey: sSavedCmdKey)
                bHasSavedTrigger = true
                xLastProbeCommand = nil
                log("SUCCÈS : commande simple appui mémorisée -> \(xWinningCmd.hexString)")
                speak("Commande simple appui mémorisée.")
            }
        }

        xJpegBuffer.append(xBytes)
        iChunkCount += 1
        sStatus = "Réception photo BLE : paquet \(iChunkCount) (\(xJpegBuffer.count) octets)"
    }

    private func handleJpegComplete() {
        let xFinalData = xJpegBuffer
        xJpegBuffer.removeAll(keepingCapacity: true)

        guard xFinalData.count > 100,
              xFinalData[0] == 0xFF,
              xFinalData[1] == 0xD8,
              let xImage = UIImage(data: xFinalData) else {
            sStatus = "Erreur : JPEG invalide (\(xFinalData.count) octets)"
            log(sStatus)
            speak("Photo incomplète, veuillez recommencer.")
            return
        }

        xLastImage = xImage
        sStatus = "Photo JPEG valide (\(Int(xImage.size.width))x\(Int(xImage.size.height)), \(xFinalData.count) octets)"
        log(sStatus)
        speak("Photo reçue. Analyse en cours.")
        analyzeImage(jpegData: xFinalData)
    }

    // ------------------------------------------------------------------------
    // 7. ANALYSE VISUELLE VIA API-CECITEL.PHP
    // ------------------------------------------------------------------------
    private func analyzeImage(jpegData xJpegData: Data) {
        let sBase64 = xJpegData.base64EncodedString()
        guard let xUrl = URL(string: sApiUrl) else { return }

        var xRequest = URLRequest(url: xUrl)
        xRequest.httpMethod = "POST"
        xRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        xRequest.setValue(sApiToken, forHTTPHeaderField: "X-Cecitel-Token")

        let dBody: [String: Any] = [
            "action": "observer_init",
            "image_base64": sBase64,
            "question": sVisionPrompt
        ]
        xRequest.httpBody = try? JSONSerialization.data(withJSONObject: dBody)

        URLSession.shared.dataTask(with: xRequest) { [weak self] xData, _, xError in
            guard let self = self else { return }
            if let xError = xError {
                DispatchQueue.main.async {
                    self.sStatus = "Erreur réseau IA : \(xError.localizedDescription)"
                    self.speak("Erreur de connexion internet.")
                }
                return
            }
            guard let xData = xData,
                  let dJson = try? JSONSerialization.jsonObject(with: xData) as? [String: Any] else {
                DispatchQueue.main.async {
                    self.sStatus = "Réponse IA illisible"
                    self.speak("Réponse invalide du serveur.")
                }
                return
            }

            let sExtracted = (dJson["reponse"] as? String) ?? (dJson["text"] as? String) ?? ""
            let sClean = sExtracted.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                if sClean.isEmpty {
                    self.sStatus = "Aucune description renvoyée"
                    self.speak("Impossible d'analyser l'image.")
                } else {
                    self.sAiDescription = sClean
                    self.sStatus = "Analyse terminée"
                    self.log("IA : \(sClean)")
                    self.speak(sClean)
                }
            }
        }.resume()
    }
}

// ============================================================================
// INTERFACE ACCESSIBLE HAUT CONTRASTE (NOIR / BLANC / BLEU)
// ============================================================================
struct ContentView: View {
    @StateObject private var xManager = BV300Manager()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Cécitel Vision BV300")
                    .font(.title2.bold())
                    .foregroundColor(.white)

                Text(xManager.sStatus)
                    .font(.body.bold())
                    .foregroundColor(xManager.bIsConnected ? Color(red: 0.35, green: 0.75, blue: 1.0) : .white)
                    .accessibilityLabel("État : \(xManager.sStatus)")

                if let xImage = xManager.xLastImage {
                    Image(uiImage: xImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 200)
                        .border(Color.blue, width: 2)
                        .accessibilityLabel("Dernière photo reçue des lunettes")
                }

                if !xManager.sAiDescription.isEmpty {
                    Text(xManager.sAiDescription)
                        .font(.body)
                        .foregroundColor(.white)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(white: 0.1))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.blue, lineWidth: 2))
                }

                Button(action: { xManager.triggerManualProbeOrCapture() }) {
                    Text(xManager.bHasSavedTrigger ? "Déclencher photo IA (commande mémorisée)" : "Tester déclenchement photo IA (FE11)")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.blue)
                        .cornerRadius(10)
                }

                if xManager.bHasSavedTrigger {
                    Button(action: { xManager.resetSavedTrigger() }) {
                        Text("Réinitialiser la commande simple appui")
                            .font(.subheadline.bold())
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color(white: 0.18))
                            .cornerRadius(10)
                    }
                }

                Button(action: { xManager.startScan() }) {
                    Text("Rechercher / Reconnecter les lunettes")
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color(white: 0.18))
                        .cornerRadius(10)
                }

                Text("Journal BLE")
                    .font(.headline)
                    .foregroundColor(Color(red: 0.35, green: 0.75, blue: 1.0))

                Text(xManager.sLogs.isEmpty ? "En attente d'événements..." : xManager.sLogs)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

@main
struct CecitelVisionApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
