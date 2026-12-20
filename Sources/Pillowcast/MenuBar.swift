import AppKit
import SwiftUI

/// The moon in the menu bar: play, pause, snooze and the sleep timer, without finding the window in the dark.
struct MenuBarControls: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let player = PlayerRegistry.shared.current {
            Text(player.title.isEmpty ? "Now Playing" : player.title)
            if !player.subtitle.isEmpty { Text(player.subtitle) }
            if player.sleepTimer.isActive {
                Text(player.sleepTimer.mode == .countdown
                     ? "Sleep timer: \(player.sleepTimer.shortLabel) left"
                     : player.sleepTimer.endOfItemLabel)
            }

            Divider()

            Button(player.isPlaying ? "Pause" : "Play") { player.togglePlayPause() }
            Button("Back 10 Seconds") { player.skip(by: -10) }
            Button("Forward 30 Seconds") { player.skip(by: 30) }
            Button("Next Episode") { player.playNext() }
                .disabled(player.nextItem == nil)

            Divider()

            Menu("Sleep Timer") { SleepTimerMenuContent(timer: player.sleepTimer) }
            Button("Snooze: \(SleepTimer.snoozeMinutes) More Minutes") { player.snooze() }
            Toggle("Dim Screen", isOn: Binding(
                get: { player.isScreenDimmed },
                set: { _ in player.toggleScreenDimmed() }
            ))

            Divider()

            Button("Show Player") {
                NSApp.activate()
                player.window?.makeKeyAndOrderFront(nil)
            }
        } else {
            Text("Nothing playing")
            Button("Start Sleep Mix") {
                NSApp.activate()
                openWindow(value: PlayRequest.sleepMix(minutes: SleepMix.shared.minutes))
            }
            .disabled(SleepMix.shared.shows.isEmpty)
        }

        Divider()

        Button("Open Pillowcast") {
            NSApp.activate()
            if let main = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
                main.makeKeyAndOrderFront(nil)
            } else {
                openWindow(id: "main")
            }
        }
        Button("Quit Pillowcast") { NSApp.terminate(nil) }
    }
}
