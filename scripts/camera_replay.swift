import AVFoundation
import Vision

struct CameraReplay {
    struct Clip: Decodable {
        let id: String
        let file: String
        let movement: String
        let facing: String
        let exerciseId: String?
    }

    struct Configuration: Decodable {
        let clips: [Clip]
        let interval: Double
        let v2Enabled: Bool
        let trace: Bool
    }

    func run() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let input = directory.appendingPathComponent("input.json")
        let config = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: input))
        for clip in config.clips {
            let result = try replay(clip, config: config, directory: directory)
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent(clip.id + ".json"), options: .atomic)
        }
    }

    private func replay(_ clip: Clip, config: Configuration, directory: URL) throws -> [String: Any] {
        guard let movement = CoachingMovement(rawValue: clip.movement),
              let facing = CoachingCameraFacing(rawValue: clip.facing) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let asset = AVURLAsset(url: URL(fileURLWithPath: clip.file))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let duration = asset.duration.seconds
        guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
        var lock = CoachingPersonLock()
        var counter = CoachingRepCounter()
        var coach = CoachingVoiceCoach()
        var speechGate = CoachingNumberSpeechGate()
        var form = FormCueEngine()
        var policy = CoachingAutoCompletePolicy()
        var events = [[String: Any]]()
        var traces = [CoachingTraceRecord]()
        var frames = 0, detected = 0, heldFrames = 0
        var previousTime = -1.0
        var completed = false
        var previousObservation: CoachingRepObservation?
        var wasTrackingPerson = false
        let exerciseID = clip.exerciseId ?? ""
        let intervalMs = max(1, Int((config.interval * 1000).rounded()))
        for index in 0..<Int(ceil(duration / config.interval)) {
            try autoreleasepool {
                var actual = CMTime.invalid
                let time = CMTime(value: Int64(index * intervalMs), timescale: 1000)
                let image = try generator.copyCGImage(at: time, actualTime: &actual)
                let seconds = actual.seconds
                guard seconds > previousTime else { return }
                previousTime = seconds
                let now = Date(timeIntervalSinceReferenceDate: seconds)
                let request = VNDetectHumanBodyPoseRequest()
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                let bodies = (request.results ?? []).map { joints(from: $0) }
                frames += 1
                if !bodies.isEmpty { detected += 1 }
                let pose = lock.update(bodies: bodies, now: now)
                let frame = CoachingPoseFrame(
                    personCount: pose.personCount, joints: pose.joints,
                    imageSize: CoachingImageSize(width: Double(image.width), height: Double(image.height)))
                if wasTrackingPerson, frame.personCount == 0 {
                    counter.cancelPendingRepPreservingCount()
                    policy.reset()
                    form = FormCueEngine()
                    coach.cancelPendingRepPreservingCount(currentCount: counter.count)
                    _ = speechGate.reset(reason: .staleSet)
                }
                wasTrackingPerson = frame.personCount == 1
                if pose.held {
                    heldFrames += 1
                    policy.reset()
                    form.clearPending()
                    return
                }
                func event(_ kind: String, _ value: String) {
                    events.append(["time": seconds, "kind": kind, "value": value])
                }
                let previous = counter.count
                let observation: CoachingRepObservation
                if config.v2Enabled {
                    observation = counter.observe(
                        exerciseID: exerciseID, movement: movement, frame: frame,
                        now: now, monotonicTime: seconds, frameSeq: index, framePTS: seconds,
                        facing: facing, cameraStable: nil, up: nil,
                        v2Enabled: true, sessionID: "offline-session", setID: clip.id)
                    if let step = counter.lastPullUpStep {
                        if var record = step.trace {
                            record.route = counter.lastExerciseRouteLabel
                            traces.append(record)
                        }
                        if let rep = step.repEvent {
                            events.append([
                                "time": seconds, "kind": "rep", "value": String(observation.count),
                                "repID": rep.repID, "attemptID": rep.attemptID,
                                "countCommitTime": rep.commitTime, "side": rep.side
                            ])
                        }
                    }
                } else {
                    observation = counter.observe(movement: movement, frame: frame, now: now)
                }
                if observation.signal != .lost,
                   let cue = form.evaluateLive(movement: movement, facing: facing, frame: frame, signal: observation.signal, now: now, languageCode: "zh") {
                    event("form", cue.id)
                }
                if previousObservation?.phase != observation.phase {
                    if config.v2Enabled, let step = counter.lastPullUpStep, previousObservation?.phase != observation.phase {
                        events.append(["time": seconds, "kind": "state", "value": step.stateAfter.rawValue, "state": step.stateAfter.rawValue])
                    } else {
                        event("phase", String(describing: observation.phase))
                    }
                }
                if previousObservation?.signal != observation.signal {
                    event("signal", String(describing: observation.signal))
                }
                previousObservation = observation
                if observation.count > previous && !config.v2Enabled {
                    event("rep", String(observation.count))
                }
                if let phrase = coach.utterance(previousCount: previous, count: observation.count,
                    phase: observation.phase, movement: movement, signal: observation.signal, cameraOn: true,
                    repRecognized: observation.signal != .lost && frame.personCount == 1,
                    hasExternalAudioRoute: false, resting: false, languageCode: "zh", now: now) {
                    if config.v2Enabled {
                        if observation.count > previous, let rep = counter.lastPullUpStep?.repEvent {
                            let queued = speechGate.offer(
                                sessionID: "offline-session", setID: clip.id,
                                attemptID: rep.attemptID, repID: rep.repID,
                                count: observation.count, phrase: phrase, now: seconds)
                            appendSpeechTrace(queued, exerciseID: exerciseID, setID: clip.id, to: &traces)
                            let ready = speechGate.takeReady(now: seconds)
                            appendSpeechTrace(ready.events, exerciseID: exerciseID, setID: clip.id, to: &traces)
                            if let item = ready.item {
                                event("speech", item.phrase)
                            }
                        } else if observation.count > previous {
                            let cancelled = CoachingSpeechItem(
                                sessionID: "offline-session", setID: clip.id,
                                attemptID: "none", repID: "none", count: observation.count,
                                phrase: phrase, queuedAt: seconds, startedAt: nil,
                                cancelledReason: .notCounted)
                            appendSpeechTrace([cancelled], exerciseID: exerciseID, setID: clip.id, to: &traces)
                        } else {
                            event("speech", phrase)
                        }
                    } else {
                        event("speech", phrase)
                    }
                }
                let canComplete = observation.signal != .lost || frame.personCount == 0
                if !completed && policy.evaluate(count: observation.count, signal: observation.signal, now: now, enabled: canComplete).shouldComplete {
                    completed = true
                    event("autoEnd", String(observation.count))
                }
            }
        }
        if config.v2Enabled, config.trace {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var data = Data()
            for record in traces {
                if let line = try? encoder.encode(record), let text = String(data: line, encoding: .utf8) {
                    data.append(contentsOf: text.utf8)
                    data.append(10)
                }
            }
            try data.write(to: directory.appendingPathComponent("trace-" + clip.id + ".jsonl"), options: .atomic)
        }
        return ["events": events, "frames": frames, "detected": detected, "heldFrames": heldFrames, "duration": duration]
    }

    private func appendSpeechTrace(_ items: [CoachingSpeechItem], exerciseID: String, setID: String, to traces: inout [CoachingTraceRecord]) {
        for item in items {
            var record = CoachingTraceRecord()
            record.kind = "speech"
            record.profile = PullUpCountingConfig.version
            record.setID = setID
            record.exerciseID = exerciseID
            record.trackID = "offline-primary"
            record.repID = item.repID
            record.attemptID = item.attemptID
            record.count = item.count
            record.phrase = item.phrase
            record.queuedAt = item.queuedAt
            record.speechStartAt = item.startedAt
            record.speechCancelledReason = item.cancelledReason?.rawValue
            record.monotonicTime = item.startedAt ?? item.queuedAt
            traces.append(record)
        }
    }
}

do {
    try CameraReplay().run()
} catch {
    fputs("Camera replay failed: \(error)\n", stderr)
    exit(1)
}
