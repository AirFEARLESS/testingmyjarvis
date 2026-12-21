import AVFoundation
import CallKit
import UIKit

/// Gelen aramayı iPhone'un kendi arama ekranında gösterir.
@MainActor
final class CallManager: NSObject {
    static let shared = CallManager()

    private struct Call {
        let uuid = UUID()
        let id: String
        let message: String
        var answered = false
        var outgoing = false
    }

    private let provider: CXProvider
    private let controller = CXCallController()
    private var call: Call?

    private override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = false
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    func ring(id: String, message: String) {
        // Zaten çalan veya süren bir arama varsa yeni olay sohbete düşer.
        guard call == nil else {
            PCLink.shared.report("sessiz", for: id)
            PCLink.shared.missed(message)
            return
        }
        let new = Call(id: id, message: message)
        call = new
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: "Jarvis")
        update.localizedCallerName = "Jarvis"
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        provider.reportNewIncomingCall(with: new.uuid, update: update) { error in
            Task { @MainActor in self.reported(new.uuid, failed: error != nil) }
        }
    }

    private func reported(_ uuid: UUID, failed: Bool) {
        guard let current = call, current.uuid == uuid else { return }
        if failed {
            // Rahatsız Etme gibi durumlarda iOS aramayı göstermez.
            call = nil
            PCLink.shared.report("sessiz", for: current.id)
            PCLink.shared.missed(current.message)
            return
        }
        PCLink.shared.report("caliyor", for: current.id)
        Task {
            try? await Task.sleep(nanoseconds: 40_000_000_000)
            guard let waiting = self.call, waiting.uuid == uuid, !waiting.answered else { return }
            self.provider.reportCall(with: uuid, endedAt: nil, reason: .unanswered)
            self.call = nil
            PCLink.shared.report("cevapsiz", for: waiting.id)
            PCLink.shared.missed(waiting.message)
            KeepAlive.shared.reviveIfNeeded()
        }
    }

    /// Bilgisayardaki Jarvis'i arar.
    func dialPC() {
        guard call == nil else { return }
        let new = Call(id: "", message: "", answered: true, outgoing: true)
        call = new
        let action = CXStartCallAction(call: new.uuid, handle: CXHandle(type: .generic, value: "Bilgisayarım"))
        controller.request(CXTransaction(action: action)) { error in
            guard error != nil else { return }
            Task { @MainActor in
                if self.call?.uuid == new.uuid { self.call = nil }
            }
        }
    }

    func end() {
        guard let call else { return }
        controller.request(CXTransaction(action: CXEndCallAction(call: call.uuid))) { _ in }
    }

    // MARK: CallKit olayları

    private func answered(_ action: CXAnswerCallAction) {
        guard let current = call, current.uuid == action.callUUID else { return action.fail() }
        Assistant.shared.stop()
        AudioSession.callActive = true
        call?.answered = true
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
        action.fulfill()
        PCLink.shared.report("cevaplandi", for: current.id)
    }

    private func started(_ action: CXStartCallAction) {
        guard let current = call, current.uuid == action.callUUID else { return action.fail() }
        Assistant.shared.stop()
        AudioSession.callActive = true
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
        action.fulfill()
        provider.reportOutgoingCall(with: current.uuid, connectedAt: nil)
    }

    private func ended(_ action: CXEndCallAction) {
        if let current = call, !current.answered {
            PCLink.shared.report("reddedildi", for: current.id)
            Assistant.shared.noteMissedAlert(current.message)
        } else {
            Assistant.shared.stop()
        }
        call = nil
        action.fulfill()
        cleanUpSoon()
    }

    /// CallKit bazen ses kapanışını bildirmez; oturumun takılı kalmasını önler.
    private func cleanUpSoon() {
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if call == nil { audioClosed() }
        }
    }

    private func audioClosed() {
        guard AudioSession.callActive else { return KeepAlive.shared.reviveIfNeeded() }
        AudioSession.callActive = false
        AudioSession.deactivate()
        Assistant.shared.refreshWakeWord()
    }

    private func audioOpened() {
        guard let call, call.answered else { return }
        if call.outgoing {
            Assistant.shared.beginPCCall()
        } else {
            Assistant.shared.beginCall(message: call.message)
        }
    }

    private func reset() {
        Assistant.shared.stop()
        call = nil
        audioClosed()
    }
}

// Temsilci ana kuyrukta çağrılır (setDelegate içinde .main verildi).
extension CallManager: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated { reset() }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated { started(action) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated { answered(action) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated { ended(action) }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { audioOpened() }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { audioClosed() }
    }
}
