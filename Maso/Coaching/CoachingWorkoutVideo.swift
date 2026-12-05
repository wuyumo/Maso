import AVFoundation
import AVKit
import CoreImage
import SwiftUI
import UIKit

struct CoachingFootageFragment: Equatable, Sendable {
    var url: URL
    var mediaStart: Double
    var duration: Double
}

@MainActor
final class CoachingWorkoutFootage: ObservableObject {
    static let shared = CoachingWorkoutFootage()

    @Published private(set) var didRecord = false
    @Published private(set) var userPaused = false
    @Published private(set) var mediaOrigin: Double = 0
    @Published private(set) var segmentStartedAt: Date?
    private(set) var samples: [CoachingCaptureSample] = []
    private(set) var timeline: [CoachingTimelineMark] = []
    @Published private(set) var fragments: [CoachingFootageFragment] = []
    private var openURL: URL?
    private var openMediaStart: Double = 0
    private var absorbed: Set<URL> = []
    var captureDesired = false
    var sceneIsActive = true
    /// Set by the stop tap. File-close and session resume must not start another fragment.
    var userHaltedRecording = false
    private var rejectStartUntil: Date?
    var onFragmentClosed: (() -> Void)?

    var mediaTime: Double {
        guard let segmentStartedAt else { return mediaOrigin }
        return mediaOrigin + Date().timeIntervalSince(segmentStartedAt)
    }

    var recordingDuration: Double {
        let closed = fragments.map { $0.mediaStart + $0.duration }.max() ?? 0
        return max(closed, mediaTime, samples.map(\.time).max() ?? 0)
    }

    func resetForNewWorkout() {
        didRecord = false
        userPaused = false
        captureDesired = false
        userHaltedRecording = false
        rejectStartUntil = nil
        mediaOrigin = 0
        segmentStartedAt = nil
        samples = []
        timeline = []
        fragments = []
        openURL = nil
        absorbed = []
    }

    func openFragment(url: URL) {
        didRecord = true
        openURL = url
        openMediaStart = mediaOrigin
        segmentStartedAt = Date()
        userPaused = false
    }

    func setUserPaused(_ paused: Bool) {
        if paused { freezeRecordingClock() }
        userPaused = paused
    }

    /// Stop the recording clock now. A later file-close must not start it again.
    func freezeRecordingClock() {
        mediaOrigin = mediaTime
        segmentStartedAt = nil
    }

    /// User tapped the stop square. Blocks an immediate restart from the same tap or a file callback.
    func haltRecordingFromUser() {
        userHaltedRecording = true
        captureDesired = false
        setUserPaused(true)
        rejectStartUntil = Date().addingTimeInterval(0.6)
    }

    /// User tapped the idle shutter to record again. Ignores a second delivery of the stop tap.
    func allowRecordingFromUser() -> Bool {
        if let rejectStartUntil, Date() < rejectStartUntil { return false }
        userHaltedRecording = false
        self.rejectStartUntil = nil
        setUserPaused(false)
        return true
    }

    func noteGap() {
        let time = mediaTime
        if let last = timeline.last, last.kind == .gap, abs(last.time - time) < 0.5 { return }
        timeline.append(CoachingTimelineMark(time: time, kind: .gap, title: "", setNumber: nil))
        mediaOrigin = time
        segmentStartedAt = nil
    }

    func note(kind: CoachingTimelineMark.Kind, title: String, setNumber: Int?) {
        guard didRecord else { return }
        timeline.append(CoachingTimelineMark(time: mediaTime, kind: kind, title: title, setNumber: setNumber))
    }

    func appendSample(_ sample: CoachingCaptureSample) {
        guard segmentStartedAt != nil else { return }
        samples.append(sample)
    }

    func cancelOpenFragment() {
        openURL = nil
        segmentStartedAt = nil
    }

    func absorb(url: URL, succeeded: Bool) {
        guard absorbed.insert(url).inserted else { return }
        let started = openMediaStart
        let elapsed = openURL == url ? max(0, mediaTime - openMediaStart) : 0
        if openURL == url {
            mediaOrigin = openMediaStart + elapsed
            segmentStartedAt = nil
            openURL = nil
        }
        guard succeeded, elapsed > 0.05 else {
            try? FileManager.default.removeItem(at: url)
            onFragmentClosed?()
            return
        }
        CoachingRecordingStore.excludeFromBackup(url)
        fragments.append(CoachingFootageFragment(url: url, mediaStart: started, duration: elapsed))
        onFragmentClosed?()
    }

    func startNextFragment(camera: CoachingCameraController) {
        guard !userHaltedRecording else { return }
        guard captureDesired, !userPaused, sceneIsActive, camera.isSessionRunning, !camera.isRecording, openURL == nil else { return }
        guard CoachingRecordingStore.hasRoomToRecord() else { return }
        CoachingRecordingStore.deleteExpiredRawFiles()
        let relative = CoachingRecordingStore.relativePath(setKey: "session-\(UUID().uuidString)")
        guard let url = try? CoachingRecordingStore.prepareFile(relativePath: relative) else { return }
        openFragment(url: url)
        camera.startRecording(to: url, relativePath: relative)
    }

    /// Export keeps the camera files so history can open them later. A later recording still drops files older than a week.
    static let retainsFilesAfterExport = true

    func deleteRawFiles() {
        for fragment in fragments {
            try? FileManager.default.removeItem(at: fragment.url)
        }
        fragments = []
        openURL = nil
    }

    func makePlan() -> CoachingCutPlan {
        CoachingCutPlanner().plan(samples: samples, timeline: timeline, duration: recordingDuration)
    }
}

struct CoachingMusicTrack: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var credit: String?

    static let none = "none"
    static let defaultID = "happy-happy"
    static let catalog: [CoachingMusicTrack] = [
        CoachingMusicTrack(id: "happy-happy", title: "Happy Happy HardPopCoreTastic", credit: nil),
        CoachingMusicTrack(id: "synth-pop", title: "Synth pop with 4 on the floor", credit: nil)
    ]

    static func fileURL(id: String) -> URL? {
        guard id != none else { return nil }
        return Bundle.main.url(forResource: id, withExtension: "m4a")
    }
}

enum CoachingWorkoutVideoAssembler {
    struct Piece: Sendable {
        var url: URL
        var sourceStart: Double
        var duration: Double
        /// Normalized upright crop, origin bottom-left. The full frame is the default.
        var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    static func pieces(clips: [CoachingCutClip], fragments: [CoachingFootageFragment], samples: [CoachingCaptureSample] = []) -> [Piece] {
        var result: [Piece] = []
        for clip in clips where clip.included && clip.end - clip.start > 0.05 {
            var boxes = samples.compactMap { sample -> CGRect? in
                guard sample.time >= clip.start - 0.05, sample.time <= clip.end + 0.05 else { return nil }
                return sample.personBox
            }
            if boxes.isEmpty, let box = clip.personBox { boxes = [box] }
            let crop = CoachingExportFraming.crop(boxes: boxes)
            var time = clip.start
            while time < clip.end - 0.02 {
                guard let fragment = fragments.first(where: {
                    time >= $0.mediaStart - 0.02 && time < $0.mediaStart + $0.duration - 0.02
                }) else {
                    guard let next = fragments.map(\.mediaStart).filter({ $0 > time + 0.02 }).min() else { break }
                    time = next
                    continue
                }
                let end = min(clip.end, fragment.mediaStart + fragment.duration)
                let duration = end - time
                if duration > 0.04 {
                    result.append(Piece(url: fragment.url, sourceStart: time - fragment.mediaStart, duration: duration, crop: crop))
                }
                time = end
            }
        }
        return result
    }

    /// Saved files laid out on the same clock the planner used, then cut to the stored clips.
    static func historyPieces(cut: [CoachingCutClip], fileURLs: [URL], durations: [Double]) -> [Piece] {
        var start = 0.0
        var fragments: [CoachingFootageFragment] = []
        for pair in zip(fileURLs, durations) where pair.1 > 0.04 {
            fragments.append(CoachingFootageFragment(url: pair.0, mediaStart: start, duration: pair.1))
            start += pair.1
        }
        let kept = cut.isEmpty
            ? [CoachingCutClip(start: 0, end: max(start, 0.1), title: "Full recording", setNumber: nil, kind: .exercise, included: true)]
            : cut
        return pieces(clips: kept, fragments: fragments)
    }

    /// Saved set files, in order, each played from the start. No per-clip switch.
    static func pieces(fileURLs: [URL], durations: [Double]) -> [Piece] {
        zip(fileURLs, durations).compactMap { url, duration in
            guard duration.isFinite, duration > 0.05 else { return nil }
            return Piece(url: url, sourceStart: 0, duration: duration)
        }
    }

    @MainActor
    static func makeItem(
        pieces: [Piece], speed: Double, pixelHeight: Int, musicURL: URL?, includeEndCard: Bool
    ) async throws -> (AVPlayerItem, AVMutableComposition) {
        let size = pixelHeight >= 720 ? CGSize(width: 720, height: 1280) : CGSize(width: 540, height: 960)
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var cursor = CMTime.zero
        let rate = max(1, speed)
        var pieceTransforms: [(CMTime, CGAffineTransform)] = []
        for piece in pieces {
            let asset = AVURLAsset(url: piece.url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let pieceTransform = try await portraitTransform(track: source, render: size, crop: piece.crop)
            let start = CMTime(seconds: max(0, piece.sourceStart), preferredTimescale: 600)
            let length = CMTime(seconds: piece.duration, preferredTimescale: 600)
            let range = CMTimeRange(start: start, duration: length)
            try videoTrack.insertTimeRange(range, of: source, at: cursor)
            let inserted = CMTimeRange(start: cursor, duration: length)
            let scaled = CMTime(seconds: piece.duration / rate, preferredTimescale: 600)
            videoTrack.scaleTimeRange(inserted, toDuration: scaled)
            pieceTransforms.append((cursor, pieceTransform))
            cursor = CMTimeAdd(cursor, scaled)
        }
        let footageEnd = cursor
        var endTrack: AVMutableCompositionTrack?
        if includeEndCard, let cardURL = try? await writeEndCard(size: size),
           let cardSource = try? await AVURLAsset(url: cardURL).loadTracks(withMediaType: .video).first,
           let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let cardDuration = CMTime(seconds: 2.5, preferredTimescale: 600)
            try? track.insertTimeRange(CMTimeRange(start: .zero, duration: cardDuration), of: cardSource, at: cursor)
            endTrack = track
            cursor = CMTimeAdd(cursor, cardDuration)
        }
        var audioMix: AVMutableAudioMix?
        if let musicURL, let music = try? await AVURLAsset(url: musicURL).loadTracks(withMediaType: .audio).first,
           let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let musicDuration = try await AVURLAsset(url: musicURL).load(.duration)
            var audioCursor = CMTime.zero
            while CMTimeCompare(audioCursor, cursor) < 0 {
                let remaining = CMTimeSubtract(cursor, audioCursor)
                let chunk = CMTimeCompare(musicDuration, remaining) < 0 ? musicDuration : remaining
                if CMTimeCompare(chunk, .zero) <= 0 { break }
                try? audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: chunk), of: music, at: audioCursor)
                audioCursor = CMTimeAdd(audioCursor, chunk)
            }
            let mix = AVMutableAudioMix()
            let params = AVMutableAudioMixInputParameters(track: audioTrack)
            let fade = CMTime(seconds: 1, preferredTimescale: 600)
            let fadeStart = CMTimeCompare(cursor, fade) > 0 ? CMTimeSubtract(cursor, fade) : .zero
            params.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: fadeStart, end: cursor))
            mix.inputParameters = [params]
            audioMix = mix
        }
        var instructions: [AVMutableVideoCompositionInstruction] = []
        if CMTimeCompare(footageEnd, .zero) > 0 {
            let cameraInstruction = AVMutableVideoCompositionInstruction()
            cameraInstruction.timeRange = CMTimeRange(start: .zero, duration: footageEnd)
            let cameraLayer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
            for (time, transform) in pieceTransforms {
                cameraLayer.setTransform(transform, at: time)
            }
            cameraInstruction.layerInstructions = [cameraLayer]
            instructions.append(cameraInstruction)
        }
        if let endTrack {
            let endInstruction = AVMutableVideoCompositionInstruction()
            endInstruction.timeRange = CMTimeRange(start: footageEnd, duration: CMTimeSubtract(cursor, footageEnd))
            endInstruction.layerInstructions = [AVMutableVideoCompositionLayerInstruction(assetTrack: endTrack)]
            instructions.append(endInstruction)
        }
        let compositionVideo = AVMutableVideoComposition()
        compositionVideo.instructions = instructions
        compositionVideo.renderSize = size
        compositionVideo.frameDuration = CMTime(value: 1, timescale: 30)
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = compositionVideo
        item.audioMix = audioMix
        return (item, composition)
    }

    private static func portraitTransform(track: AVAssetTrack, render: CGSize, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) async throws -> CGAffineTransform {
        let natural = try await track.load(.naturalSize)
        let preferred = try await track.load(.preferredTransform)
        return CoachingExportOrientation.portraitMatrix(
            naturalSize: natural, preferredTransform: preferred, render: render, crop: crop)
    }

    @MainActor
    private static func writeEndCard(size: CGSize) async throws -> URL {
        let view = SplashMotionFrame(time: 1.2)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.scale = 1
        guard let image = renderer.uiImage?.cgImage else { throw CocoaError(.coderInvalidValue) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("maso-endcard-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height)
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height)
        ])
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        guard let buffer = pixelBuffer(from: image, size: size) else { throw CocoaError(.coderInvalidValue) }
        let frames = 76
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            let time = CMTime(value: CMTimeValue(frame), timescale: 30)
            if !adaptor.append(buffer, withPresentationTime: time) { break }
        }
        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    private static func pixelBuffer(from image: CGImage, size: CGSize) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attrs, &buffer)
        guard let buffer else { return nil }
        let source = CIImage(cgImage: image)
        let flipped = source.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: source.extent.height))
        let fitted = flipped.transformed(by: CGAffineTransform(
            scaleX: size.width / max(source.extent.width, 1), y: size.height / max(source.extent.height, 1)))
        CIContext().render(fitted, to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpaceCreateDeviceRGB())
        return buffer
    }
}

@MainActor
final class CoachingVideoExportHandle: ObservableObject {
    @Published var progress: Double = 0
    private var session: AVAssetExportSession?
    private var poll: Task<Void, Never>?
    private var cancelled = false

    func export(_ composition: AVMutableComposition, item: AVPlayerItem) async throws -> URL {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("maso-workout-\(UUID().uuidString).mp4")
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.fileWriteUnknown)
        }
        session.videoComposition = item.videoComposition
        session.audioMix = item.audioMix
        self.session = session
        poll = Task { @MainActor in
            while !Task.isCancelled {
                self.progress = Double(session.progress)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        do {
            try await session.export(to: output, as: .mp4)
            poll?.cancel()
            progress = 1
            return output
        } catch {
            poll?.cancel()
            if cancelled { throw CancellationError() }
            throw error
        }
    }

    func cancel() {
        cancelled = true
        session?.cancelExport()
        poll?.cancel()
    }
}

struct CoachingCutTimelineBar: View {
    var marks: [CoachingCutTimelineMark]

    var body: some View {
        let span = max(marks.map(\.end).max() ?? 0, 0.1)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                ForEach(marks) { mark in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(mark.training ? MasoColor.accent : MasoColor.textDim.opacity(0.35))
                        .frame(width: max(2, geo.size.width * CGFloat((mark.end - mark.start) / span)))
                        .offset(x: geo.size.width * CGFloat(mark.start / span))
                }
            }
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}

struct WorkoutVideoExportSheet: View {
    var recordedSets: Int
    /// Saved recordings for a past workout. Empty uses the live session footage.
    var clipURLs: [URL] = []
    /// Planner clips for those files. Empty plays each file in full.
    var savedCut: [CoachingCutClip] = []
    @ObservedObject private var footage = CoachingWorkoutFootage.shared
    @Environment(\.dismiss) private var dismiss
    @State private var speed = 1.0
    @State private var pixelHeight = 720
    @State private var musicID = CoachingMusicTrack.defaultID
    @State private var player: AVPlayer?
    @State private var exporting = false
    @State private var shareURL: URL?
    @State private var failed = false
    @StateObject private var handle = CoachingVideoExportHandle()
    @State private var composition: AVMutableComposition?
    @State private var item: AVPlayerItem?
    @State private var previewToken = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
            if let player {
                VideoPlayer(player: player)
                    .frame(height: 280)
                    .accessibilityIdentifier("workout.video.preview")
            }
            List {
                if !timelineMarks.isEmpty {
                    Section("Segments") {
                        CoachingCutTimelineBar(marks: timelineMarks)
                            .accessibilityIdentifier("workout.video.timeline")
                        ForEach(timelineMarks) { mark in
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(mark.training ? MasoColor.accent : MasoColor.textDim.opacity(0.45))
                                    .frame(width: 8, height: 8)
                                Text(mark.training ? "Training" : "Idle")
                                Spacer(minLength: 8)
                                Text(verbatim: "\(CoachingCutTimeline.clock(mark.start))–\(CoachingCutTimeline.clock(mark.end))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier(mark.training ? "workout.video.timeline.training" : "workout.video.timeline.idle")
                        }
                    }
                }
                Section {
                    Picker("Speed", selection: $speed) {
                        Text("1×").tag(1.0)
                        Text("2×").tag(2.0)
                        Text("4×").tag(4.0)
                    }
                    .accessibilityIdentifier("workout.video.speed")
                    Picker("Resolution", selection: $pixelHeight) {
                        Text("720p").tag(720)
                        Text("540p").tag(540)
                    }
                    Picker("Music", selection: $musicID) {
                        Text("No music").tag(CoachingMusicTrack.none)
                        ForEach(CoachingMusicTrack.catalog) { track in
                            Text(track.title).tag(track.id)
                        }
                    }
                    if let credit = CoachingMusicTrack.catalog.first(where: { $0.id == musicID })?.credit {
                        Text("\(CoachingMusicTrack.catalog.first(where: { $0.id == musicID })?.title ?? "") — \(credit)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text("\(recordedSets) sets")
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button(exporting ? "Exporting…" : "Export") { startExport() }
                        .disabled(exporting || (clipURLs.isEmpty ? selectedPieces.isEmpty : composition == nil))
                        .accessibilityIdentifier("workout.video.export")
                    if exporting {
                        ProgressView(value: handle.progress)
                        Button("Cancel", role: .cancel) {
                            handle.cancel()
                            exporting = false
                        }
                    }
                    if failed {
                        Text("Couldn't export the video.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            }
            .navigationTitle("Workout video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Close") {
                    handle.cancel()
                    dismiss()
                }
            }
        }
        .onAppear { reloadPreview() }
        .onChange(of: speed) { _, _ in reloadPreview() }
        .onChange(of: pixelHeight) { _, _ in reloadPreview() }
        .onChange(of: musicID) { _, _ in reloadPreview() }
        .onChange(of: footage.fragments.count) { _, _ in reloadPreview() }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let shareURL {
                ActivityViewController(activityItems: [shareURL])
            }
        }
    }

    private var selectedClips: [CoachingCutClip] {
        footage.makePlan().exportClips(recordingDuration: footage.recordingDuration)
    }

    /// Live finish uses the plan. A past workout uses only the cut that was saved with it.
    private var timelineMarks: [CoachingCutTimelineMark] {
        CoachingCutTimeline.marks(clipURLs.isEmpty ? selectedClips : savedCut)
    }

    private var selectedPieces: [CoachingWorkoutVideoAssembler.Piece] {
        CoachingWorkoutVideoAssembler.pieces(clips: selectedClips, fragments: footage.fragments, samples: footage.samples)
    }

    private func reloadPreview() {
        previewToken += 1
        let token = previewToken
        let saved = clipURLs
        let cut = savedCut
        let livePieces = saved.isEmpty ? selectedPieces : []
        Task {
            let pieces: [CoachingWorkoutVideoAssembler.Piece]
            if saved.isEmpty {
                pieces = livePieces
            } else {
                var durations: [Double] = []
                for url in saved {
                    let seconds = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
                    durations.append(seconds.isFinite ? seconds : 0)
                }
                pieces = cut.isEmpty
                    ? CoachingWorkoutVideoAssembler.pieces(fileURLs: saved, durations: durations)
                    : CoachingWorkoutVideoAssembler.historyPieces(cut: cut, fileURLs: saved, durations: durations)
            }
            guard !pieces.isEmpty else {
                guard token == previewToken else { return }
                player = nil
                composition = nil
                item = nil
                return
            }
            do {
                let built = try await CoachingWorkoutVideoAssembler.makeItem(
                    pieces: pieces, speed: speed, pixelHeight: pixelHeight,
                    musicURL: CoachingMusicTrack.fileURL(id: musicID), includeEndCard: true)
                guard token == previewToken else { return }
                composition = built.1
                item = built.0
                let next = AVPlayer(playerItem: built.0)
                player = next
                next.play()
            } catch {
                failed = true
            }
        }
    }

    private func startExport() {
        guard let composition, let item else { return }
        exporting = true
        failed = false
        player?.pause()
        Task {
            do {
                let url = try await handle.export(composition, item: item)
                if !CoachingWorkoutFootage.retainsFilesAfterExport && clipURLs.isEmpty { footage.deleteRawFiles() }
                exporting = false
                shareURL = url
            } catch is CancellationError {
                exporting = false
            } catch {
                exporting = false
                failed = true
            }
        }
    }
}
