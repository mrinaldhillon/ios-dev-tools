// The app that scripts/live-device and scripts/live-phone install and drive: a count, a button
// that adds to it, a field whose text the screen repeats, and a line that says which way the
// screen was last dragged. "More" opens a sheet with a long list: a text that changes after three
// seconds, a switch, a slider, a wheel, a field that holds text, a row that scrolls sideways, a
// box that grows under two fingers, rows that can be moved, a stepper, a clock time, and eighty more. "Unlock" asks for a
// face, "Traps" opens the screen of what a tool can take for something else, "Plain" opens a scroll view that is no list, with a low row of chips in it and a text that
// changes by itself, "Far below" lies under the screen's edge in nothing that scrolls, and "Notify me" for leave to send notifications. It prints one line and
// logs one line when it starts, so that a console capture has something to show, and keeps the
// last count in Documents/count.txt.
import LocalAuthentication
import os
import SwiftUI
import UserNotifications

@main
struct Probe: App {
    init() {
        print("probe printed")
        Logger(subsystem: "dev.iosdevtools.probe", category: "start").notice("probe logged")
    }

    var body: some Scene {
        // `-screen short` opens the screen that the tests of scripts/probe read.
        WindowGroup { if UserDefaults.standard.string(forKey: "screen") == "short" { Short() } else { Screen() } }
    }
}

struct Screen: View {
    @State private var count = 0
    @State private var name = ""
    @State private var dragged = "Not dragged yet"
    @State private var more = false
    @State private var plain = false
    @State private var traps = false
    @State private var lock = "Locked"

    var body: some View {
        VStack(spacing: 16) {
            Text("Count \(count)").accessibilityIdentifier("count")
            Button("Add one") {
                count += 1
                try? "\(count)".write(to: .documentsDirectory.appending(path: "count.txt"), atomically: true, encoding: .utf8)
            }
            Button("More") { more = true }
            Button("Plain") { plain = true }
            Button("Traps") { traps = true }
            Button("Unlock") {
                Task {
                    let matched = try? await LAContext().evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "to show that it works")
                    lock = matched == true ? "Unlocked" : "Refused"
                }
            }
            Text(lock).accessibilityIdentifier("lock")
            Button("Notify me") { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) } }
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
        .sheet(isPresented: $more) { More() }
        .sheet(isPresented: $plain) { Plain() }
        .fullScreenCover(isPresented: $traps) { Traps() }
        .overlay(alignment: .top) { Button("Far below") {}.offset(y: 1200) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { move in
            let across = abs(move.translation.width) > abs(move.translation.height)
            dragged = "Dragged " + (across ? (move.translation.width > 0 ? "right" : "left") : (move.translation.height > 0 ? "down" : "up"))
        })
    }
}

struct More: View {
    @State private var state = "Loading"
    @State private var sound = false
    @State private var volume = 0.0
    @State private var size = "Small"
    @State private var note = "old words"
    @State private var zoom = 1.0
    @State private var amount = 1
    @State private var order = ["Ant", "Bee", "Cat"]
    @State private var pictures = ["A picture"]
    @State private var isPlaying = false

    var body: some View {
        NavigationStack {
            List {
                Text(state).accessibilityIdentifier("state")
                Toggle("Sound", isOn: $sound)
                Slider(value: $volume) { Text("Volume") }
                Picker("Size", selection: $size) { ForEach(["Small", "Medium", "Large"], id: \.self) { Text($0) } }
                    .pickerStyle(.wheel)
                    .frame(height: 100)
                TextField("Note", text: $note).accessibilityIdentifier("note")
                ScrollView(.horizontal) {
                    LazyHStack { ForEach(1...30, id: \.self) { Text("Card \($0)").frame(width: 120, height: 40) } }
                }
                Text(zoom > 1.2 ? "Grown" : "Box")
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .contentShape(Rectangle())
                    .gesture(MagnifyGesture().onEnded { zoom = $0.magnification })
                    .accessibilityIdentifier("box")
                Section {
                    ForEach(order, id: \.self) { Text($0) }.onMove { order.move(fromOffsets: $0, toOffset: $1) }
                }
                Text("First is \(order[0])").accessibilityIdentifier("first")
                Stepper("Amount: \(amount)", value: $amount)
                Text("Due at 5:55\u{202F}PM")  // the narrow space that a time formatted by iOS has
                // A picture in a row takes no touch itself: the row does.
                ForEach(pictures, id: \.self) { Image(systemName: "photo").resizable().frame(height: 80).accessibilityLabel($0) }
                    .onDelete { pictures.remove(atOffsets: $0) }
                Button(isPlaying ? "Pause" : "Play") { isPlaying.toggle() }.accessibilityIdentifier("player")
                Section { ForEach(1...80, id: \.self) { Text("Row \($0)") } }
            }
            .navigationTitle("More")
        }
        .task {
            try? await Task.sleep(for: .seconds(3))
            state = "Loaded"
        }
    }
}

/// Views that scroll inside one another, both of one kind, and a text that never rests.
private struct Plain: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TimelineView(.periodic(from: .now, by: 0.5)) { Text("Tick \(Int($0.date.timeIntervalSince1970 * 2))") }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack { ForEach(1...30, id: \.self) { Text("Chip \($0)").frame(width: 120) } }
                }
                .frame(height: 28)
                ForEach(1...30, id: \.self) { Text("Line \($0)").frame(height: 52) }
            }
        }
    }
}

/// What a tool can take for something else: a button that is off, one that has no name, one that only logs an error, one that ends the app, a field
/// that gives the keyboard to another, and a list with a second one over its lower half.
private struct Traps: View {
    private enum Field { case first, second }
    @State private var first = "kept"
    @State private var second = ""
    @State private var pressed = "Nothing pressed"
    @State private var ready = false
    @State private var half = false
    @FocusState private var field: Field?

    var body: some View {
        VStack {
            Text(pressed).accessibilityIdentifier("pressed")
            HStack(spacing: 20) {
                Button("Off") { pressed = "Off pressed" }.disabled(true)
                Button("Late") { pressed = "Late pressed" }.disabled(!ready)
                Button { pressed = "Nameless pressed" } label: { Circle().frame(width: 30, height: 30) }
                Button("Fail") { Logger(subsystem: "dev.iosdevtools.probe", category: "traps").error("the probe failed") }
                Button("Crash") { fatalError("the probe was asked to end") }
                Button("Half") { half = true }
            }
            TextField("First", text: $first).focused($field, equals: .first).accessibilityIdentifier("first-field")
            TextField("Second", text: $second).focused($field, equals: .second).accessibilityIdentifier("second-field")
                .onChange(of: field) { if field == .second { field = .first } }
            List(1...80, id: \.self) { Text("Back \($0)") }
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .task {
            try? await Task.sleep(for: .seconds(2))
            ready = true
        }
        .sheet(isPresented: $half) {
            List(1...60, id: \.self) { Text("Front \($0)") }
                .presentationDetents([.medium])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
    }
}

/// A screen that is read to its end in seconds, with one control that says nothing of itself.
struct Short: View {
    @State private var sound = true

    var body: some View {
        VStack(spacing: 20) {
            Text("Short screen").font(.title).accessibilityAddTraits(.isHeader)
            Text("Count 3").accessibilityIdentifier("count")
            Toggle("Sound", isOn: $sound)
            Button {} label: { Circle().frame(width: 44, height: 44) }.accessibilityIdentifier("nameless")
            Button("Save") {}
        }
        .padding()
    }
}
