import SwiftUI
import AVFoundation

@MainActor enum Studio {
    private static var window: NSWindow?

    static func show(previewsEnabled: Bool = true) {
        NSApp.activate(ignoringOtherApps: true)
        if let window, window.isVisible || window.isMiniaturized {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let panel = StudioWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 565), styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
        panel.title = "ScreenMaster  /  Recording Studio"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        let previews = StudioPreview(enabled: previewsEnabled)
        panel.previews = previews
        panel.contentView = NSHostingView(rootView: StudioView(previews: previews) { [weak panel] sources in
            guard let panel, panel.isVisible else { return }
            panel.close()
            ScreenshotManager.beginBundle(sources)
        })
        if let content = panel.contentView { panel.setContentSize(content.fittingSize) }
        panel.center()
        window = panel
        panel.makeKeyAndOrderFront(nil)
    }
}

private final class StudioWindow: NSWindow {
    var previews: StudioPreview?
    override func close() {
        if let previews { Task { await previews.close() } }
        super.close()
    }
}

private struct StudioView: View {
    @ObservedObject var previews: StudioPreview
    let start: (BundleSources) -> Void
    @State private var available = BundleSources.discover()
    @State private var screens = NSScreen.screens
    @State private var display = NSScreen.main?.displayID ?? 0
    @State private var area = false
    @State private var cameras = Set<String>()
    @State private var mics = Set([AVCaptureDevice.default(for: .audio)?.uniqueID].compactMap { $0 })
    @State private var system = true
    @State private var countdown = Settings.shared.recordCountdown
    @State private var quality = Settings.shared.recordQuality
    @State private var fps = Settings.shared.recordFPS
    @State private var folder = Settings.shared.saveFolderURL
    @State private var title = ""
    @State private var busy = false
    @State private var preview: CGImage?
    @State private var error = ""

    private let coral = Color(red: 1, green: 0.35, blue: 0.32)
    private let mint = Color(red: 0.31, green: 0.86, blue: 0.73)
    private let violet = Color(red: 0.69, green: 0.60, blue: 1)
    private let surface = Color.white.opacity(0.055)
    private var videoCount: Int { 1 + available.cameras.filter { cameras.contains($0.uniqueID) }.count }
    private var audioCount: Int { (system ? 1 : 0) + available.microphones.filter { mics.contains($0.uniqueID) }.count }

    private var selection: BundleSources {
        BundleSources(cameras: available.cameras.filter { cameras.contains($0.uniqueID) },
                      microphones: available.microphones.filter { mics.contains($0.uniqueID) },
                      systemAudio: system, quality: quality, fps: fps, countdown: countdown,
                      display: area ? nil : display, folder: folder, title: title)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "record.circle.fill").font(.system(size: 24)).foregroundStyle(coral)
                Text("Recording Studio").font(.system(size: 22, weight: .semibold))
                Spacer()
                TextField("Session name (optional)", text: $title).textFieldStyle(.plain)
                    .padding(10).frame(width: 245).background(surface, in: RoundedRectangle(cornerRadius: 8))
            }.padding(20)
            Divider()
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("Screen", systemImage: "display").font(.headline)
                        Spacer()
                        Picker("Framing", selection: $area) {
                            Text("Full display").tag(false)
                            Text("Area / window").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 222)
                    }
                    if !cameras.isEmpty {
                        HStack {
                            caption("CAMERA PREVIEW")
                            Spacer()
                            if !area {
                                Button(preview == nil ? "Show display" : "Hide display") {
                                    if preview != nil { preview = nil } else { takeSnapshot() }
                                }.buttonStyle(.plain).font(.caption)
                            }
                        }
                        ScrollView {
                            if !area, let preview {
                                Image(decorative: preview, scale: 1).resizable().scaledToFit().frame(height: 125)
                            }
                            let columns = cameras.count == 1 ? 1 : 2
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: columns), spacing: 10) {
                                ForEach(selection.cameras, id: \.uniqueID) { camera in
                                    if let feed = previews.feeds["video:" + camera.uniqueID] {
                                        CameraTile(feed: feed, name: camera.localizedName)
                                    }
                                }
                            }
                        }.frame(height: 244)
                    } else { monitor }
                    if area {
                        Text("Drag an area or press Space to pick a window.").foregroundStyle(.secondary)
                            .frame(height: 24)
                    } else {
                        Picker("Display", selection: $display) {
                            ForEach(screens, id: \.displayID) { screen in
                                Text(screen.localizedName).tag(screen.displayID)
                            }
                        }.labelsHidden().frame(height: 24)
                            .onChange(of: display) { _ in preview = nil }
                    }
                    HStack {
                        Picker("Resolution", selection: $quality) {
                            Text("1080p").tag(RecordQuality.p1080)
                            Text("4K").tag(RecordQuality.p4K)
                        }
                        Picker("Frame rate", selection: $fps) {
                            Text("30 fps").tag(30)
                            Text("60 fps").tag(60)
                        }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity, alignment: .leading)
                    Toggle("Countdown", isOn: $countdown).toggleStyle(.switch).controlSize(.small)
                }.frame(width: 360)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Additional sources").font(.headline)
                        Spacer()
                        Button { refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            devices("CAMERAS", available.cameras, $cameras, "video.fill", violet)
                            devices("MICROPHONES", available.microphones, $mics, "mic.fill", mint)
                        }
                    }
                    sourceRow("System audio", "waveform", mint, $system, previews.feeds[StudioPreview.systemKey])
                }.frame(width: 348)
            }.frame(height: 450).padding(20)
            Divider()
            HStack(spacing: 14) {
                Image(systemName: "doc.zipper").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(videoCount) video · \(audioCount) audio · JSON timeline").font(.headline)
                    Button { chooseFolder() } label: {
                        Label(folder.path, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.plain).foregroundStyle(.secondary).help("Choose ZIP destination")
                }
                Spacer()
                Button(action: begin) {
                    HStack {
                        Circle().fill(.white).frame(width: 11, height: 11)
                        Text(busy ? "Preparing…" : area ? "Select area…" : "Start recording").font(.headline)
                    }.frame(width: 174, height: 42).background(coral, in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain)
            }.padding(20).background(surface)
        }
        .frame(width: 800)
        .background(Color(red: 0.073, green: 0.081, blue: 0.105))
        .preferredColorScheme(.dark).disabled(busy)
        .onAppear { previews.update(selection) }
        .onChange(of: cameras) { _ in previews.update(selection) }
        .onChange(of: mics) { _ in previews.update(selection) }
        .onChange(of: system) { _ in previews.update(selection) }
        .alert("Recording Studio", isPresented: Binding(get: { !error.isEmpty },
              set: { if !$0 { error = "" } })) { Button("OK") { error = "" } } message: { Text(error) }
    }

    private var monitor: some View {
        ZStack {
            LinearGradient(colors: [Color.indigo.opacity(0.55), .black.opacity(0.55), mint.opacity(0.22)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if !area, let preview {
                Image(decorative: preview, scale: 1).resizable().scaledToFit()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: area ? "viewfinder" : "display").font(.system(size: 44, weight: .light))
                    Text(area ? "Select after setup" : screens.first { $0.displayID == display }?.localizedName ?? "Display")
                        .font(.headline)
                }
            }
            if !area {
                Button(action: takeSnapshot) {
                    Label(preview == nil ? "Preview" : "Refresh preview", systemImage: "eye")
                        .font(.caption).padding(7).background(.black.opacity(0.65), in: Capsule())
                }.buttonStyle(.plain).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }.frame(width: 360, height: 260).clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func takeSnapshot() {
        let id = display
        DisplayCapturer.capture(displayID: id, excludedWindowNumbers: Set(NSApp.windows.map(\.windowNumber))) { image in
            if display == id { preview = image }
            if image == nil { error = "Check Screen Recording access in System Settings." }
        }
    }

    private func caption(_ title: String) -> some View {
        Text(title).font(.system(size: 10, weight: .bold)).tracking(1.3).foregroundStyle(.secondary).padding(.top, 5)
    }

    @ViewBuilder private func devices(_ title: String, _ list: [AVCaptureDevice], _ ids: Binding<Set<String>>,
                                      _ icon: String, _ color: Color) -> some View {
        HStack {
            caption(title)
            Spacer()
            if list.count > 1 {
                let all = list.allSatisfy { ids.wrappedValue.contains($0.uniqueID) }
                Button(all ? "Clear" : "Select all") {
                    ids.wrappedValue = all ? [] : Set(list.map(\.uniqueID))
                }.buttonStyle(.plain).font(.caption).foregroundStyle(color)
            }
        }
        if list.isEmpty { Text("None connected").foregroundStyle(.secondary).padding(.vertical, 7) }
        ForEach(list, id: \.uniqueID) { device in
            sourceRow(device.localizedName, icon, color, Binding(
                get: { ids.wrappedValue.contains(device.uniqueID) },
                set: { enabled in
                    if enabled { ids.wrappedValue.insert(device.uniqueID) }
                    else { ids.wrappedValue.remove(device.uniqueID) }
                }), previews.feeds["audio:" + device.uniqueID])
        }
    }

    private func sourceRow(_ name: String, _ icon: String, _ color: Color, _ active: Binding<Bool>, _ meter: PreviewFeed?) -> some View {
        Button { active.wrappedValue.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 20).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 5) {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    if active.wrappedValue, let meter { AudioMeter(feed: meter) }
                }
                Spacer(minLength: 0)
                Image(systemName: active.wrappedValue ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(active.wrappedValue ? color : .secondary).font(.title3)
            }.padding(.horizontal, 12).frame(height: active.wrappedValue && meter != nil ? 54 : 36)
                .background(active.wrappedValue ? color.opacity(0.13) : surface, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).help(name).accessibilityValue(active.wrappedValue ? "On" : "Off")
    }

    private func refresh() {
        available = .discover()
        screens = NSScreen.screens
        if !screens.contains(where: { $0.displayID == display }) { display = screens.first?.displayID ?? 0 }
        preview = nil
        cameras.formIntersection(available.cameras.map(\.uniqueID))
        mics.formIntersection(available.microphones.map(\.uniqueID))
        previews.update(selection, refresh: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }

    private func begin() {
        busy = true
        let sources = selection
        Task { @MainActor in
            defer { busy = false }
            do {
                try await sources.authorize()
                await previews.close()
                preview = nil
                start(sources)
            } catch { self.error = error.localizedDescription }
        }
    }
}
