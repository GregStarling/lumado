import SwiftUI
import AVKit

struct RecordPalette: View {
    @ObservedObject var model: RecordingController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch model.phase {
        case .setup: setup
        case .recovery: recovery.fixedSize().lumadoStage()
        case .trim: trim.fixedSize().lumadoStage()
        default: controls.fixedSize().lumadoStage()
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                settings.padding(.vertical, 16).toggleStyle(SkyCheckbox())
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: model.options.gif)
            }
            Divider()
            HStack(spacing: 12) {
                Text(model.options.gif ? "Silent GIF, up to one minute." : "Saved locally as MP4.")
                    .font(.callout).foregroundStyle(Color.secondaryInk)
                Spacer(minLength: 0)
                Button(action: model.requestStart) {
                    Label(model.regionMode ? "Select area…" : "Record display", systemImage: "record.circle")
                }.buttonStyle(PrimaryAction()).keyboardShortcut(.defaultAction)
            }.frame(height: 62)
        }.controlSize(.regular).padding(.horizontal, 18)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            errorMessage
            if !model.recovering.isEmpty {
                Button("Recover recordings", action: model.offerRecovery).buttonStyle(.link)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 15) {
                GridRow {
                    Text("Display").fontWeight(.medium).foregroundStyle(Color.secondaryInk).frame(width: 80, alignment: .leading)
                    Picker("Display", selection: $model.displayID) {
                        ForEach(model.displays, id: \.id) { display in
                            Text(display.name).tag(display.id)
                        }
                    }.labelsHidden().lineLimit(1)
                }
                GridRow {
                    Text("Capture").fontWeight(.medium).foregroundStyle(Color.secondaryInk)
                    Picker("Area", selection: $model.regionMode) {
                        Text("Select area").tag(true)
                        Text("Full display").tag(false)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                if model.options.gif {
                    GridRow {
                        Text("Frame rate").fontWeight(.medium).foregroundStyle(Color.secondaryInk)
                        Picker("Frame rate", selection: $model.options.fps) {
                            ForEach([10, 15, 20], id: \.self) { value in Text("\(value) fps").tag(value) }
                        }.labelsHidden()
                    }
                    GridRow {
                        Text("Max width").fontWeight(.medium).foregroundStyle(Color.secondaryInk)
                        Picker("Maximum GIF width", selection: $model.options.width) {
                            Text("800 px").tag(800)
                            Text("1280 px").tag(1280)
                            Text("Original").tag(0)
                        }.labelsHidden()
                    }
                } else {
                    GridRow {
                        Text("Audio").fontWeight(.medium).foregroundStyle(Color.secondaryInk)
                        HStack(spacing: 20) {
                            Toggle("System", isOn: $model.options.systemAudio)
                            Toggle("Microphone", isOn: $model.options.microphone)
                        }
                    }
                }
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 15) {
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
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var errorMessage: some View {
        if let error = model.errorText {
            Text(error).foregroundStyle(Color.reviewInk).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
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
                    .font(.system(size: 21)).foregroundStyle(active ? Color.reviewInk : Color.secondaryInk)
                    .accessibilityLabel(active ? "Recording" : "Paused")
                Text(model.timerText).monospacedDigit().font(.system(size: 17, weight: .semibold))
                Spacer()
                Button { active ? model.pause() : model.startSegment() } label: {
                    Label(active ? "Pause" : "Resume", systemImage: active ? "pause.fill" : "play.fill")
                }.buttonStyle(QuietAction())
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
                    }.buttonStyle(QuietAction()).keyboardShortcut(.cancelAction)
                }
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .frame(width: 368, height: 62)
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Unfinished recordings").font(.system(size: 20, weight: .semibold, design: .rounded))
            Text("Recover combines the readable parts. If a recording was interrupted, the last part may be incomplete.")
                .foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
            errorMessage
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(model.recovering, id: \.directory) { item in
                        let date = try? item.directory.resourceValues(forKeys: [.creationDateKey]).creationDate
                        VStack(alignment: .leading, spacing: 6) {
                            Divider()
                            Label(item.options.gif ? "Animated GIF" : "Video", systemImage: "film").font(.headline)
                            Text(date?.formatted() ?? item.directory.lastPathComponent).foregroundStyle(Color.secondaryInk)
                            HStack {
                                Button("Open folder", systemImage: "folder") { model.reveal(item) }.buttonStyle(QuietAction())
                                Spacer()
                                Button("Discard…", role: .destructive) { model.discard(item) }
                                    .buttonStyle(.link).foregroundStyle(Color.reviewInk)
                                let recover = Button("Recover") { model.recover(item) }
                                if model.recovering.count == 1 {
                                    recover.buttonStyle(PrimaryAction())
                                } else {
                                    recover.buttonStyle(.link).foregroundStyle(Color.actionBlue)
                                        .fontWeight(.semibold).frame(minHeight: 30)
                                }
                            }
                        }
                    }
                }.padding(3)
            }.frame(height: min(295, CGFloat(model.recovering.count) * 106))
            HStack { Spacer(); Button("Later", action: model.close).buttonStyle(QuietAction()).keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 456)
    }

    private var trim: some View {
        VStack(alignment: .leading, spacing: 16) {
            VideoPlayer(player: model.player).frame(height: 274)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Grid(alignment: .leading, verticalSpacing: 10) {
                GridRow {
                    Text("Start").fontWeight(.medium)
                    Slider(value: $model.trimStart, in: 0...model.duration)
                        .accessibilityLabel("Start of clip")
                        .onChange(of: model.trimStart) { _, seconds in model.preview(seconds) }
                    Text(String(format: "%.2f s", model.trimStart)).monospacedDigit()
                }
                GridRow {
                    Text("End").fontWeight(.medium)
                    Slider(value: $model.trimEnd, in: 0...model.duration)
                        .accessibilityLabel("End of clip")
                        .onChange(of: model.trimEnd) { _, seconds in model.preview(seconds) }
                    Text(String(format: "%.2f s", model.trimEnd)).monospacedDigit()
                }
            }
            errorMessage
            HStack {
                Text(model.trimEnd > model.trimStart ? "Your original will be kept." : "Choose a later end time.")
                    .foregroundStyle(Color.secondaryInk)
                Spacer()
                Button("Cancel", action: model.close).buttonStyle(QuietAction()).keyboardShortcut(.cancelAction)
                Button("Save trimmed copy", action: model.saveTrim)
                    .buttonStyle(PrimaryAction()).keyboardShortcut(.defaultAction)
                    .disabled(model.trimEnd <= model.trimStart)
            }
        }.padding(20).frame(width: 540)
    }
}
