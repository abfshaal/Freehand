import AVFoundation
import FreehandCore
import FreehandMac
import SwiftUI

/// Records the owner's voice, and holds the choice to listen to nobody else.
@MainActor final class VoiceSetup: ObservableObject {
    enum Phase: Equatable { case idle, starting, recording, working, failed(String) }
    static let needed = 20.0 // seconds of speech
    static let text = "Freehand, open my calendar and show me what is planned for tomorrow. Then find the message about the budget and read me the last paragraph. When I write, I like to pause and think before I go on. Scroll down a little, stop there, and copy the third line. The weather has been changing all week, so I will take the early train and work on the way."
    @Published var phase = Phase.idle
    @Published var heard = 0.0 // seconds of speech so far
    @Published var hint: String?
    @Published private(set) var made: Date?
    @Published private(set) var isOn: Bool
    let guardian = VoiceGuard(), sound = SoundLevel()
    /// Ends a conversation under way: one microphone, one use.
    var beforeRecording: (() -> Void)?
    private let listener = Listener()
    private var print: VoicePrint?, kept: [Float] = [], latest: [Float] = [], work: Task<Void, Never>?

    init() {
        print = VoicePrint.load(); made = print?.made; isOn = print != nil && AppSettings.onlyMyVoice()
        apply()
    }
    private func apply() { let p = isOn ? print : nil; Task { [guardian] in await guardian.use(p) } }
    func set(_ on: Bool) { isOn = on && print != nil; AppSettings.setOnlyMyVoice(isOn); apply() }
    func delete() {
        do { try VoicePrint.delete(); print = nil; made = nil; phase = .idle; set(false) } catch { phase = .failed("Could not delete it: \(error.localizedDescription)") }
    }

    var isBusy: Bool { switch phase { case .starting, .recording, .working: true; default: false } }
    func record() {
        guard !isBusy else { return }
        beforeRecording?(); phase = .starting; heard = 0; hint = nil; kept = []; latest = []
        work = Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { phase = .failed("Freehand may not use the microphone. Allow it in System Settings, under Privacy."); return }
            do {
                try await guardian.load()
                try Task.checkCancellation()
                listener.onLevel = { l in DispatchQueue.main.async { self.sound.add(l) } }
                listener.onPartial = { s in DispatchQueue.main.async { self.take(s, over: false) } }
                listener.onPhrase = { s, _ in DispatchQueue.main.async { self.take(s, over: true) } }
                try await listener.start()
                try Task.checkCancellation()
                phase = .recording
                var before = 0.0
                while phase == .recording { // never leave someone reading to a microphone that hears nothing
                    try await Task.sleep(for: .seconds(6))
                    if phase == .recording { hint = heard > before ? nil : "I can’t hear you. Speak up or move closer, and check which microphone is chosen in System Settings, under Sound." }
                    before = heard
                }
            } catch { listener.stop(); if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }
    private func take(_ s: [Float], over: Bool) {
        guard phase == .recording else { return }
        if over { kept += s; latest = [] } else { latest = s }
        hint = nil; heard = Double(kept.count + latest.count) / 16_000
        if heard >= Self.needed { finish(kept + latest) }
    }
    private func finish(_ samples: [Float]) {
        listener.stop(); phase = .working; kept = []; latest = [] // the sound is gone once the numbers are made
        work = Task {
            do {
                let p = try await guardian.learn(samples)
                try Task.checkCancellation()
                guard let p else { phase = .failed("That did not sound like one clear voice. Try again somewhere quieter, with nobody else talking."); return }
                try p.save(); print = p; made = p.made; phase = .idle; set(true)
            } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
        }
    }
    func cancel() {
        guard isBusy else { return }
        work?.cancel(); listener.stop(); kept = []; latest = []; phase = .idle
    }
}

struct VoicePage: View {
    @ObservedObject var v: VoiceSetup

    var body: some View {
        GroupBox {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Only listen to my voice").font(.system(size: 13, weight: .medium))
                    small(v.made == nil ? "Record your voice first." : "What other people say is left out.")
                }
                Spacer(minLength: 0)
                Toggle("Only listen to my voice", isOn: Binding(get: { v.isOn }, set: { v.set($0) })).labelsHidden().toggleStyle(.switch).disabled(v.made == nil || v.isBusy)
            }.padding(.vertical, 8)
        }
        GroupBox {
            if v.isBusy { recording } else {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(v.made.map { "Recorded \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Your voice").font(.system(size: 13, weight: .medium))
                        if case .failed(let why) = v.phase { Text(why).font(.system(size: 11.5)).foregroundStyle(Color.notchAmber).fixedSize(horizontal: false, vertical: true) }
                        else { small(v.made == nil ? "Read a short text aloud, about half a minute." : "Record again if Freehand often misses you, or after changing microphones.") }
                    }
                    Spacer(minLength: 0)
                    if v.made != nil { Button("Delete") { v.delete() } }
                    Button(v.made == nil ? "Record my voice" : "Record again") { v.record() }.buttonStyle(SoftButton(strong: v.made == nil))
                }.padding(.vertical, 8)
            }
        }
        small("Freehand keeps a description of your voice in numbers, not the recording, and it never leaves this Mac.")
        small("This keeps other people’s words out. It is not a lock: a recording of you would pass. If others talk at the same time, stay closer to the microphone than they are. Anyone can say “stop” while Freehand works.")
    }

    private var recording: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(v.phase == .recording ? "Read this aloud" : v.phase == .working ? "Learning your voice…" : "Getting ready…").font(.system(size: 13, weight: .semibold))
                if v.phase == .recording { Level(sound: v.sound) } else { ProgressView().controlSize(.small) }
                Spacer(); Button("Cancel") { v.cancel() }
            }
            Text(VoiceSetup.text).font(.system(size: 15, weight: .medium)).lineSpacing(5).fixedSize(horizontal: false, vertical: true).opacity(v.phase == .recording ? 1 : 0.35)
            if let hint = v.hint, v.phase == .recording { Text(hint).font(.system(size: 11.5)).foregroundStyle(Color.notchAmber).fixedSize(horizontal: false, vertical: true) }
            ProgressView(value: min(1, v.heard / VoiceSetup.needed)).accessibilityLabel("Recorded so far")
        }.padding(.vertical, 10)
    }
    private func small(_ s: String) -> some View { Text(s).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    private struct Level: View {
        @ObservedObject var sound: SoundLevel
        var body: some View {
            HStack(spacing: 3) { ForEach(0..<4, id: \.self) { i in Capsule().fill(Color.notchBlue).frame(width: 3, height: 4 + 12 * sound.recent[i]) } }
                .frame(height: 16).animation(.easeOut(duration: 0.1), value: sound.recent).accessibilityHidden(true)
        }
    }
}
