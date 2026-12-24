import AVFoundation
import AppKit
import CoreImage
import SwiftUI

// MARK: - Window

struct PlayerWindowView: View {
    let request: PlayRequest
    @Environment(AppModel.self) private var app
    @ViewState private var controller = PlayerController()
    @ViewState private var controlsVisible = true
    @ViewState private var hoveringControls = false
    @ViewState private var mouseInside = false
    @ViewState private var hideTask: Task<Void, Never>?
    /// A menu opened from the controls: they stay put under it, though the mouse has left them.
    @ViewState private var menuOpen = false

    private var showChrome: Bool {
        controlsVisible || menuOpen || !controller.isPlaying || controller.errorMessage != nil
    }

    var body: some View {
        ZStack {
            Color.black

            PlayerLayerView(controller: controller)

            // "Dim Screen": the picture goes dark while the sound plays on.
            if controller.isScreenDimmed {
                Color.black
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // Clicks on the picture: one toggles play, two toggles full screen. Dragging moves the window.
            // A click acts at once instead of waiting to see if another follows; the second one undoes it.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { controller.toggleFullScreen() }
                .simultaneousGesture(TapGesture().onEnded { controller.togglePlayPause(); poke() })
                .gesture(WindowDragGesture())

            if controller.isBuffering, controller.errorMessage == nil, !controller.isPiPActive {
                ProgressView()
                    .controlSize(.large)
                    .allowsHitTesting(false)
            }

            if controller.isPiPActive { PiPPlaceholder(controller: controller) }

            if controller.isMiniPlayer {
                MiniPlayerOverlay(controller: controller, visible: showChrome)
            } else {
                PlayerOverlay(controller: controller, visible: showChrome, hovering: $hoveringControls)
            }

            SleepBanners(controller: controller)

            if let toast = controller.toast {
                Text(toast)
                    .font(controller.isMiniPlayer ? .caption.weight(.medium) : .callout.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .environment(\.colorScheme, .dark)
                    .foregroundStyle(.white)
                    .frame(maxWidth: controller.isMiniPlayer ? 300 : 460)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, controller.isMiniPlayer ? 30 : (showChrome ? 150 : 40))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }

            SkipMarkerButton(controller: controller, compact: controller.isMiniPlayer)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, controller.isMiniPlayer ? 10 : 28)
                .padding(.bottom, controller.isMiniPlayer ? 22 : (showChrome ? 150 : 28))

            if !controller.isMiniPlayer, controller.upNextSecondsLeft != nil, let next = controller.nextItem {
                UpNextCard(controller: controller, next: next)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 28)
                    .padding(.bottom, showChrome ? 150 : 28)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if let message = controller.errorMessage {
                PlaybackErrorCard(message: message, retry: controller.retry) { controller.window?.performClose(nil) }
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.25), value: controller.upNextSecondsLeft != nil)
        .animation(.easeInOut(duration: 0.2), value: controller.activeMarker)
        .animation(Theme.spring, value: controller.toast)
        .animation(.easeInOut(duration: 0.6), value: controller.isScreenDimmed)
        .background(WindowAccessor { controller.bind(window: $0) })
        .onContinuousHover { phase in
            switch phase {
            case .active:
                mouseInside = true
                poke()
            case .ended:
                mouseInside = false
                if controller.isPlaying, !hoveringControls, !menuOpen {
                    withAnimation(.easeOut(duration: 0.3)) { controlsVisible = false }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            menuOpen = controlsVisible
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            guard menuOpen else { return }
            menuOpen = false
            poke()
        }
        .onChange(of: showChrome) { _, visible in controller.setWindowChromeVisible(visible) }
        .task {
            controller.onClose = { [app] in app.playbackDidEnd() }
            controller.serverLookup = { [app] id in app.server(id: id) }
            controller.freshServer = { [app] id in await app.freshServer(id) }
            await controller.load(request, server: app.server(id: request.serverID))
            poke()
        }
        .focusedSceneValue(\.player, controller)
        .sheet(isPresented: Binding(get: { controller.showsShortcuts }, set: { controller.showsShortcuts = $0 })) {
            PlayerShortcutsSheet { controller.showsShortcuts = false }
        }
        .handlesExternalEvents(preferring: [], allowing: [])
        .navigationTitle(controller.title.isEmpty ? "Pillowcast" : controller.title)
        .frame(
            minWidth: controller.isMiniPlayer ? 240 : 560,
            minHeight: controller.isMiniPlayer ? 135 : 315
        )
    }

    /// Shows the controls, then hides them (and the cursor) after three idle seconds of playback.
    private func poke() {
        if !controlsVisible { withAnimation(.easeOut(duration: 0.2)) { controlsVisible = true } }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, controller.isPlaying, !hoveringControls, !menuOpen else { return }
            withAnimation(.easeOut(duration: 0.4)) { controlsVisible = false }
            if mouseInside { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }
}

// MARK: - Video surface

final class PlayerLayerNSView: NSView {
    let playerLayer = AVPlayerLayer()
    /// Multiplied over the picture to dim and warm it as the sleep timer runs out (the bedtime look).
    let bedtimeLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        bedtimeLayer.compositingFilter = CIFilter(name: "CIMultiplyBlendMode")
        bedtimeLayer.backgroundColor = NSColor.white.cgColor
        bedtimeLayer.isHidden = true
        bedtimeLayer.zPosition = 10
        playerLayer.addSublayer(bedtimeLayer)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitBedtimeLayer()
    }

    override func layout() {
        super.layout()
        fitBedtimeLayer()
    }

    private func fitBedtimeLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bedtimeLayer.frame = bounds
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func makeBackingLayer() -> CALayer { playerLayer }

    /// Clicks pass through to the SwiftUI layer above.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct PlayerLayerView: NSViewRepresentable {
    let controller: PlayerController

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        controller.attach(view.playerLayer)
        controller.bedtimeLayer = view.bedtimeLayer
        return view
    }

    func updateNSView(_ nsView: PlayerLayerNSView, context: Context) {}
}

/// Hands the hosting NSWindow to a closure once the view is in a window.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowTrackingView {
        let view = WindowTrackingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: WindowTrackingView, context: Context) {
        if let window = nsView.window { onWindow(window) }
    }

    final class WindowTrackingView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}

// MARK: - Overlay

struct PlayerOverlay: View {
    let controller: PlayerController
    let visible: Bool
    @Binding var hovering: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 130)
                    .allowsHitTesting(false)
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(controller.title)
                            .font(.headline)
                            .lineLimit(1)
                        if !controller.subtitle.isEmpty {
                            Text(controller.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.7))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 12)
                    PrivatePill(controller: controller)
                    if controller.sleepTimer.isActive {
                        SleepPill(timer: controller.sleepTimer)
                    }
                }
                .padding(.leading, 86)
                .padding(.trailing, 20)
                .padding(.top, 9)
            }

            Spacer(minLength: 0)

            ZStack(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 170)
                    .allowsHitTesting(false)
                ControlBar(controller: controller)
                    .frame(maxWidth: 940)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
                    .onHover { hovering = $0 }
            }
        }
        .foregroundStyle(.white)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .animation(.easeInOut(duration: 0.25), value: visible)
    }
}

struct ControlBar: View {
    @Bindable var controller: PlayerController

    private var volumeIcon: String {
        if controller.isMuted || controller.volume == 0 { return "speaker.slash.fill" }
        if controller.volume < 0.34 { return "speaker.wave.1.fill" }
        if controller.volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var body: some View {
        VStack(spacing: 10) {
            TimeRow(controller: controller)

            HStack(spacing: 14) {
                HStack(spacing: 8) {
                    Button { controller.isMuted.toggle() } label: {
                        Image(systemName: volumeIcon).frame(width: 22)
                    }
                    .help(controller.isMuted ? "Unmute (M)" : "Mute (M)")
                    .accessibilityLabel(controller.isMuted ? "Unmute" : "Mute")
                    Slider(value: $controller.volume, in: 0...1)
                        .controlSize(.mini)
                        .frame(minWidth: 36, maxWidth: 90)
                        .accessibilityLabel("Volume")
                        .accessibilityValue("\(Int((controller.volume * 100).rounded())) percent")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 24) {
                    Button { controller.skip(by: -10) } label: {
                        Image(systemName: "gobackward.10").font(.title2)
                    }
                    .help("Back 10 seconds (←)")
                    .accessibilityLabel("Back 10 seconds")
                    Button { controller.togglePlayPause() } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30))
                            .contentTransition(.symbolEffect(.replace.downUp))
                            .frame(width: 36)
                    }
                    .help("Play/Pause (Space)")
                    .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
                    Button { controller.skip(by: 30) } label: {
                        Image(systemName: "goforward.30").font(.title2)
                    }
                    .help("Forward 30 seconds (→)")
                    .accessibilityLabel("Forward 30 seconds")
                }

                HStack(spacing: 16) {
                    if controller.nextItem != nil {
                        Button { controller.playNext() } label: { Image(systemName: "forward.end.fill") }
                            .help("Next episode (⌘→)")
                            .accessibilityLabel("Next episode")
                    }
                    SpeedMenu(controller: controller)
                    TracksMenu(controller: controller)
                    SleepTimerMenu(timer: controller.sleepTimer)
                    Button { controller.toggleKeepOnTop() } label: {
                        Image(systemName: controller.keepOnTop ? "pin.fill" : "pin")
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(controller.keepOnTop ? Theme.accent : .white)
                    }
                    .help(controller.keepOnTop ? "Keep on Top is on (⌃⌘T)" : "Keep on Top: stay above other windows (⌃⌘T)")
                    .accessibilityLabel("Keep on Top")
                    .accessibilityValue(controller.keepOnTop ? "On" : "Off")
                    Button { controller.toggleMiniPlayer() } label: {
                        Image(systemName: "rectangle.inset.bottomright.filled")
                    }
                    .help("Mini Player: a small window that stays on top (⇧⌘M)")
                    .accessibilityLabel("Mini Player")
                    Button { controller.togglePictureInPicture() } label: {
                        Image(systemName: controller.isPiPActive ? "pip.exit" : "pip.enter")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .disabled(!controller.isPiPPossible && !controller.isPiPActive)
                    .help("Picture in Picture (⌥⌘P)")
                    .accessibilityLabel(controller.isPiPActive ? "Exit Picture in Picture" : "Picture in Picture")
                    Button { controller.toggleFullScreen() } label: {
                        Image(systemName: controller.isFullScreen
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.up.left.and.arrow.down.right")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .help("Full Screen (F)")
                    .accessibilityLabel(controller.isFullScreen ? "Exit Full Screen" : "Full Screen")
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.title3)
            .buttonStyle(PlayerIconButtonStyle())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        // A dark tint under the blur keeps white icons readable over bright scenes.
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(0.1))
        )
        .environment(\.colorScheme, .dark)
    }
}

/// The times around the scrubber. A view of its own, so the moving clock doesn't redraw the buttons and menus.
private struct TimeRow: View {
    let controller: PlayerController

    var body: some View {
        HStack(spacing: 12) {
            Text(formatTime(controller.currentTime))
                .frame(minWidth: 52, alignment: .trailing)
            Scrubber(controller: controller)
            Text("-" + formatTime(max(0, controller.duration - controller.currentTime)))
                .frame(minWidth: 52, alignment: .leading)
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.white.opacity(0.75))
    }
}

struct PlayerIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        @ViewState private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(.white.opacity(isEnabled ? (hovering ? 1 : 0.85) : 0.3))
                .shadow(color: Theme.accent.opacity(hovering && isEnabled ? 0.7 : 0), radius: 8)
                .scaleEffect(configuration.isPressed ? 0.86 : (hovering && isEnabled ? 1.12 : 1))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(Theme.hoverSpring, value: hovering)
                .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
        }
    }
}

// MARK: - Scrubber

struct Scrubber: View {
    let controller: PlayerController
    @ViewState private var dragValue: Double?
    @ViewState private var hoverX: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let duration = max(controller.duration, 0.001)
            let shown = dragValue ?? controller.currentTime
            let fraction = min(max(shown / duration, 0), 1)
            let active = dragValue != nil || hoverX != nil

            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(Theme.accent).frame(width: width * fraction)
                Circle()
                    .fill(.white)
                    .frame(width: 13, height: 13)
                    .shadow(radius: 2)
                    .offset(x: width * fraction - 6.5)
                    .opacity(active ? 1 : 0)
            }
            .frame(height: active ? 6 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                // Hovering or dragging shows the time there, with a preview frame when the server made them.
                if let pointX = dragValue.map({ CGFloat($0 / duration) * width }) ?? hoverX, controller.duration > 0 {
                    let time = Double(pointX / width) * controller.duration
                    let preview = controller.previews?.image(at: time)
                    let cardWidth: CGFloat = preview == nil ? 52 : 200
                    VStack(spacing: 5) {
                        if let preview {
                            Image(nsImage: preview)
                                .resizable()
                                .aspectRatio(16 / 9, contentMode: .fill)
                                .frame(width: cardWidth, height: cardWidth * 9 / 16)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(.white.opacity(0.35))
                                )
                                .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
                        }
                        Text(formatTime(time))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.75), in: Capsule())
                    }
                    .fixedSize()
                    .frame(width: cardWidth)
                    .offset(
                        x: min(max(pointX - cardWidth / 2, 0), width - cardWidth),
                        y: preview == nil ? -24 : -(cardWidth * 9 / 16) - 30
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        controller.isScrubbing = true
                        dragValue = Double(min(max(value.location.x / width, 0), 1)) * controller.duration
                    }
                    .onEnded { value in
                        let target = Double(min(max(value.location.x / width, 0), 1)) * controller.duration
                        controller.seek(to: target, exactly: false)
                        controller.isScrubbing = false
                        dragValue = nil
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoverX = min(max(point.x, 0), width)
                case .ended: hoverX = nil
                }
            }
            .animation(.easeOut(duration: 0.12), value: active)
        }
        .frame(height: 18)
        .disabled(controller.duration <= 0)
        // VoiceOver: "Position, 12:04 of 42:10"; swipe up or down to move 30 seconds.
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(formatTime(controller.currentTime)) of \(formatTime(controller.duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: controller.skip(by: 30)
            case .decrement: controller.skip(by: -10)
            @unknown default: break
            }
        }
    }
}

// MARK: - Menus

enum SleepChoice: Hashable {
    case off
    case minutes(Int)
    case endOfItem
    case afterMore(Int)
}

/// The sleep-timer options, shared by the player's button and the Playback menu.
struct SleepTimerMenuContent: View {
    @Bindable var timer: SleepTimer
    @AppStorage(Prefs.bedtimeLook) private var bedtimeLook = true
    @AppStorage(Prefs.stillWatching) private var stillWatching = 60

    private var choice: Binding<SleepChoice> {
        Binding(
            get: {
                switch timer.mode {
                case .off: .off
                case .endOfItem: timer.itemsLeft == 0 ? .endOfItem : .afterMore(timer.itemsLeft)
                case .countdown: .minutes(timer.chosenMinutes ?? 0)
                }
            },
            set: { newValue in
                switch newValue {
                case .off: timer.cancel()
                case .endOfItem: timer.startEndOfItem()
                case .afterMore(let more): timer.startEndOfItem(more: more)
                case .minutes(let minutes): timer.start(minutes: minutes)
                }
            }
        )
    }

    var body: some View {
        Picker("Sleep Timer", selection: choice) {
            Text("Off").tag(SleepChoice.off)
            ForEach(SleepTimer.presets, id: \.self) { minutes in
                Text(SleepTimer.presetTitle(minutes)).tag(SleepChoice.minutes(minutes))
            }
            Divider()
            Text("When This Video Ends").tag(SleepChoice.endOfItem)
            ForEach(1...3, id: \.self) { more in
                Text(more == 1 ? "After 1 More Episode" : "After \(more) More Episodes").tag(SleepChoice.afterMore(more))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()

        if timer.mode == .countdown {
            Divider()
            Button("Add \(SleepTimer.snoozeMinutes) Minutes") { timer.extend(minutes: SleepTimer.snoozeMinutes) }
        }

        Divider()
        Toggle("Fade Out Audio", isOn: $timer.fadeOut)
        Toggle("Dim and Warm the Picture", isOn: $bedtimeLook)
        Picker("Ask “Still Watching?”", selection: $stillWatching) {
            ForEach(StillWatching.choices, id: \.self) { Text(StillWatching.title($0)).tag($0) }
        }
        Picker("When the Timer Ends", selection: $timer.endAction) {
            ForEach(SleepTimer.EndAction.allCases) { action in
                Text(action.title).tag(action)
            }
        }
    }
}

struct SleepTimerMenu: View {
    let timer: SleepTimer

    var body: some View {
        HStack(spacing: 5) {
            Menu {
                SleepTimerMenuContent(timer: timer)
            } label: {
                Image(systemName: timer.isActive ? "moon.zzz.fill" : "moon.zzz")
                    .foregroundStyle(timer.isActive ? Theme.accent : .white.opacity(0.85))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Sleep Timer")
            .accessibilityLabel("Sleep Timer")
            .accessibilityValue(timer.isActive ? "On" : "Off")
            if timer.mode == .countdown { SleepCountdown(timer: timer) }
        }
    }
}

/// The time left, beside the menu rather than in its label: every change to a label rebuilds the menu,
/// and it flickers when that happens while it's open.
private struct SleepCountdown: View {
    let timer: SleepTimer

    var body: some View {
        Text(timer.shortLabel)
            .font(.callout.monospacedDigit())
            .foregroundStyle(Theme.accent)
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("\(timer.shortLabel) left")
    }
}

struct TracksMenu: View {
    let controller: PlayerController

    var body: some View {
        Menu {
            if !controller.audioStreams.isEmpty {
                Section("Audio") {
                    Picker("Audio", selection: Binding(
                        get: { controller.selectedAudioID ?? -1 },
                        set: { controller.selectAudio($0) }
                    )) {
                        ForEach(controller.audioStreams) { stream in
                            Text(stream.label).tag(stream.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            Section("Subtitles") {
                Picker("Subtitles", selection: Binding(
                    get: { controller.selectedSubtitleID ?? -1 },
                    set: { controller.selectSubtitle($0 == -1 ? nil : $0) }
                )) {
                    Text("Off").tag(-1)
                    ForEach(controller.subtitleStreams) { stream in
                        Text(stream.label).tag(stream.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            Image(systemName: "captions.bubble")
                .foregroundStyle(.white.opacity(controller.item == nil ? 0.3 : 0.85))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(controller.item == nil)
        .help("Audio & Subtitles")
        .accessibilityLabel("Audio and Subtitles")
    }
}

// MARK: - Badges, banners and cards

struct SleepPill: View {
    let timer: SleepTimer

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.zzz.fill")
            Text(timer.mode == .endOfItem ? timer.endOfItemLabel : timer.shortLabel)
                .monospacedDigit()
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(Theme.accent)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.45), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.35)))
    }
}

/// "Still watching?", the last-minute warning and the "paused by sleep timer" card. Shown even when controls are hidden.
struct SleepBanners: View {
    let controller: PlayerController

    var body: some View {
        let timer = controller.sleepTimer
        let compact = controller.isMiniPlayer
        let lastMinute = timer.mode == .countdown && TimeInterval(timer.secondsLeft) <= SleepTimer.fadeDuration
        ZStack {
            if let left = controller.stillWatchingLeft {
                StillWatchingCard(controller: controller, secondsLeft: left, compact: compact)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, compact ? 10 : 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if lastMinute {
                HStack(spacing: 12) {
                    Image(systemName: "moon.zzz.fill").foregroundStyle(Theme.accent)
                    Text("Pausing in \(formatTime(TimeInterval(timer.secondsLeft)))")
                        .monospacedDigit()
                    Button("+\(SleepTimer.snoozeMinutes) min") { timer.extend(minutes: SleepTimer.snoozeMinutes) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    if !compact {
                        Button("Cancel") { timer.cancel() }
                            .controlSize(.small)
                    }
                }
                .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
                .padding(.horizontal, compact ? 12 : 16)
                .padding(.vertical, compact ? 7 : 10)
                .background(.ultraThinMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, compact ? 10 : 60)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if controller.pausedBySleepTimer, !controller.isPlaying {
                pausedCard(compact: compact)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .foregroundStyle(.white)
        .animation(.easeInOut(duration: 0.3), value: lastMinute)
        .animation(Theme.spring, value: controller.stillWatchingLeft != nil)
        .animation(.easeInOut(duration: 0.3), value: controller.pausedBySleepTimer)
    }

    private func pausedCard(compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 12) {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: compact ? 22 : 40))
                .foregroundStyle(Theme.accent)
                .symbolEffect(.breathe)
            Text("Paused by the sleep timer")
                .font(compact ? .callout.weight(.semibold) : .title3.weight(.semibold))
            if !compact {
                Text(controller.isPrivate ? "Good night." : "Good night. Your place is saved.")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if controller.lastDoze != nil {
                    Button { controller.returnToDoze() } label: {
                        Label(compact ? "Rewind" : "Where I Dozed Off", systemImage: "arrow.uturn.backward")
                    }
                    .help(dozeLine)
                }
                Button { controller.play() } label: {
                    Label(compact ? "Play" : "Keep Watching", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                Button { controller.snooze() } label: {
                    Label("+\(SleepTimer.snoozeMinutes) min", systemImage: "moon.zzz")
                }
                .help("Play on, and pause again in \(SleepTimer.snoozeMinutes) minutes")
            }
            .controlSize(compact ? .small : .large)
            .padding(.top, compact ? 0 : 4)
            if !compact, controller.lastDoze != nil {
                Text(dozeLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
        }
        .padding(compact ? 14 : 28)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: compact ? 14 : 20, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private var dozeLine: String {
        guard let doze = controller.lastDoze else { return "" }
        let place = [doze.item.code, formatTime(doze.position)].compactMap { $0 }.joined(separator: " at ")
        var line = "You were last awake around \(place)."
        if !doze.sleptThrough.isEmpty {
            let summary = doze.sleptSummary
            line += " " + summary.prefix(1).uppercased() + summary.dropFirst() + " played while you slept."
        }
        return line
    }
}

/// The quiet "Still watching?" question before the player fades out and pauses.
struct StillWatchingCard: View {
    let controller: PlayerController
    let secondsLeft: Int
    let compact: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "moon.zzz.fill")
                .foregroundStyle(Theme.accent)
                .symbolEffect(.pulse)
            VStack(alignment: .leading, spacing: 1) {
                Text(compact ? "Still watching? \(secondsLeft)s" : "Still watching?")
                    .font(compact ? .caption.weight(.semibold) : .callout.weight(.semibold))
                    .monospacedDigit()
                if !compact {
                    Text("Pausing in \(secondsLeft)s. Move the mouse to keep going.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                }
            }
            Button(compact ? "Yes" : "I'm Still Here") { controller.noteActivity() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, compact ? 12 : 16)
        .padding(.vertical, compact ? 7 : 10)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .animation(.default, value: secondsLeft)
    }
}

/// Private viewing: on, it's a pill; off, a quiet eye you can click.
struct PrivatePill: View {
    let controller: PlayerController

    var body: some View {
        Button { controller.togglePrivate() } label: {
            HStack(spacing: 6) {
                Image(systemName: controller.isPrivate ? "eye.slash.fill" : "eye")
                    .contentTransition(.symbolEffect(.replace))
                if controller.isPrivate {
                    Text(controller.isSleepMix ? "Sleep Mix · Private" : "Private")
                        .transition(.opacity)
                }
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(controller.isPrivate ? Theme.accent : .white.opacity(0.65))
            .padding(.horizontal, controller.isPrivate ? 12 : 8)
            .padding(.vertical, 6)
            .background(.black.opacity(controller.isPrivate ? 0.45 : 0.25), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.accent.opacity(controller.isPrivate ? 0.35 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(controller.isSleepMix)
        .help(controller.isPrivate
            ? "Private viewing is on: watch history and Continue Watching won't change (⌃⌘P)"
            : "Private viewing: play without updating watch history (⌃⌘P)")
        .animation(Theme.spring, value: controller.isPrivate)
    }
}

/// The mini player's see-through and click-through options.
struct MiniWindowMenu: View {
    let controller: PlayerController

    var body: some View {
        Menu {
            Section("Opacity") {
                Picker("Opacity", selection: Binding(
                    get: { controller.miniOpacity },
                    set: { controller.miniOpacity = $0 }
                )) {
                    ForEach(PlayerController.miniOpacities, id: \.self) { Text(opacityTitle($0)).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            Toggle("Click-Through (⌃⌘L)", isOn: Binding(
                get: { controller.isClickThrough },
                set: { controller.setClickThrough($0) }
            ))
        } label: {
            Image(systemName: "circle.lefthalf.filled")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("See-through and click-through")
        .accessibilityLabel("See-through and click-through")
    }
}

/// "Solid", "70% Opacity".
func opacityTitle(_ value: Double) -> String {
    value >= 1 ? "Solid" : "\(Int((value * 100).rounded()))% Opacity"
}

struct UpNextCard: View {
    let controller: PlayerController
    let next: PlexItem
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 14) {
            Color.clear
                .frame(width: 144, height: 81)
                .overlay { RemoteImage(url: app.server(for: next)?.imageURL(next.landscapePath, width: 288, height: 162)) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("Up Next in \(controller.upNextSecondsLeft ?? 0)s")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Text(next.title).font(.headline).lineLimit(2)
                if let code = next.episodeCode {
                    Text(code).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button("Play Now") { controller.playNext() }
                        .buttonStyle(.borderedProminent)
                    Button("Cancel") { controller.cancelUpNext() }
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
            .frame(width: 200, alignment: .leading)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }
}

func speedLabel(_ value: Float) -> String {
    String(format: "%g×", Double(value))
}

struct SpeedMenu: View {
    let controller: PlayerController

    var body: some View {
        Menu {
            Picker("Playback Speed", selection: Binding(
                get: { controller.speed },
                set: { controller.setSpeed($0) }
            )) {
                ForEach(PlayerController.speeds, id: \.self) { value in
                    Text(value == 1 ? "Normal (1×)" : speedLabel(value)).tag(value)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(speedLabel(controller.speed))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(controller.speed == 1 ? Color.white.opacity(0.85) : Theme.accent)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback Speed ([ slower, ] faster)")
        .accessibilityLabel("Playback Speed")
        .accessibilityValue(speedLabel(controller.speed))
    }
}

/// "Skip Intro" / "Skip Credits" / "Next Episode", shown while the playhead is inside a marker.
struct SkipMarkerButton: View {
    let controller: PlayerController
    let compact: Bool

    var body: some View {
        if let label = controller.skipMarkerLabel {
            Button { controller.skipMarker() } label: {
                HStack(spacing: 7) {
                    Text(label)
                    Image(systemName: controller.markerSkipsToNextEpisode ? "forward.end.fill" : "forward.fill")
                }
                .font(compact ? .callout.weight(.semibold) : .title3.weight(.semibold))
                .padding(.horizontal, compact ? 12 : 20)
                .padding(.vertical, compact ? 6 : 11)
                .background(.black.opacity(0.55), in: Capsule())
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.35)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .help("\(label) (S)")
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
        }
    }
}

/// The controls for the small always-on-top window: shown on hover, over the picture.
struct MiniPlayerOverlay: View {
    let controller: PlayerController
    let visible: Bool

    private var progress: Double {
        controller.duration > 0 ? min(1, max(0, controller.currentTime / controller.duration)) : 0
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.6), .black.opacity(0.2), .black.opacity(0.7)],
                startPoint: .top, endPoint: .bottom
            )
            .allowsHitTesting(false)

            HStack(spacing: 26) {
                Button { controller.skip(by: -10) } label: {
                    Image(systemName: "gobackward.10").font(.title2)
                }
                .help("Back 10 seconds")
                .accessibilityLabel("Back 10 seconds")
                Button { controller.togglePlayPause() } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 28))
                        .contentTransition(.symbolEffect(.replace.downUp))
                        .frame(width: 32)
                }
                .help("Play/Pause")
                .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
                Button { controller.skip(by: 30) } label: {
                    Image(systemName: "goforward.30").font(.title2)
                }
                .help("Forward 30 seconds")
                .accessibilityLabel("Forward 30 seconds")
            }

            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Spacer()
                    MiniWindowMenu(controller: controller)
                    Button { controller.exitMiniPlayer() } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .help("Back to the full player (⇧⌘M)")
                    .accessibilityLabel("Back to the full player")
                }
                .padding(.top, 8)
                .padding(.trailing, 10)

                Spacer(minLength: 0)

                VStack(alignment: .leading, spacing: 6) {
                    if let seconds = controller.upNextSecondsLeft {
                        HStack(spacing: 8) {
                            Text("Next episode in \(seconds)s")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                            Button("Cancel") { controller.cancelUpNext() }
                                .font(.caption)
                        }
                    } else {
                        Text(controller.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    GeometryReader { geo in
                        Capsule()
                            .fill(.white.opacity(0.25))
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(Theme.accent)
                                    .frame(width: geo.size.width * progress)
                            }
                    }
                    .frame(height: 3)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .buttonStyle(PlayerIconButtonStyle())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .animation(.easeInOut(duration: 0.25), value: visible)
    }
}

struct PiPPlaceholder: View {
    let controller: PlayerController

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "pip")
                .font(.system(size: 44, weight: .light))
            Text("Playing in Picture in Picture")
                .font(.title3.weight(.medium))
            Button("Bring Video Back") { controller.togglePictureInPicture() }
                .controlSize(.large)
        }
        .foregroundStyle(.white.opacity(0.85))
    }
}

struct PlaybackErrorCard: View {
    let message: String
    let retry: (() -> Void)?
    let close: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.yellow)
            Text("This video couldn't be played")
                .font(.title3.weight(.semibold))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 10) {
                if let retry { Button("Try Again", action: retry).buttonStyle(.borderedProminent) }
                Button("Close", action: close)
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(28)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }
}

// MARK: - Playback menu (menu bar)

struct PlayerFocusKey: FocusedValueKey {
    typealias Value = PlayerController
}

extension FocusedValues {
    var player: PlayerController? {
        get { self[PlayerFocusKey.self] }
        set { self[PlayerFocusKey.self] = newValue }
    }
}

struct PlaybackCommands: Commands {
    @FocusedValue(\.player) private var player
    @AppStorage(Prefs.autoSkipIntro) private var autoSkipIntro = true
    @AppStorage(Prefs.autoSkipCredits) private var autoSkipCredits = true

    var body: some Commands {
        CommandMenu("Playback") {
            Button("Play/Pause") { player?.togglePlayPause() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(player == nil)
            Button("Back 10 Seconds") { player?.skip(by: -10) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(player == nil)
            Button("Forward 30 Seconds") { player?.skip(by: 30) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(player == nil)
            Button("Next Episode") { player?.playNext() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(player?.nextItem == nil)
            Button(player?.skipMarkerLabel ?? "Skip Intro") { player?.skipMarker() }
                .keyboardShortcut("s", modifiers: [])
                .disabled(player?.activeMarker == nil)

            Divider()

            Button("Faster") { player?.changeSpeed(by: 1) }
                .keyboardShortcut("]", modifiers: [])
                .disabled(player == nil || player?.speed == PlayerController.speeds.last)
            Button("Slower") { player?.changeSpeed(by: -1) }
                .keyboardShortcut("[", modifiers: [])
                .disabled(player == nil || player?.speed == PlayerController.speeds.first)
            Button("Normal Speed") { player?.setSpeed(1) }
                .keyboardShortcut("\\", modifiers: [])
                .disabled(player == nil || player?.speed == 1)

            Divider()

            Button("Volume Up") { player?.changeVolume(by: 0.1) }
                .keyboardShortcut(.upArrow, modifiers: [])
                .disabled(player == nil)
            Button("Volume Down") { player?.changeVolume(by: -0.1) }
                .keyboardShortcut(.downArrow, modifiers: [])
                .disabled(player == nil)
            Button("Mute") { player?.isMuted.toggle() }
                .keyboardShortcut("m", modifiers: [])
                .disabled(player == nil)
            Toggle("Dim Screen", isOn: Binding(
                get: { player?.isScreenDimmed ?? false },
                set: { _ in player?.toggleScreenDimmed() }
            ))
            .keyboardShortcut("d", modifiers: [])
            .disabled(player == nil)

            Divider()

            Button("Picture in Picture") { player?.togglePictureInPicture() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(player == nil)
            Button("Full Screen") { player?.toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [])
                .disabled(player == nil)
            Button(player?.isMiniPlayer == true ? "Exit Mini Player" : "Mini Player") { player?.toggleMiniPlayer() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(player == nil)
            Button(player?.isMiniPlayer == true ? "Exit Mini Player" : "Exit Full Screen") { player?.exitFullScreen() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(player?.isFullScreen != true && player?.isMiniPlayer != true)
            Toggle("Keep on Top", isOn: Binding(
                get: { player?.keepOnTop ?? false },
                set: { _ in player?.toggleKeepOnTop() }
            ))
            .keyboardShortcut("t", modifiers: [.command, .control])
            .disabled(player == nil)
            // Not tied to the focused window: a click-through mini player can't be focused.
            Button("Click-Through Mini Player On/Off") { PlayerRegistry.shared.toggleClickThrough(preferring: player) }
                .keyboardShortcut("l", modifiers: [.command, .control])
            Toggle("Private Viewing", isOn: Binding(
                get: { player?.isPrivate ?? false },
                set: { _ in player?.togglePrivate() }
            ))
            .keyboardShortcut("p", modifiers: [.command, .control])
            .disabled(player == nil || player?.isSleepMix == true)
            Button("Never Play This Episode in the Sleep Mix") { player?.neverPlayInMix() }
                .disabled(player?.isSleepMix != true || player?.item?.type != "episode")

            Divider()

            if let player {
                Menu("Sleep Timer") { SleepTimerMenuContent(timer: player.sleepTimer) }
                Button("Snooze: \(SleepTimer.snoozeMinutes) More Minutes") { player.snooze() }
                    .keyboardShortcut("z", modifiers: [])
                Toggle("Autoplay Next Episode", isOn: Binding(
                    get: { player.autoplayNext },
                    set: { player.autoplayNext = $0 }
                ))
                Toggle("Skip Intros Automatically", isOn: $autoSkipIntro)
                Toggle("Skip Credits Automatically", isOn: $autoSkipCredits)
            } else {
                Menu("Sleep Timer") {}.disabled(true)
                Toggle("Autoplay Next Episode", isOn: .constant(false)).disabled(true)
            }

            Divider()

            Button("Keyboard Shortcuts") { player?.showsShortcuts.toggle() }
                .keyboardShortcut("?", modifiers: [])
                .disabled(player == nil)
        }
    }
}

/// The player's keys at a glance (?).
struct PlayerShortcutsSheet: View {
    let done: () -> Void

    static let groups: [(String, [(keys: String, action: String)])] = [
        ("Playing", [
            ("Space", "Play or pause"),
            ("← / →", "Back 10 seconds / forward 30 seconds"),
            ("⌘→", "Next episode"),
            ("S", "Skip the intro or credits"),
            ("[ / ] / \\", "Slower / faster / normal speed"),
            ("↑ / ↓ / M", "Volume up / down / mute"),
        ]),
        ("Bedtime", [
            ("Z", "Snooze: 15 more minutes on the sleep timer"),
            ("D", "Dim the screen; the sound plays on"),
            ("⌃⌘P", "Private viewing"),
        ]),
        ("Window", [
            ("F / Esc", "Full screen / leave it"),
            ("⇧⌘M", "Mini player"),
            ("⌥⌘P", "Picture in Picture"),
            ("⌃⌘T", "Keep on top"),
            ("⌃⌘L", "Click-through mini player"),
            ("?", "This list"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard Shortcuts")
                .font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                ForEach(Self.groups, id: \.0) { title, rows in
                    GridRow {
                        Text(title.uppercased())
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.accent)
                            .padding(.top, 8)
                            .gridCellColumns(2)
                    }
                    ForEach(rows, id: \.keys) { row in
                        GridRow {
                            Text(row.keys)
                                .font(.callout.monospaced().weight(.semibold))
                                .gridColumnAlignment(.trailing)
                            Text(row.action)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}
