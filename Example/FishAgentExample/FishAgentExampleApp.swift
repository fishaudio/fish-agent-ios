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

/// One line per state change and event, for reading from the app's console.
private func log(_ line: String) {
    print("FishExample \(String(format: "%7.2f", Date().timeIntervalSince(launched))) \(line)")
}

/// A tool the agent can call in the app. Configure a client tool with the
/// same name on the agent for it to be used.
private let deviceInfoTool: ClientToolHandler = { _, _ in
    await [
        "model": .string(UIDevice.current.model),
        "system": .string(UIDevice.current.systemName),
        "systemVersion": .string(UIDevice.current.systemVersion),
    ]
}

/// Answers every client tool of the agent that the app has no handler for.
/// Without one, such a call fails as "not registered".
private let fallbackTool: ClientToolHandler = { params, context in
    log("tool.fallback tool=\(context.toolName) params=\(params)")
    return ["handledBy": "fallback", "tool": .string(context.toolName)]
}

/// Whether the SDK listens for speech into a muted microphone. It is an option
/// of the `Conversation`, so the switch on the screen applies from the next
/// launch. `FISH_EXAMPLE_MUTED_SPEECH=1` in the environment turns it on too.
private let mutedSpeechDetectionKey = "mutedSpeechDetection"
private let mutedSpeechDetection = UserDefaults.standard.bool(forKey: mutedSpeechDetectionKey)
    || ProcessInfo.processInfo.environment["FISH_EXAMPLE_MUTED_SPEECH"] == "1"

@MainActor
private func makeConversation() -> Conversation {
    var defaults = SessionOptions(clientTools: ["get_device_info": deviceInfoTool])
    defaults.fallbackClientTool = fallbackTool
    var options = ConversationOptions()
    options.mutedSpeechDetection = mutedSpeechDetection
    // `FISH_EXAMPLE_NO_HOLD=1`: interruptions are not holds, as before 1.2.0.
    options.holdOnInterruption = ProcessInfo.processInfo.environment["FISH_EXAMPLE_NO_HOLD"] != "1"
    return Conversation(defaults: defaults, options: options)
}

struct CallScreen: View {
    // One Conversation for the screen. It can make any number of calls.
    @StateObject private var conversation = makeConversation()
    @State private var draft = ""
    @State private var errorText: String?
    @AppStorage(mutedSpeechDetectionKey) private var mutedSpeechDetectionNextLaunch = false
    /// Raised by each `MutedSpeech` event; the hint shows for a few seconds after the last one.
    @State private var mutedSpeechHints = 0
    @State private var showsMutedHint = false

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
                // During a call: auto and what the call can play on now. Before one: any route, for the next call.
                Menu("Audio: \(conversation.audioOutput.rawValue)") {
                    let routes: [AudioOutputRoute] = isLive
                        ? [.auto] + conversation.availableAudioOutputs
                        : [.auto, .bluetooth, .wiredHeadset, .speaker, .earpiece]
                    ForEach(routes, id: \.self) { route in
                        Button(route.rawValue) { conversation.setAudioOutput(route) }
                    }
                }
            }
            .buttonStyle(.bordered)
            if let playing = conversation.activeAudioOutput {
                Text("Playing on: \(playing.rawValue)").font(.footnote)
            }
            if conversation.onHold {
                Text("On hold. The call resumes when the interruption ends.").font(.footnote).foregroundColor(.orange)
            }
            HStack {
                Text("Agent volume").font(.footnote)
                Slider(
                    value: Binding(get: { Double(conversation.outputVolume) }, set: { conversation.setOutputVolume(Float($0)) }),
                    in: 0...1
                )
            }

            Toggle(
                "Muted-speech detection (now \(mutedSpeechDetection ? "on" : "off"), applies at next launch)",
                isOn: $mutedSpeechDetectionNextLaunch
            )
            .font(.footnote)
            if showsMutedHint {
                Text("You are muted").font(.footnote).foregroundColor(.orange)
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
        .task { await logSystemAudioSignals() }
        .task(id: mutedSpeechHints) {
            guard mutedSpeechHints > 0 else { return }
            showsMutedHint = true
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { showsMutedHint = false }
        }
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

    /// What iOS itself tells about interruptions and the app's state, to see
    /// which of them ended a hold. Debug builds only.
    private func logSystemAudioSignals() async {
        #if DEBUG
        let center = NotificationCenter.default
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await note in center.notifications(named: AVAudioSession.interruptionNotification) {
                    let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 99
                    let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
                    log("system interruption type=\(type == 1 ? "began" : type == 0 ? "ended" : "\(type)") options=\(options.map(String.init) ?? "nil")")
                }
            }
            group.addTask {
                for await _ in center.notifications(named: UIApplication.didBecomeActiveNotification) { log("system app didBecomeActive") }
            }
            group.addTask {
                for await _ in center.notifications(named: UIApplication.willResignActiveNotification) { log("system app willResignActive") }
            }
        }
        #endif
    }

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
            // Only with `mutedSpeechDetection` on: the user is talking into a muted microphone.
            case let event as ConversationEvent.MutedSpeech:
                log("muted-speech level=\(String(format: "%.3f", event.level))")
                mutedSpeechHints += 1
            case let event as ConversationEvent.AudioOutputChange:
                let available = event.availableAudioOutputs.map(\.rawValue).joined(separator: ",")
                log("audio-output active=\(event.activeAudioOutput?.rawValue ?? "nil") available=\(available)")
            case let event as ConversationEvent.HoldChange: log("hold onHold=\(event.onHold)")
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
            + "route=\(conversation.audioOutput.rawValue) active=\(conversation.activeAudioOutput?.rawValue ?? "nil") "
            + "onHold=\(conversation.onHold) endReason=\(conversation.endReason?.rawValue ?? "nil")"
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
        log("state \(stateLine) mutedSpeechDetection=\(mutedSpeechDetection)")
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
            // A typed message the agent answers aloud, to hear its voice at a point of the script.
            case "ask": conversation.sendUserMessage(argument, audio: true)
            case "interrupt": conversation.interrupt()
            case "route": conversation.setAudioOutput(AudioOutputRoute(rawValue: argument))
            case "volume":
                conversation.setOutputVolume(Float(argument) ?? 1)
                log("volume \(conversation.outputVolume)")
            case "register":
                // `get_device_info` gets its handler back; any other name gets one that says who answered.
                let name = argument
                conversation.registerClientTool(name, handler: name == "get_device_info" ? deviceInfoTool : { _, _ in
                    log("tool.registered tool=\(name)")
                    return ["handledBy": .string(name)]
                })
            case "unregister": conversation.unregisterClientTool(argument)
            case "fallback": conversation.registerFallbackClientTool(argument == "off" ? nil : fallbackTool)
            case "restart": await restartCall()
            case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(argument) ?? 1) * 1_000_000_000))
            case "audio": logAudioSession()
            case "levels": await logLevels(seconds: Double(argument) ?? 1)
            case "tap": tap(argument)
            case "mem": logMemory()
            case "trace": await traceLevels(seconds: Double(argument) ?? 1)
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
    /// Counts the audio frames a listener is given.
    private final class Side: @unchecked Sendable {
        private let lock = NSLock()
        private var frames = 0, samples = 0, sampleRate = 0, channelCount = 0, peak = 0
        /// The time between one frame and the next: a frame is 10 ms, so a long wait is a break in the audio.
        private var last: UInt64?, longestWaitMs = 0.0, lateFrames = 0
        func add(_ frame: AudioFrame) {
            var loudest = 0
            for sample in frame.samples { loudest = max(loudest, abs(Int(sample))) }
            let now = DispatchTime.now().uptimeNanoseconds
            lock.lock()
            if let last {
                let waitMs = Double(now - last) / 1_000_000
                longestWaitMs = max(longestWaitMs, waitMs)
                if waitMs > 30 { lateFrames += 1 }
            }
            last = now
            frames += 1
            samples += frame.sampleCount
            sampleRate = frame.sampleRate
            channelCount = frame.channelCount
            peak = max(peak, loudest)
            lock.unlock()
        }
        var summary: String {
            lock.lock(); defer { lock.unlock() }
            return "frames=\(frames) samples=\(samples) rate=\(sampleRate) channels=\(channelCount) peak=\(peak) "
                + "longestWait=\(String(format: "%.0f", longestWaitMs))ms waitsOver30ms=\(lateFrames)"
        }
    }

    /// Frame listeners that stay across commands and calls: `tap on`, `tap report`, `tap off`.
    private static var kept: (agent: Side, microphone: Side)?

    private func tap(_ argument: String) {
        switch argument {
        case "on":
            let sides = (agent: Side(), microphone: Side())
            CallScreen.kept = sides
            conversation.setAgentAudioFrameListener { sides.agent.add($0) }
            conversation.setMicrophoneAudioFrameListener { sides.microphone.add($0) }
        case "off":
            CallScreen.kept = nil
            conversation.setAgentAudioFrameListener(nil)
            conversation.setMicrophoneAudioFrameListener(nil)
        default:
            guard let sides = CallScreen.kept else { return log("tap is off") }
            log("tap agent \(sides.agent.summary)")
            log("tap microphone \(sides.microphone.summary)")
        }
    }

    /// Counts the audio frames of both sides for a while and prints what arrived.
    private func logFrames(seconds: Double) async {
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

    /// Prints the loudest level of each side for every half second, to see when sound came.
    private func traceLevels(seconds: Double) async {
        var inputs: [String] = [], outputs: [String] = []
        for _ in 0 ..< max(1, Int(seconds * 2)) {
            var input: Float = 0, output: Float = 0
            for _ in 0 ..< 25 {
                input = max(input, conversation.inputLevel)
                output = max(output, conversation.outputLevel)
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            inputs.append(String(format: "%.2f", input))
            outputs.append(String(format: "%.2f", output))
        }
        log("trace input  \(inputs.joined(separator: " "))")
        log("trace output \(outputs.joined(separator: " "))")
    }

    /// Prints the memory the app holds, as Xcode's memory gauge counts it.
    private func logMemory() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        log("mem footprint=\(result == KERN_SUCCESS ? String(format: "%.1f", Double(info.phys_footprint) / 1_048_576) : "?")MB")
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
