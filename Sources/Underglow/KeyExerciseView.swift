// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UnderglowCore

/// Reads keys only while its own window is in front, and keeps only where each key is.
struct KeyExerciseView: View {
    @ObservedObject var model: AppModel
    var close: () -> Void = {}
    @State private var monitor: Any?

    var body: some View {
        VStack(spacing: 18) {
            if let exercise = model.exercise, !exercise.isDone {
                Text("Press the key that's lit").font(.title2.weight(.semibold))
                Text(model.exerciseNote ?? "If no key is lit, click the button below.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                ProgressView(value: Double(exercise.place), total: Double(KeyExercise.total)).padding(.horizontal, 30)
                Button { model.exerciseSkip() } label: { Text("No Key Is Lit").frame(maxWidth: 220) }.controlSize(.large)
                HStack {
                    Button("Go Back One") { model.exerciseBack() }.disabled(exercise.place == 0)
                    Button("Stop") { close() }
                }
            } else {
                Text("All done").font(.title2.weight(.semibold))
                Text("Underglow knows where \(model.keyMap.places.count) keys are.").foregroundStyle(.secondary)
                Button("Close") { close() }.controlSize(.large)
            }
        }
        .focusable(false)
        .frame(width: 380, height: 260)
        .onAppear {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
                MainActor.assumeIsolated { model.exerciseKey(event) }
                return nil // so Tab, Space or Command-Q can't do anything else here
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
