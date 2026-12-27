// The app that scripts/live-device and scripts/live-phone install and drive: a count, a button
// that adds to it, a field whose text the screen repeats, and a line that says which way the
// screen was last dragged. It prints one line and logs one line when it starts, so that a console
// capture has something to show.
import os
import SwiftUI

@main
struct Probe: App {
    init() {
        print("probe printed")
        Logger(subsystem: "dev.iosdevtools.probe", category: "start").notice("probe logged")
    }

    var body: some Scene {
        WindowGroup { Screen() }
    }
}

struct Screen: View {
    @State private var count = 0
    @State private var name = ""
    @State private var dragged = "Not dragged yet"

    var body: some View {
        VStack(spacing: 24) {
            Text("Count \(count)").accessibilityIdentifier("count")
            Button("Add one") { count += 1 }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("name")
            Text(name.isEmpty ? "No name yet" : "Hello, \(name)").accessibilityIdentifier("greeting")
            Text(dragged).accessibilityIdentifier("drag")
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { move in
            let across = abs(move.translation.width) > abs(move.translation.height)
            dragged = "Dragged " + (across ? (move.translation.width > 0 ? "right" : "left") : (move.translation.height > 0 ? "down" : "up"))
        })
    }
}
