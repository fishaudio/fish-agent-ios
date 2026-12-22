// `origin`, for a public agent that restricts origins, is experimental and
// only visible with this spelling of the import. An app that does not use it
// writes `import FishAgent`.
@_spi(Experimental) import FishAgent
import SwiftUI

@main
struct FishAgentExampleApp: App {
    var body: some Scene {
        WindowGroup {
            CallScreen()
        }
    }
}

/// One screen: start a call, talk or type, hang up.
///
/// The app never holds the Fish API key. It asks a backend of yours for a
/// session token (see the README) and hands the response to the SDK as it is.
private let launched = Date()

struct CallScreen: View {
    // One Conversation for the screen. It can make any number of calls.
    @StateObject private var conversation = Conversation(
        defaults: SessionOptions(
            // Tools the agent can call in the app. Configure a client tool with
            // the same name on the agent for it to be used.
            clientTools: [
                "get_device_info": { _, _ in
                    await [
                        "model": .string(UIDevice.current.model),
                        "system": .string(UIDevice.current.systemName),
                        "systemVersion": .string(UIDevice.current.systemVersion),
                    ]
                },
            ]
        )
    )
    @State private var draft = ""
    @State private var errorText: String?

    private var isCalling: Bool {
        [.connecting, .connected, .reconnecting].contains(conversation.status)
    }

    private var isLive: Bool {
        [.connected, .reconnecting].contains(conversation.status)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(statusLine).font(.headline)
            if let errorText {
                Text(errorText).font(.footnote).foregroundColor(.red)
            }
            HStack {
                Button(isCalling ? "Hang up" : "Start call") {
                    if isCalling { endCall() } else { startCall() }
                }
                .buttonStyle(.borderedProminent)
                Button(conversation.micMuted ? "Unmute" : "Mute") { setMuted(!conversation.micMuted) }
                    .disabled(!isLive)
                Button("Audio: \(conversation.audioOutput.rawValue)") {
                    let routes: [AudioOutputRoute] = [.auto, .speaker, .earpiece]
                    let next = routes[((routes.firstIndex(of: conversation.audioOutput) ?? -1) + 1) % routes.count]
                    conversation.setAudioOutput(next)
                }
            }
            .buttonStyle(.bordered)
            HStack {
                Text("Agent volume").font(.footnote)
                Slider(
                    value: Binding(get: { Double(conversation.outputVolume) }, set: { conversation.setOutputVolume(Float($0)) }),
                    in: 0...1
                )
            }

            if isLive {
                // The levels change with every audio buffer and are not published:
                // a timeline reads them each time the screen is drawn.
                TimelineView(.animation) { _ in
                    VStack(alignment: .leading, spacing: 4) {
                        LevelBar(label: "You", level: conversation.inputLevel)
                        LevelBar(label: "Agent", level: conversation.outputLevel)
                    }
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(conversation.messages) { message in
                            Text("\(message.role == .user ? "You" : "Agent"): \(message.text)\(message.isFinal ? "" : " …")")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(message.id)
                        }
                    }
                }
                .onChange(of: conversation.messages.last) { last in
                    if let last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }

            HStack {
                TextField("Type a message", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                Button("Send", action: send).disabled(!isLive)
            }
        }
        .padding()
        .task { await watchEvents() }
        .task { await runAutomationScript() }
        .onChange(of: stateLine) { line in log("state \(line)") }
    }

    private var statusLine: String {
        var line = conversation.status.rawValue
        if isLive { line += " · agent \(conversation.mode.rawValue)" }
        if let reason = conversation.endReason { line += " · \(reason.rawValue)" }
        return line
    }

    // MARK: - The call

    private func startCall(microphone: Bool = true) {
        Task {
            errorText = nil
            do {
                let token = try await fetchSessionToken()
                // Asks for the microphone permission if the user has not been asked yet.
                try await conversation.startSession(.sessionToken(token)) { $0.microphone = microphone }
            } catch is CancellationError {
                // Hung up while the call was starting. Nothing to show.
                log("start.cancelled")
            } catch let error as FishAgentError {
                show(error)
            } catch {
                show(error.localizedDescription)
            }
        }
    }

    /// A public agent needs no backend: the SDK creates the session itself from
    /// the agent's ID. Anyone with the ID can do the same, so prefer a backend
    /// for an app with signed-in users. `origin` is only for an agent that
    /// restricts origins.
    private func startPublicCall(agentId: String, serverUrl: URL? = nil, origin: String? = nil) {
        Task {
            errorText = nil
            do {
                try await conversation.startSession(.agentId(agentId)) {
                    $0.serverUrl = serverUrl
                    $0.origin = origin
                }
            } catch is CancellationError {
            } catch let error as FishAgentError {
                show(error)
            } catch {
                show(error.localizedDescription)
            }
        }
    }

    private func endCall() {
        Task {
            do {
                try await conversation.endSession()
                log("hangup.done")
            } catch {
                show(error.localizedDescription)
            }
        }
    }

    /// Hangs up and calls again at once, as a user who taps twice does. The
    /// token is fetched first so nothing sits between the two.
    private func restartCall() async {
        do {
            let token = try await fetchSessionToken()
            try await conversation.endSession()
            try await conversation.startSession(.sessionToken(token))
        } catch is CancellationError {
        } catch let error as FishAgentError {
            show(error)
        } catch {
            show(error.localizedDescription)
        }
    }

    private func setMuted(_ muted: Bool) {
        Task {
            do {
                try await conversation.setMicMuted(muted)
            } catch let error as FishAgentError {
                show(error)
            } catch {
                show(error.localizedDescription)
            }
        }
    }

    private func send() {
        conversation.sendUserMessage(draft)
        draft = ""
    }

    /// Your backend creates the session with your API key and returns the response unchanged.
    private func fetchSessionToken() async throws -> SessionToken {
        let configured = ProcessInfo.processInfo.environment["FISH_AGENT_TOKEN_URL"]
            ?? Bundle.main.object(forInfoDictionaryKey: "FishAgentTokenURL") as? String ?? ""
        guard let url = URL(string: configured) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode) else {
            throw NSError(domain: "FishAgentExample", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The token backend answered \((response as? HTTPURLResponse)?.statusCode ?? 0): \(String(decoding: data, as: UTF8.self))",
            ])
        }
        return try SessionToken(json: data)
    }

    // MARK: - Events

    private func watchEvents() async {
        for await event in conversation.events() {
            // Each kind of event is a type. New kinds arrive in minor releases, so there is always a `default`.
            switch event {
            // A failure that does not end the call. The end of a call arrives as Disconnect.
            case let event as ConversationEvent.Error:
                let error = event.error
                log("error code=\(error.code) recovered=\(String(describing: error.recovered))")
                if error.recovered != true { show("\(error.code): \(error.message)") }
            case let event as ConversationEvent.Message: log("message role=\(event.role.rawValue) text=\(event.text)")
            case let event as ConversationEvent.Connect: log("connect sessionId=\(event.sessionId)")
            case let event as ConversationEvent.Disconnect: log("disconnect reason=\(event.reason)")
            case let event as ConversationEvent.ToolCallStarted: log("tool.started tool=\(event.toolName) source=\(event.source)")
            case let event as ConversationEvent.ToolCallCompleted: log("tool.completed tool=\(event.toolName) output=\(event.output)")
            case let event as ConversationEvent.ToolCallFailed: log("tool.failed tool=\(event.toolName) error=\(event.error)")
            default: break
            }
        }
    }

    private func show(_ message: String) {
        errorText = message
        log("shown-error message=\(message)")
    }

    private func show(_ error: FishAgentError) {
        show("\(error.code.rawValue): \(error.message)")
        if let underlying = error.underlyingError { log("underlying-error \(underlying)") }
    }

    // MARK: - Scripted checks

    private var stateLine: String {
        "status=\(conversation.status.rawValue) mode=\(conversation.mode.rawValue) muted=\(conversation.micMuted) "
            + "route=\(conversation.audioOutput.rawValue) endReason=\(conversation.endReason?.rawValue ?? "nil")"
    }

    /// One line per state change and event, for reading from the app's console.
    private func log(_ line: String) {
        print("FishExample \(String(format: "%7.2f", Date().timeIntervalSince(launched))) \(line)")
    }

    /// Runs a script of commands given in the `FISH_EXAMPLE_SCRIPT` environment
    /// variable, so a call can be checked without touching the screen (see the
    /// README). Debug builds only.
    ///
    ///     start; wait 12; msg Where is my order?; wait 10; route earpiece; wait 2; hangup
    private func runAutomationScript() async {
        #if DEBUG
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let script = ProcessInfo.processInfo.environment["FISH_EXAMPLE_SCRIPT"] else { return }
        log("state \(stateLine)")
        for step in script.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            let parts = step.split(separator: " ", maxSplits: 1).map(String.init)
            let argument = parts.count > 1 ? parts[1] : ""
            log("cmd \(step)")
            switch parts[0] {
            case "start": startCall()
            case "start-text": startCall(microphone: false)
            case "start-public":
                // agentId|serverUrl|origin; the last two are optional.
                let fields = argument.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                startPublicCall(
                    agentId: fields[0],
                    serverUrl: fields.count > 1 && !fields[1].isEmpty ? URL(string: fields[1]) : nil,
                    origin: fields.count > 2 && !fields[2].isEmpty ? fields[2] : nil
                )
            case "hangup": endCall()
            case "mute": setMuted(true)
            case "unmute": setMuted(false)
            case "msg": conversation.sendUserMessage(argument)
            case "interrupt": conversation.interrupt()
            case "route": conversation.setAudioOutput(AudioOutputRoute(rawValue: argument))
            case "volume":
                conversation.setOutputVolume(Float(argument) ?? 1)
                log("volume \(conversation.outputVolume)")
            case "restart": await restartCall()
            case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(argument) ?? 1) * 1_000_000_000))
            case "audio": logAudioSession()
            case "levels": await logLevels(seconds: Double(argument) ?? 1)
            case "frames": await logFrames(seconds: Double(argument) ?? 1)
            // Stands in for an app that plays its own audio: what a call has to give back afterwards.
            case "playback": try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            default: log("unknown command \(step)")
            }
        }
        log("script.done")
        #endif
    }

    #if DEBUG
    /// Counts the audio frames of both sides for a while and prints what arrived.
    private func logFrames(seconds: Double) async {
        final class Side: @unchecked Sendable {
            private let lock = NSLock()
            private var frames = 0, samples = 0, sampleRate = 0, channelCount = 0, peak = 0
            func add(_ frame: AudioFrame) {
                var loudest = 0
                for sample in frame.samples { loudest = max(loudest, abs(Int(sample))) }
                lock.lock()
                frames += 1
                samples += frame.sampleCount
                sampleRate = frame.sampleRate
                channelCount = frame.channelCount
                peak = max(peak, loudest)
                lock.unlock()
            }
            var summary: String {
                lock.lock(); defer { lock.unlock() }
                return "frames=\(frames) samples=\(samples) rate=\(sampleRate) channels=\(channelCount) peak=\(peak)"
            }
        }
        let agent = Side(), microphone = Side()
        conversation.setAgentAudioFrameListener { agent.add($0) }
        conversation.setMicrophoneAudioFrameListener { microphone.add($0) }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        conversation.setAgentAudioFrameListener(nil)
        conversation.setMicrophoneAudioFrameListener(nil)
        log("frames agent \(agent.summary)")
        log("frames microphone \(microphone.summary) over=\(seconds)s")
    }

    /// Reads both levels 50 times a second and prints the loudest of each.
    private func logLevels(seconds: Double) async {
        var input: Float = 0, output: Float = 0
        let samples = max(1, Int(seconds * 50))
        for _ in 0 ..< samples {
            input = max(input, conversation.inputLevel)
            output = max(output, conversation.outputLevel)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        log("levels input=\(String(format: "%.3f", input)) output=\(String(format: "%.3f", output)) over=\(seconds)s")
    }

    private func logAudioSession() {
        let session = AVAudioSession.sharedInstance()
        log("audio category=\(session.category.rawValue) mode=\(session.mode.rawValue) options=\(session.categoryOptions.rawValue) "
            + "outputs=\(session.currentRoute.outputs.map(\.portType.rawValue))")
    }
    #endif
}

/// A level meter. Speech stays far below full scale, so the level is magnified.
private struct LevelBar: View {
    let label: String
    let level: Float

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).frame(width: 44, alignment: .leading)
            GeometryReader { space in
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule().fill(Color.accentColor)
                    .frame(width: space.size.width * CGFloat(min(1, level * 4)))
            }
            .frame(height: 6)
        }
    }
}

#if DEBUG
import AVFoundation
#endif
