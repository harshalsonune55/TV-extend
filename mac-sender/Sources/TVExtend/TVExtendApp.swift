import SwiftUI

@main
struct TVExtendApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            ControlPanel(model: model)
        } label: {
            Image(systemName: model.isStreaming ? "tv.fill" : "tv")
        }
        .menuBarExtraStyle(.window)
    }
}

struct ControlPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("TV Extend").font(.headline)

            GroupBox("TV") {
                VStack(alignment: .leading, spacing: 8) {
                    if model.receivers.isEmpty {
                        Text("Searching… open the TV Extend app on your Google TV.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Picker("Found", selection: $model.selectedReceiverID) {
                            ForEach(model.receivers) { r in
                                Text(r.name).tag(Optional(r.id))
                            }
                        }
                    }
                    TextField("Or IP address (e.g. 192.168.1.20)", text: $model.manualAddress)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(4)
            }
            .disabled(model.isStreaming)

            GroupBox("Quality") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Resolution", selection: $model.resolution) {
                        ForEach(StreamResolution.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Frame rate", selection: $model.fps) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Text("Bitrate")
                        Slider(value: $model.bitrateMbps, in: 4...30, step: 1)
                        Text("\(Int(model.bitrateMbps)) Mbps").monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                .padding(4)
            }
            .disabled(model.isStreaming)

            HStack {
                Circle()
                    .fill(model.isStreaming ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(model.status).font(.caption).lineLimit(3)
            }

            HStack {
                Button(model.isStreaming ? "Stop" : "Extend to TV") { model.toggle() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isStreaming ? model.isBusy : !model.canStart)
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}
