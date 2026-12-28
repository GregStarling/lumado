import SwiftUI
import AVKit

struct RecordPalette: View {
    @ObservedObject var model: RecordingController

    var body: some View {
        Group {
            switch model.phase {
            case .setup: setup
            case .recovery: recovery
            case .trim: trim
            default: controls
            }
        }
        .fixedSize()
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Format", selection: $model.options.gif) {
                Label("Video", systemImage: "video").tag(false)
                Label("Animated GIF", systemImage: "photo.stack").tag(true)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                GridRow {
                    Text("Display")
                    Picker("Display", selection: $model.displayID) {
                        ForEach(model.displays, id: \.id) { display in
                            Text(display.name).tag(display.id)
                        }
                    }.labelsHidden()
                }
                GridRow {
                    Text("Capture")
                    Picker("Area", selection: $model.regionMode) {
                        Text("Select area").tag(true)
                        Text("Full display").tag(false)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                if model.options.gif {
                    GridRow {
                        Text("Frame rate")
                        Picker("Frame rate", selection: $model.options.fps) {
                            ForEach([10, 15, 20], id: \.self) { value in Text("\(value) fps").tag(value) }
                        }.labelsHidden()
                    }
                    GridRow {
                        Text("Max width")
                        Picker("Maximum GIF width", selection: $model.options.width) {
                            Text("800 px").tag(800)
                            Text("1280 px").tag(1280)
                            Text("Original").tag(0)
                        }.labelsHidden()
                    }
                } else {
                    GridRow {
                        Text("Audio")
                        HStack(spacing: 20) {
                            Toggle("System", isOn: $model.options.systemAudio)
                            Toggle("Microphone", isOn: $model.options.microphone)
                        }
                    }
                }
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                GridRow {
                    Toggle("Camera bubble", isOn: $model.options.camera)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Toggle("Show cursor", isOn: $model.options.cursor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow {
                    Toggle("3-second countdown", isOn: $model.options.countdown)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Toggle("Highlight clicks", isOn: $model.options.clicks)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !model.options.gif {
                    Divider().gridCellColumns(2).padding(.vertical, 2)
                    GridRow {
                        Toggle("Zoom on clicks", isOn: $model.style.zoom)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Toggle("Cursor halo", isOn: $model.style.halo)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Toggle("Review captions after recording", isOn: $model.captions)
                        .disabled(!model.options.microphone && !model.options.systemAudio)
                        .gridCellColumns(2)
                }
            }
            Text(model.options.gif ? "GIFs have no sound and stop after one minute."
                 : "Saved locally as MP4. Effects keep your original recording.")
                .font(.caption).foregroundStyle(.secondary)
            errorMessage
            HStack {
                if !model.recovering.isEmpty {
                    Button("Recover recordings", action: model.offerRecovery)
                }
                Spacer()
                Button("Cancel", action: model.close).keyboardShortcut(.cancelAction)
                Button(action: model.requestStart) {
                    Label(model.regionMode ? "Select area…" : "Record display", systemImage: "record.circle")
                }.buttonStyle(PrimaryAction()).keyboardShortcut(.defaultAction)
            }
        }.controlSize(.regular).padding(20).frame(width: 438).tint(.lumadoAccent)
    }

    @ViewBuilder private var errorMessage: some View {
        if let error = model.errorText {
            Text(error).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            if model.privacyPane != nil {
                Button("Open System Settings", action: model.openSettings)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if model.phase == .recording || model.phase == .paused {
                let active = model.phase == .recording
                Image(systemName: active ? "record.circle.fill" : "pause.circle.fill")
                    .font(.system(size: 21)).foregroundStyle(active ? Color.red : Color.secondary)
                    .accessibilityLabel(active ? "Recording" : "Paused")
                Text(model.timerText).monospacedDigit().font(.headline)
                Spacer()
                Button { active ? model.pause() : model.startSegment() } label: {
                    Label(active ? "Pause" : "Resume", systemImage: active ? "pause.fill" : "play.fill")
                }
                Button(action: model.stop) { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(PrimaryAction())
            } else {
                ProgressView().controlSize(.small)
                Text(model.status).font(.headline)
                Spacer()
                if model.phase == .preparing || model.phase == .exporting {
                    Button("Cancel") {
                        if model.phase == .exporting { model.cancelExport() }
                        else { model.stop() }
                    }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .frame(width: 368, height: 62)
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Unfinished recordings").font(.title2).fontWeight(.semibold)
            Text("Recover combines the readable parts. If a recording was interrupted, the last part may be incomplete.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            errorMessage
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(model.recovering, id: \.directory) { item in
                        let date = try? item.directory.resourceValues(forKeys: [.creationDateKey]).creationDate
                        VStack(alignment: .leading, spacing: 6) {
                            Divider()
                            Label(item.options.gif ? "Animated GIF" : "Video", systemImage: "film").font(.headline)
                            Text(date?.formatted() ?? item.directory.lastPathComponent).foregroundStyle(.secondary)
                            HStack {
                                Button("Open folder") { model.reveal(item) }
                                Spacer()
                                Button("Discard…", role: .destructive) { model.discard(item) }
                                Button("Recover") { model.recover(item) }
                                    .buttonStyle(PrimaryAction())
                            }
                        }
                    }
                }.padding(3)
            }.frame(height: min(295, CGFloat(model.recovering.count) * 110))
            HStack { Spacer(); Button("Later", action: model.close).keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 456)
    }

    private var trim: some View {
        VStack(alignment: .leading, spacing: 16) {
            VideoPlayer(player: model.player).frame(height: 274)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Grid(alignment: .leading) {
                GridRow {
                    Text("Start")
                    Slider(value: $model.trimStart, in: 0...model.duration)
                        .accessibilityLabel("Start of clip")
                        .onChange(of: model.trimStart) { _, seconds in model.preview(seconds) }
                    Text(String(format: "%.2f s", model.trimStart)).monospacedDigit()
                }
                GridRow {
                    Text("End")
                    Slider(value: $model.trimEnd, in: 0...model.duration)
                        .accessibilityLabel("End of clip")
                        .onChange(of: model.trimEnd) { _, seconds in model.preview(seconds) }
                    Text(String(format: "%.2f s", model.trimEnd)).monospacedDigit()
                }
            }
            errorMessage
            HStack {
                Text(model.trimEnd > model.trimStart ? "Your original will be kept." : "Choose a later end time.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: model.close).keyboardShortcut(.cancelAction)
                Button("Save trimmed copy", action: model.saveTrim)
                    .buttonStyle(PrimaryAction()).keyboardShortcut(.defaultAction)
                    .disabled(model.trimEnd <= model.trimStart)
            }
        }.padding(20).frame(width: 540)
    }
}
