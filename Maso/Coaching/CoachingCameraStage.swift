import AVFoundation
import AVKit
import os
import SwiftUI
import UIKit
import Vision
import QuartzCore

// Live preview, pose ghost, and a clean video file. Frames are processed on
// device and are not uploaded. The movie contains the camera only — no controls.

/// One processed pose frame. `sequence` advances even when the pose repeats, so V2 sees every frame.
struct CoachingPoseSample: Equatable, Sendable {
    var sequence: Int = 0
    var pts: TimeInterval = 0
    var monotonicTime: TimeInterval = 0
    var generation: Int = 0
    var facing: CoachingCameraFacing = .front
    var frame: CoachingPoseFrame = CoachingPoseFrame(personCount: 0, joints: [:], imageSize: nil)
}

final class CoachingCameraController: NSObject, ObservableObject,
    AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    @Published private(set) var authorization: CameraCoachingAuthorization = .unknown
    @Published private(set) var facing: CoachingCameraFacing = .front
    @Published private(set) var joints: [CoachingJoint: CoachingJointPoint] = [:]
    @Published private(set) var personCount = 0
    @Published private(set) var poseSample = CoachingPoseSample()
    @Published private(set) var cameraGeneration = 0
    @Published private(set) var bufferSize = CGSize(width: 1080, height: 1920)
    @Published private(set) var isSessionRunning = false
    @Published private(set) var isRecording = false
    @Published private(set) var recordingStartedAt: Date?
    @Published private(set) var unavailable = false
    /// Bumps after each recording finishes so the player can attach or discard the file.
    @Published private(set) var clipFinishToken = 0
    @Published private(set) var lastClipSucceeded = false
    var previousCaptureJoints: [CoachingJoint: CoachingJointPoint] = [:]

    /// False as soon as the user taps stop, including before the movie file closes.
    private let recordingWanted = OSAllocatedUnfairLock(initialState: false)
    private let requestedZoom = OSAllocatedUnfairLock(initialState: CGFloat(1))
    private var pinchTracking = false
    private var pinchOrigin: CGFloat = 1
    @Published private(set) var zoomFactor: CGFloat = 1
    private let sessionQueue = DispatchQueue(label: "maso.camera-coaching.session")
    private let visionQueue = DispatchQueue(label: "maso.camera-coaching.vision")
    private let movieOutput = AVCaptureMovieFileOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var configured = false
    nonisolated(unsafe) private var lastVisionAt: CFTimeInterval = 0
    nonisolated(unsafe) private var personLock = CoachingPersonLock()
    nonisolated(unsafe) private var captureFacing: CoachingCameraFacing = .front
    nonisolated(unsafe) private var cachedOrientation: CGImagePropertyOrientation = .leftMirrored
    nonisolated(unsafe) private var seenGeneration = 0
    private let captureGeneration = OSAllocatedUnfairLock(initialState: 0)

    func prepare() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorization = .authorized
            configureIfNeeded()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    self.authorization = granted ? .authorized : .denied
                    if granted { self.configureIfNeeded() }
                }
            }
        default:
            authorization = .denied
        }
    }

    func setRunning(_ running: Bool) {
        guard authorization == .authorized, !unavailable else { return }
        configureIfNeeded()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let hasCamera = self.session.inputs.contains { ($0 as? AVCaptureDeviceInput)?.device.hasMediaType(.video) == true }
            if running, hasCamera {
                if !self.session.isRunning { self.session.startRunning() }
            } else if self.session.isRunning {
                self.session.stopRunning()
                self.captureGeneration.withLock { $0 += 1 }
            }
            let runningNow = self.session.isRunning
            Task { @MainActor in
                if !hasCamera, self.configured { self.unavailable = true }
                self.isSessionRunning = runningNow
            }
        }
    }

    func stop() {
        setRunning(false)
        if isRecording { stopRecording() }
    }

    func flip() {
        guard !isRecording else { return }
        let next: CoachingCameraFacing = facing == .front ? .rear : .front
        facing = next
        captureGeneration.withLock { $0 += 1 }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.captureFacing = next
            self.cachedOrientation = next == .front ? .leftMirrored : .right
            self.session.beginConfiguration()
            self.installCamera()
            self.session.commitConfiguration()
        }
    }

    /// Last clip the recorder was asked to write, so a failed finish can drop that file.
    private(set) var activeRelativePath: String?

    func startRecording(to url: URL, relativePath: String) {
        activeRelativePath = relativePath
        recordingWanted.withLock { $0 = true }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.recordingWanted.withLock({ $0 }) else {
                Task { @MainActor in CoachingWorkoutFootage.shared.cancelOpenFragment() }
                return
            }
            guard self.session.isRunning, !self.movieOutput.isRecording else {
                self.finishClip(false)
                Task { @MainActor in CoachingWorkoutFootage.shared.cancelOpenFragment() }
                return
            }
            if let connection = self.movieOutput.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                connection.automaticallyAdjustsVideoMirroring = false
                if connection.isVideoMirroringSupported {
                    connection.isVideoMirrored = self.captureFacing == .front
                }
            }
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
            guard self.recordingWanted.withLock({ $0 }) else {
                if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
                return
            }
            Task { @MainActor in
                guard self.recordingWanted.withLock({ $0 }) else { return }
                guard !CoachingWorkoutFootage.shared.userHaltedRecording else { return }
                self.isRecording = true
                self.recordingStartedAt = Date()
            }
        }
    }

    func stopRecording() {
        recordingWanted.withLock { $0 = false }
        isRecording = false
        recordingStartedAt = nil
        sessionQueue.async { [weak self] in
            guard let self, self.movieOutput.isRecording else { return }
            self.movieOutput.stopRecording()
        }
    }

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .hd1280x720
            // Leave the app's ambient music session alone. This recording has no microphone.
            self.session.automaticallyConfiguresApplicationAudioSession = false
            self.installCamera()
            self.videoOutput.alwaysDiscardsLateVideoFrames = true
            self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            self.videoOutput.setSampleBufferDelegate(self, queue: self.visionQueue)
            if self.session.canAddOutput(self.videoOutput) { self.session.addOutput(self.videoOutput) }
            if self.session.canAddOutput(self.movieOutput) { self.session.addOutput(self.movieOutput) }
            self.movieOutput.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
            self.session.commitConfiguration()
            let hasCamera = self.session.inputs.contains { ($0 as? AVCaptureDeviceInput)?.device.hasMediaType(.video) == true }
            Task { @MainActor in
                if !hasCamera {
                    self.unavailable = true
                    self.configured = false
                }
            }
        }
    }

    private func installCamera() {
        for input in session.inputs {
            session.removeInput(input)
        }
        let position: AVCaptureDevice.Position = captureFacing == .front ? .front : .back
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            Task { @MainActor in self.unavailable = true }
            return
        }
        session.addInput(input)
        applyRequestedZoom(on: device)
    }

    /// Two-finger scale is relative to 1 at the start of the pinch.
    func updatePinch(scale: CGFloat) {
        if !pinchTracking {
            pinchTracking = true
            pinchOrigin = requestedZoom.withLock { $0 }
        }
        requestedZoom.withLock { $0 = pinchOrigin * scale }
        sessionQueue.async { [weak self] in self?.applyRequestedZoom() }
    }

    func endPinch() {
        pinchTracking = false
    }

    private func applyRequestedZoom(on explicit: AVCaptureDevice? = nil) {
        guard let device = explicit ?? session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first?.device else { return }
        let requested = requestedZoom.withLock { $0 }
        let clamped = CoachingCameraZoom.clamped(
            requested,
            deviceMinimum: device.minAvailableVideoZoomFactor,
            deviceMaximum: device.activeFormat.videoMaxZoomFactor)
        if requested != clamped { requestedZoom.withLock { $0 = clamped } }
        guard abs(device.videoZoomFactor - clamped) > 0.001 else {
            Task { @MainActor in self.zoomFactor = clamped }
            return
        }
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
            Task { @MainActor in self.zoomFactor = clamped }
        } catch {}
    }

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let monotonic = CACurrentMediaTime()
        let generation = captureGeneration.withLock { $0 }
        if generation != seenGeneration {
            seenGeneration = generation
            personLock = CoachingPersonLock()
            lastVisionAt = 0
        }
        let minInterval = PullUpCountingV2Switch.isEnabled() ? 1.0 / 15.0 : 0.12
        if monotonic - lastVisionAt < minInterval { return }
        lastVisionAt = monotonic
        guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let orientation = cachedOrientation
        let raw = CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
        let oriented = orientation.isRotated ? CGSize(width: raw.height, height: raw.width) : raw
        let request = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: orientation, options: [:])
        let observations: [VNHumanBodyPoseObservation]
        do {
            try handler.perform([request])
            observations = request.results ?? []
        } catch {
            return
        }
        let bodies = observations.map { Self.joints(from: $0) }
        let pose = personLock.update(bodies: bodies, now: Date())
        let ptsTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let pts = ptsTime.isNumeric && ptsTime.seconds.isFinite ? ptsTime.seconds : monotonic
        let imageSize = CoachingImageSize(width: Double(oriented.width), height: Double(oriented.height))
        let frame = CoachingPoseFrame(personCount: pose.personCount, joints: pose.joints, imageSize: imageSize)
        let facing = captureFacing
        Task { @MainActor in
            self.personCount = pose.personCount
            self.joints = pose.joints
            if oriented.width > 1, oriented.height > 1 { self.bufferSize = oriented }
            self.cameraGeneration = generation
            let next = self.poseSample.sequence + 1
            self.poseSample = CoachingPoseSample(
                sequence: next, pts: pts, monotonicTime: monotonic, generation: generation,
                facing: facing, frame: frame)
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? (error == nil)
        Task { @MainActor in
            if !self.recordingWanted.withLock({ $0 }) {
                self.isRecording = false
                self.recordingStartedAt = nil
            }
            self.lastClipSucceeded = finished
            self.clipFinishToken += 1
            CoachingWorkoutFootage.shared.absorb(url: outputFileURL, succeeded: finished)
        }
    }

    private func finishClip(_ succeeded: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastClipSucceeded = succeeded
            self.clipFinishToken += 1
        }
    }

    private nonisolated static func joints(from body: VNHumanBodyPoseObservation) -> [CoachingJoint: CoachingJointPoint] {
        let names: [(CoachingJoint, VNHumanBodyPoseObservation.JointName)] = [
            (.nose, .nose),
            (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
            (.leftElbow, .leftElbow), (.rightElbow, .rightElbow),
            (.leftWrist, .leftWrist), (.rightWrist, .rightWrist),
            (.leftHip, .leftHip), (.rightHip, .rightHip),
            (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
            (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
        ]
        var mapped: [CoachingJoint: CoachingJointPoint] = [:]
        for (joint, name) in names {
            guard let point = try? body.recognizedPoint(name), point.confidence > 0 else { continue }
            mapped[joint] = CoachingJointPoint(x: Double(point.location.x), y: Double(point.location.y), confidence: Double(point.confidence))
        }
        return mapped
    }
}

private extension CGImagePropertyOrientation {
    var isRotated: Bool {
        switch self {
        case .left, .leftMirrored, .right, .rightMirrored: return true
        default: return false
        }
    }
}

struct CoachingCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var mirrored: Bool

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.isUserInteractionEnabled = false
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.previewLayer.session = session
        guard let connection = view.previewLayer.connection else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        if connection.isVideoMirroringSupported {
            connection.isVideoMirrored = mirrored
        }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    }
}

struct CoachingPoseOverlay: View {
    var joints: [CoachingJoint: CoachingJointPoint]
    var bufferSize: CGSize
    private let bones: [(CoachingJoint, CoachingJoint)] = [
        (.leftShoulder, .rightShoulder),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftShoulder, .leftHip), (.rightShoulder, .rightHip),
        (.leftHip, .rightHip),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
    ]

    var body: some View {
        let certainty = CoachingPoseFraming.certainty(joints: joints)
        let color: Color = certainty == .recognized ? .green : .white
        return Canvas { context, size in
            guard certainty != .none else { return }
            func placed(_ joint: CoachingJoint) -> CGPoint? {
                guard let point = joints[joint], point.confidence >= CoachingPoseFraming.drawConfidence else { return nil }
                return CoachingPoseProjector.viewPoint(
                    normalizedX: CGFloat(point.x), normalizedY: CGFloat(point.y),
                    buffer: bufferSize, view: size, mirrored: false)
            }
            var path = Path()
            for bone in bones {
                guard let start = placed(bone.0), let end = placed(bone.1) else { continue }
                path.move(to: start)
                path.addLine(to: end)
            }
            context.stroke(path, with: .color(color.opacity(certainty == .recognized ? 0.9 : 1)), lineWidth: 3)
            for joint in CoachingJoint.allCases {
                guard let center = placed(joint) else { continue }
                let dot = Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
                context.fill(dot, with: .color(color))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CoachingCueCard: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(MasoColor.accent)
            Text(detail)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 260, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.38)))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workout.camera.cue")
    }
}

struct CoachingIntroCard<Accessory: View, Chrome: View>: View {
    let exercise: Exercise
    var title: String?
    var detail: String?
    var playbackEnabled = true
    var usesGlass = true
    var accessory: Accessory
    var chrome: Chrome

    init(
        exercise: Exercise,
        title: String? = nil,
        detail: String? = nil,
        playbackEnabled: Bool = true,
        usesGlass: Bool = true,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() },
        @ViewBuilder chrome: () -> Chrome = { EmptyView() }
    ) {
        self.exercise = exercise
        self.title = title
        self.detail = detail
        self.playbackEnabled = playbackEnabled
        self.usesGlass = usesGlass
        self.accessory = accessory()
        self.chrome = chrome()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CameraSessionLayout.compactSpacing) {
            HStack(alignment: .top, spacing: CameraSessionLayout.compactSpacing) {
                FullBleedExerciseImage(exercise: exercise, playbackEnabled: playbackEnabled, contentMode: .fit)
                    .frame(width: usesGlass ? 120 : 64, height: usesGlass ? 120 : 64)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                accessory
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
            }
            chrome
            if let title, !title.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(MasoColor.accent)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(usesGlass ? 10 : 0)
        .frame(maxWidth: usesGlass ? 220 : .infinity, alignment: .leading)
        .modifier(CoachingIntroGlass(enabled: usesGlass))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workout.camera.intro")
    }
}

private struct CoachingIntroGlass: ViewModifier {
    var enabled: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.glassCardBackground(cornerRadius: 16)
        } else {
            content
        }
    }
}

struct CoachingRecordButton: View {
    var isRecording: Bool
    var paused: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Color.white, lineWidth: 2.5)
                    .frame(width: 44, height: 44)
                if isRecording {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.red)
                        .frame(width: 16, height: 16)
                } else {
                    Circle().fill(Color.red).frame(width: 34, height: 34)
                }
            }
            .frame(width: 44, height: 44)
            .shadow(color: isRecording ? Color.red.opacity(0.35) : .clear, radius: 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? Text("Pause recording") : Text(paused ? "Resume recording" : "Record"))
        .accessibilityIdentifier("workout.camera.record")
    }
}

struct CoachingClipPlayer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            VideoPlayer(player: player)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Play clip")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .onAppear { player = AVPlayer(url: url) }
        .onDisappear { player?.pause() }
        .preferredColorScheme(.dark)
    }
}

private struct CameraCoachingGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var cameraCoachingGlass: Bool {
        get { self[CameraCoachingGlassKey.self] }
        set { self[CameraCoachingGlassKey.self] = newValue }
    }
}
