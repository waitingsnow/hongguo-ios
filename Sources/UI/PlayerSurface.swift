import AVKit
import Combine
import SwiftUI
import UIKit

/// One picture layer for the whole player screen, including 小窗播放 during episode changes.
@MainActor
final class PlayerSurface: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    enum PiPPhase {
        case idle, starting, active
    }

    let view = PlayerLayerHost()
    @Published private(set) var displayedPlayID: UUID?
    @Published private(set) var heldFrame: UIImage?
    @Published private(set) var pipPhase: PiPPhase = .idle
    var pipInProgress: Bool { pipPhase != .idle }
    var pipActive: Bool { pipPhase == .active }
    @Published private(set) var pipPossible = false
    var onPiPEnd: (() -> Void)?
    private var pip: AVPictureInPictureController?
    private var playerSubscription: AnyCancellable?
    private var playIDSubscription: AnyCancellable?
    private var automaticPiPSubscription: AnyCancellable?
    private var pipObservation: NSKeyValueObservation?
    private var backgroundPlaybackSubscription: AnyCancellable?
    private var automaticPiPEnabled = false
    private var videoLayerAttached = true
    private var manualPiPWaitingForAvailability = false
    private var manualPiPStartTimeout: Task<Void, Never>?
    private weak var session: PlayerSession?

    override init() {
        super.init()
        view.isOpaque = false
        view.preparesFrameSnapshots = true
        view.playerLayer.videoGravity = .resizeAspect
    }

    var pipSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func bind(_ session: PlayerSession) {
        guard self.session !== session else { return }
        if self.session != nil { unbind() }
        self.session = session
        view.onReadinessChange = { [weak self, weak session] item, ready in
            guard let self else { return }
            self.updatePiPAvailability()
            guard ready, let item, let ticket = session?.firstFrame(for: item) else { return }
            guard self.displayedPlayID != ticket else { return }
            self.displayedPlayID = ticket
            self.heldFrame = nil
        }
        playIDSubscription = session.$playID.dropFirst().sink { [weak self, weak session] _ in
            guard let self, let session else { return }
            if session.currentPlaybackItem == nil { self.holdDisplayedFrame(ticket: session.playID) }
        }
        playerSubscription = session.$player.sink { [weak self] player in
            guard let self else { return }
            self.view.setPlayer(self.videoLayerAttached ? player : nil)
            self.updatePiPAvailability()
        }
        automaticPiPSubscription = session.app.$automaticPictureInPicture.sink { [weak self, weak session] enabled in
            self?.setAutomaticPiP(enabled && session?.app.backgroundPlayback == false)
        }
        backgroundPlaybackSubscription = session.app.$backgroundPlayback.sink { [weak self, weak session] enabled in
            self?.setAutomaticPiP(!enabled && session?.app.automaticPictureInPicture == true)
        }
    }

    private func holdDisplayedFrame(ticket: UUID) {
        guard displayedPlayID == ticket, !pipInProgress,
              UIApplication.shared.applicationState != .background,
              let frame = view.snapshotDisplayedFrame() else { return }
        heldFrame = frame
    }

    func unbind() {
        clearManualPiPRequest()
        pip?.stopPictureInPicture()
        releasePiPController()
        playerSubscription = nil; playIDSubscription = nil; automaticPiPSubscription = nil
        backgroundPlaybackSubscription = nil
        session?.setPictureInPicture(false)
        view.onReadinessChange = nil
        view.setPlayer(nil)
        heldFrame = nil; displayedPlayID = nil
        onPiPEnd = nil; pipPhase = .idle; pipPossible = false; session = nil
        videoLayerAttached = true; automaticPiPEnabled = false
    }

    func setVideoLayerAttached(_ attached: Bool) {
        guard videoLayerAttached != attached else { return }
        videoLayerAttached = attached
        view.setPlayer(attached ? session?.player : nil)
        updatePiPAvailability()
    }

    private func setAutomaticPiP(_ enabled: Bool) {
        automaticPiPEnabled = enabled
        pip?.canStartPictureInPictureAutomaticallyFromInline = enabled
        if enabled {
            _ = preparePiPController()
        } else if !pipInProgress {
            // AVKit's inline flag alone does not veto automatic entry for all layouts.
            releasePiPController()
        }
        updatePiPAvailability()
    }

    private func preparePiPController() -> AVPictureInPictureController? {
        if let pip { return pip }
        guard pipSupported, let controller = AVPictureInPictureController(playerLayer: view.playerLayer) else { return nil }
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = automaticPiPEnabled
        pip = controller
        pipObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] controller, _ in
            Task { @MainActor [weak controller] in
                guard let self, let controller, self.pip === controller else { return }
                self.updatePiPAvailability()
                self.startManualPiPIfPossible(controller)
            }
        }
        return controller
    }

    private func releasePiPController() {
        pipObservation = nil
        pip?.delegate = nil
        pip?.contentSource = nil
        pip = nil
    }

    private func updatePiPAvailability() {
        // In manual mode the button must be usable before a controller is registered with AVKit.
        let layer = view.playerLayer
        let possible = pipActive || (pip?.isPictureInPicturePossible ?? (pipSupported && layer.player != nil && layer.isReadyForDisplay))
        if pipPossible != possible { pipPossible = possible }
    }

    func startPictureInPicture() {
        guard pipPossible, !pipInProgress, let controller = preparePiPController() else { return }
        pipPhase = .starting
        manualPiPWaitingForAvailability = true
        // A new controller may report readiness later. Release it if AVKit never starts the transition.
        manualPiPStartTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.endPictureInPicture()
        }
        startManualPiPIfPossible(controller)
    }

    func stopPictureInPicture() {
        if manualPiPWaitingForAvailability { endPictureInPicture() }
        else { pip?.stopPictureInPicture() }
    }

    private func startManualPiPIfPossible(_ controller: AVPictureInPictureController) {
        guard manualPiPWaitingForAvailability, controller.isPictureInPicturePossible else { return }
        manualPiPWaitingForAvailability = false
        controller.startPictureInPicture()
    }

    private func clearManualPiPRequest() {
        manualPiPWaitingForAvailability = false
        manualPiPStartTimeout?.cancel()
        manualPiPStartTimeout = nil
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            guard self.pip === controller, self.pipPhase == .idle else { return }
            self.pipPhase = .starting
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            guard self.pip === controller else { return }
            self.clearManualPiPRequest()
            self.pipPhase = .active
            self.session?.setPictureInPicture(true)
            self.updatePiPAvailability()
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in self.endPictureInPicture(controller) }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.endPictureInPicture(controller) }
    }

    private func endPictureInPicture(_ controller: AVPictureInPictureController) {
        guard pip === controller else { return }
        endPictureInPicture()
    }

    private func endPictureInPicture() {
        clearManualPiPRequest()
        pipPhase = .idle
        session?.setPictureInPicture(false)
        if !automaticPiPEnabled { releasePiPController() }
        updatePiPAvailability()
        onPiPEnd?()
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        // The player screen stays presented underneath, so there is nothing to rebuild.
        completionHandler(true)
    }
}

/// A layer of its own per player, for the home feed's previews.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var onReadyForDisplayChange: ((Bool) -> Void)? = nil
    let onFirstFrame: (PlayerLayerHost) -> Void

    func makeUIView(context: Context) -> PlayerLayerHost {
        let view = PlayerLayerHost()
        view.preparesFrameSnapshots = true
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerLayerHost, context: Context) {
        uiView.onReadinessChange = { [weak uiView] _, ready in
            onReadyForDisplayChange?(ready)
            if ready, let uiView { onFirstFrame(uiView) }
        }
        uiView.setPlayer(player)
    }

    static func dismantleUIView(_ uiView: PlayerLayerHost, coordinator: ()) {
        uiView.onReadinessChange = nil
        uiView.setPlayer(nil)
    }
}

struct PlayerSurfaceView: UIViewRepresentable {
    let surface: PlayerSurface
    func makeUIView(context: Context) -> PlayerLayerHost { surface.view }
    func updateUIView(_ uiView: PlayerLayerHost, context: Context) { }
}

@MainActor
enum InterfaceOrientationLock {
    private static weak var lockedScene: UIWindowScene?
    private static var lockedMask: UIInterfaceOrientationMask = .allButUpsideDown

    static func supportedOrientations(in scene: UIWindowScene?) -> UIInterfaceOrientationMask {
        guard let scene, scene === lockedScene else { return .allButUpsideDown }
        return lockedMask
    }

    static func lockLandscape(in scene: UIWindowScene) -> Bool {
        let orientation: UIInterfaceOrientation
        if #available(iOS 26.0, *) { orientation = scene.effectiveGeometry.interfaceOrientation }
        else { orientation = scene.interfaceOrientation }
        switch orientation {
        case .landscapeLeft: lockedMask = .landscapeLeft
        case .landscapeRight: lockedMask = .landscapeRight
        default: return false
        }
        lockedScene = scene
        invalidate(in: scene)
        return true
    }

    static func unlock() {
        guard let scene = lockedScene else { return }
        lockedScene = nil
        invalidate(in: scene)
    }

    private static func invalidate(in scene: UIWindowScene) {
        for window in scene.windows {
            var controller = window.rootViewController
            while let current = controller { current.setNeedsUpdateOfSupportedInterfaceOrientations(); controller = current.presentedViewController }
        }
    }
}

final class HongguoAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { InterfaceOrientationLock.supportedOrientations(in: window?.windowScene) }
    }
}

enum SpeedLockZone {
    case upper, lower

    init(start: CGPoint, bounds: CGRect) {
        self = start.y >= bounds.midY ? .upper : .lower
    }

    func frame(in bounds: CGRect) -> CGRect {
        let height = min(52, bounds.height * 0.28)
        let center = bounds.minY + bounds.height * (self == .upper ? 0.25 : 0.68)
        return CGRect(x: bounds.minX, y: center - height / 2, width: bounds.width, height: height)
    }
}

struct HoldDrag {
    enum Update {
        case startedSeeking
        case seeking(CGFloat)
        case lockSpeed
    }

    private enum Mode {
        case undecided, vertical, horizontal(anchor: CGFloat), consumed
    }

    private let start: CGPoint
    private let zone: SpeedLockZone?
    private var mode: Mode = .undecided

    init(start: CGPoint, zone: SpeedLockZone?) {
        self.start = start
        self.zone = zone
    }

    mutating func update(at point: CGPoint, in bounds: CGRect) -> Update? {
        switch mode {
        case .undecided:
            let horizontal = abs(point.x - start.x)
            let vertical = abs(point.y - start.y)
            if horizontal > 10, horizontal > vertical * 1.2 {
                mode = .horizontal(anchor: point.x)
                return .startedSeeking
            }
            guard vertical > 10, vertical > horizontal * 1.2 else { return nil }
            mode = .vertical
            fallthrough
        case .vertical:
            guard let zone, zone.frame(in: bounds).contains(point) else { return nil }
            mode = .consumed
            return .lockSpeed
        case .horizontal:
            return seekFraction(at: point, width: bounds.width).map(Update.seeking)
        case .consumed:
            return nil
        }
    }

    func seekFraction(at point: CGPoint, width: CGFloat) -> CGFloat? {
        guard case let .horizontal(anchor) = mode, width > 0 else { return nil }
        return (point.x - anchor) / width
    }
}

enum EpisodePageSwipe {
    static func offset(for translation: CGFloat, height: CGFloat, hasPrevious: Bool, hasNext: Bool) -> CGFloat {
        let reachesEdge = translation > 0 ? !hasPrevious : !hasNext
        if reachesEdge {
            let distance = abs(translation) / height
            return translation * 0.28 / (1 + distance)
        }
        return min(height, max(-height, translation))
    }

    static func step(translation: CGFloat, velocity: CGFloat, height: CGFloat) -> Int? {
        let distance = abs(translation)
        guard distance >= min(32, max(18, height * 0.03)) else { return nil }
        let forwardVelocity = translation < 0 ? -velocity : velocity
        let projectionTime = forwardVelocity < 0 ? 0.55 : 0.24
        let projected = distance + min(forwardVelocity, 1_800) * projectionTime
        guard projected >= min(190, height * 0.34) else { return nil }
        return translation < 0 ? 1 : -1
    }
}

struct VideoGestureView: UIViewRepresentable {
    let enabled: Bool
    let locked: Bool
    let landscape: Bool
    let canSeek: Bool
    let gestureSettings: PlayerGestureSettings
    let tap: (CGFloat) -> Void
    let doubleTap: (CGFloat) -> Void
    let holdBegan: (SpeedLockZone) -> Bool
    let holdEnded: () -> Void
    let lockSpeed: () -> Void
    let dragBegan: (CGFloat) -> Void
    let dragChanged: (CGFloat) -> Void
    let dragEnded: (CGFloat, CGFloat) -> Void
    let dragCancelled: () -> Void
    let allowsRightSwipe: Bool
    let detailDragBegan: (CGFloat) -> Void
    let detailDragChanged: (CGFloat) -> Void
    let detailDragEnded: (CGFloat, CGFloat) -> Void
    let detailDragCancelled: () -> Void
    let exitFullScreen: () -> Void
    let seekBegan: () -> Void
    let seekChanged: (CGFloat) -> Void
    let seekEnded: (CGFloat) -> Void
    let seekCancelled: () -> Void
    let landscapeEpisodeEnded: (CGFloat, CGFloat) -> Void
    let landscapeVerticalBegan: (LandscapeGestureKind) -> Void
    let landscapeVerticalChanged: (LandscapeGestureKind, CGFloat) -> Void
    let landscapeVerticalEnded: () -> Void
    let landscapeVerticalCancelled: () -> Void
    let pinched: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.backgroundColor = .clear
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:))); hold.minimumPressDuration = 0.35; hold.allowableMovement = 18
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:))); doubleTap.numberOfTapsRequired = 2; doubleTap.require(toFail: hold)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:))); tap.require(toFail: hold); tap.require(toFail: doubleTap)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panned(_:))); pan.maximumNumberOfTouches = 1; pan.delegate = context.coordinator
        doubleTap.require(toFail: pan)
        tap.require(toFail: pan)
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinchChanged(_:)))
        let recognizers: [UIGestureRecognizer] = [hold, doubleTap, tap, pan, pinch]
        context.coordinator.singleTap = tap
        recognizers.forEach { view.addGestureRecognizer($0) }
        apply(to: view, coordinator: context.coordinator)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        apply(to: uiView, coordinator: context.coordinator)
    }
    private func apply(to view: UIView, coordinator: Coordinator) {
        view.gestureRecognizers?.forEach { recognizer in
            let on = enabled && (!locked || recognizer === coordinator.singleTap)
            if recognizer.isEnabled != on { recognizer.isEnabled = on }
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) { coordinator.parent.holdEnded() }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: VideoGestureView
        weak var singleTap: UIGestureRecognizer?
        private var pinchDecided = false
        private var holdDrag: HoldDrag?
        private var navigationDirection: HorizontalSwipeDirection?
        private var paging = false
        private var landscapeDrag: LandscapeGestureKind?
        private var lastPageSample: (velocity: CGFloat, time: TimeInterval)?

        init(_ parent: VideoGestureView) { self.parent = parent }

        @objc func pinchChanged(_ gesture: UIPinchGestureRecognizer) {
            guard navigationDirection == nil, !paging, landscapeDrag == nil else { return }
            if gesture.state == .began { pinchDecided = false }
            guard gesture.state == .changed, !pinchDecided, gesture.scale >= 1.18 || gesture.scale <= 0.85 else { return }
            pinchDecided = true
            parent.pinched(gesture.scale > 1)
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) { if let x = fraction(gesture) { parent.tap(x) } }
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) { if let x = fraction(gesture) { parent.doubleTap(x) } }
        private func fraction(_ gesture: UIGestureRecognizer) -> CGFloat? {
            guard let view = gesture.view, view.bounds.width > 0 else { return nil }
            return gesture.location(in: view).x / view.bounds.width
        }

        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view else { return }
            let point = gesture.location(in: view)
            switch gesture.state {
            case .began:
                let zone = SpeedLockZone(start: point, bounds: view.bounds)
                holdDrag = HoldDrag(start: point, zone: parent.holdBegan(zone) ? zone : nil)
            case .changed:
                switch holdDrag?.update(at: point, in: view.bounds) {
                case .startedSeeking:
                    parent.holdEnded()
                    UISelectionFeedbackGenerator().selectionChanged()
                    parent.seekChanged(0)
                case let .seeking(fraction): parent.seekChanged(fraction)
                case .lockSpeed: parent.lockSpeed()
                case nil: break
                }
            case .ended:
                if let fraction = holdDrag?.seekFraction(at: point, width: view.bounds.width) {
                    parent.seekEnded(fraction)
                } else if case .lockSpeed = holdDrag?.update(at: point, in: view.bounds) {
                    parent.lockSpeed()
                }
                parent.holdEnded()
                holdDrag = nil
            case .cancelled, .failed:
                if holdDrag?.seekFraction(at: point, width: view.bounds.width) != nil {
                    let cancel = parent.seekCancelled
                    Task { @MainActor in cancel() }
                }
                parent.holdEnded()
                holdDrag = nil
            default: break
            }
        }

        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let coordinateSpace = view.window ?? view
            let translation = gesture.translation(in: coordinateSpace)
            if let kind = landscapeDrag {
                handleLandscapeDrag(kind, gesture: gesture, in: coordinateSpace, width: view.bounds.width)
                return
            }
            if let direction = navigationDirection {
                switch gesture.state {
                case .began:
                    if direction == .left { parent.detailDragBegan(-translation.x) }
                case .changed:
                    if direction == .left { parent.detailDragChanged(-translation.x) }
                case .ended:
                    navigationDirection = nil
                    if direction == .left {
                        parent.detailDragEnded(-translation.x, -gesture.velocity(in: coordinateSpace).x)
                    } else if direction.completes(translation) {
                        parent.exitFullScreen()
                    }
                case .cancelled, .failed:
                    navigationDirection = nil
                    if direction == .left {
                        let cancel = parent.detailDragCancelled
                        Task { @MainActor in cancel() }
                    }
                default: break
                }
                return
            }
            guard paging else { return }
            switch gesture.state {
            case .began, .changed:
                lastPageSample = (gesture.velocity(in: coordinateSpace).y, ProcessInfo.processInfo.systemUptime)
                if gesture.state == .began { parent.dragBegan(translation.y) }
                else { parent.dragChanged(translation.y) }
            case .ended:
                paging = false
                let measured = gesture.velocity(in: coordinateSpace).y
                let velocity: CGFloat
                if let sample = lastPageSample, ProcessInfo.processInfo.systemUptime - sample.time < 0.10 {
                    velocity = measured == 0 ? sample.velocity : measured
                } else {
                    velocity = 0
                }
                lastPageSample = nil
                parent.dragEnded(translation.y, velocity)
            case .cancelled, .failed:
                paging = false
                lastPageSample = nil
                let cancel = parent.dragCancelled
                Task { @MainActor in cancel() }
            default: break
            }
        }

        private func handleLandscapeDrag(_ kind: LandscapeGestureKind, gesture: UIPanGestureRecognizer,
                                         in coordinateSpace: UIView, width: CGFloat) {
            let translation = gesture.translation(in: coordinateSpace)
            let fraction = translation.x / max(width, 1)
            switch gesture.state {
            case .began:
                if kind == .horizontalSeek {
                    gesture.setTranslation(.zero, in: coordinateSpace)
                    UISelectionFeedbackGenerator().selectionChanged()
                    parent.seekBegan()
                } else if kind != .switchEpisode {
                    gesture.setTranslation(.zero, in: coordinateSpace)
                    parent.landscapeVerticalBegan(kind)
                }
            case .changed:
                if kind == .horizontalSeek { parent.seekChanged(fraction) }
                else if kind != .switchEpisode { parent.landscapeVerticalChanged(kind, translation.y) }
            case .ended:
                landscapeDrag = nil
                switch kind {
                case .horizontalSeek: parent.seekEnded(fraction)
                case .switchEpisode: parent.landscapeEpisodeEnded(translation.y, gesture.velocity(in: coordinateSpace).y)
                case .brightness, .volume: parent.landscapeVerticalEnded()
                }
            case .cancelled, .failed:
                landscapeDrag = nil
                let cancel = kind == .horizontalSeek ? parent.seekCancelled : parent.landscapeVerticalCancelled
                if kind != .switchEpisode { Task { @MainActor in cancel() } }
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            navigationDirection = nil
            paging = false
            landscapeDrag = nil
            guard holdDrag == nil, pan.numberOfTouches <= 1 else { return false }
            let coordinateSpace = view.window ?? view
            let translation = pan.translation(in: coordinateSpace)
            let movement = translation == .zero ? pan.velocity(in: coordinateSpace) : translation
            if parent.landscape {
                let location = pan.location(in: coordinateSpace)
                let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
                let bounds = coordinateSpace.bounds
                let safe = coordinateSpace.safeAreaInsets
                if PlayerGestureRules.mayStartLandscapeDrag(
                    downX: Double(start.x), downY: Double(start.y), width: Double(bounds.width), height: Double(bounds.height),
                    leftEdge: Double(max(safe.left, 20)), rightEdge: Double(max(safe.right, 20)),
                    topEdge: Double(max(safe.top + 12, 44)), bottomEdge: Double(max(safe.bottom + 8, 32))
                ) {
                    let kind = PlayerGestureRules.resolveLandscapeGestureKind(
                        downX: Double(start.x), width: Double(bounds.width), dx: Double(movement.x),
                        dy: Double(movement.y), settings: parent.gestureSettings)
                    guard let kind, kind != .horizontalSeek || parent.canSeek else { return false }
                    landscapeDrag = kind
                    return true
                }
                navigationDirection = HorizontalSwipeDirection(movement: movement)
                return (start.x <= max(safe.left, 20) && navigationDirection == .right && parent.allowsRightSwipe)
                    || (start.x >= bounds.width - max(safe.right, 20) && navigationDirection == .left)
            }
            if abs(movement.y) > abs(movement.x) * 1.15 {
                paging = true
                return true
            }
            navigationDirection = HorizontalSwipeDirection(movement: movement)
            if navigationDirection == .right && !parent.allowsRightSwipe { return false }
            return navigationDirection != nil
        }
    }
}
