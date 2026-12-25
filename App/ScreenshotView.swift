import SwiftUI
import ImageIO

extension Workspace {
    var showsScreenshots: Bool { prefs.referenceImages && !configuring && !suspended }
}

private struct WatchScreenshot: ViewModifier {
    let model: Workspace
    let entry: Entry
    @State private var revision = 0

    func body(content: Content) -> some View {
        if model.showsScreenshots && entry.source == "screen" && ["page", "post", "focus"].contains(entry.kind) {
            content.id(revision).onReceive(Shots.changed) { id in
                if id == nil || id == entry.id { revision &+= 1 }
            }
        }
    }
}

// The timeline mounts only a window of rows. Decode at the displayed size,
// using the same visit proof, source permission and expiry as the inspector.
struct ScreenshotMark: View {
    let model: Workspace
    let entry: Entry
    var height: CGFloat = 48

    var body: some View {
        SavedImage(model: model, shot: .visit(entry), preview: true, pixels: Int(height * 4)) { image in
            Image(decorative: image, scale: 1).resizable().scaledToFit()
                .frame(width: height * 1.65, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel("Screenshot of " + entry.headline)
        }.fixedSize().id(entry).modifier(WatchScreenshot(model: model, entry: entry))
    }
}

struct UnlinkedScreenshots: View {
    let model: Workspace
    let open: (Shots.Unlinked) -> Void
    @State private var expanded = false

    var body: some View {
        let items = model.unlinkedScreenshots
        let alone = model.rows.isEmpty
        VStack(spacing: 0) {
            let title = HStack(spacing: 8) {
                Text("Unlinked screenshots").font(.ui(14, .medium))
                Text(items.count.formatted()).font(.ui(13)).foregroundStyle(Color.muted)
                Spacer()
                if !alone { Rune(expanded ? "chevron.up" : "chevron.down", 12) }
            }.padding(.horizontal, 20).frame(height: 44).contentShape(Rectangle())
            if alone { title.accessibilityAddTraits(.isHeader) }
            else { Button { expanded.toggle() } label: { title }.buttonStyle(.plain) }
            if alone || expanded {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            Button { open(item) } label: {
                                HStack(spacing: 10) {
                                    SavedImage(model: model, shot: .unlinked(item), preview: true, pixels: 272) { image in
                                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }.id(item.id).frame(width: 128, height: 72)
                                    Text(item.saved, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                                        .font(.ui(14)).monospacedDigit()
                                    Spacer()
                                    Rune("arrow.up.left.and.arrow.down.right", 12).foregroundStyle(Color.muted)
                                }.padding(.horizontal, 20).frame(height: 84).contentShape(Rectangle())
                            }.buttonStyle(TapStyle()).help("Open unlinked screenshot")
                        }
                    }
                }.frame(maxHeight: alone ? .infinity : 168)
            }
            if !alone { Rectangle().fill(Color.rule).frame(height: 1) }
        }.task(id: items.last?.expires) {
            guard let expiry = items.last?.expires else { return }
            do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) } catch { return }
            model.refresh()
        }
    }
}

enum Screenshot: Equatable {
    case visit(Entry)
    case unlinked(Shots.Unlinked)

    var label: String {
        if case .visit(let entry) = self { return "Screenshot of " + entry.headline }
        return "Unlinked screenshot"
    }

    var id: Int64 {
        switch self {
        case .visit(let entry): entry.id
        case .unlinked(let item): item.id
        }
    }
}

// Looking at Activity must never turn a temporary capture into a saved screenshot.
private struct SavedImage<Content: View>: View {
    let model: Workspace
    let shot: Screenshot
    let preview: Bool
    var pixels = 1106
    var unavailable: (() -> Void)?
    @ViewBuilder let content: (CGImage) -> Content
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image, model.showsScreenshots { content(image) }
        }
        .task(id: shot) {
            image = nil
            guard model.showsScreenshots else { unavailable?(); return }
            let result = await Task.detached(priority: .userInitiated) { [shot, preview, pixels] () -> (CGImage, Date)? in
                if case .unlinked(let item) = shot {
                    guard let frame = Shots.openUnlinked(item, thumbnail: preview ? pixels : nil) else { return nil }
                    return (frame, item.expires)
                }
                guard case .visit(let entry) = shot, let (source, expires) = Shots.imageSource(entry) else { return nil }
                var options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
                if preview {
                    options[kCGImageSourceCreateThumbnailFromImageAlways] = true
                    options[kCGImageSourceThumbnailMaxPixelSize] = pixels
                }
                let image = preview ? CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                    : CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
                guard let image else { return nil }
                return (image, expires)
            }.value
            guard !Task.isCancelled else { return }
            guard let (frame, end) = result else { unavailable?(); return }
            if case .visit(let entry) = shot, (try? await model.memory.checkSources([entry])) == nil {
                if !Task.isCancelled { unavailable?() }
                return
            }
            guard model.showsScreenshots, end > Date() else {
                if !Task.isCancelled { unavailable?() }
                return
            }
            guard !Task.isCancelled else { return }
            image = frame
            do { try await Task.sleep(for: .seconds(end.timeIntervalSinceNow)) } catch { return }
            image = nil
            if preview && model.filter == "screenshots" { model.refresh(debounce: true) }
            unavailable?()
        }
    }
}

struct ScreenshotButton: View {
    let model: Workspace
    let entry: Entry
    let show: (Entry) -> Void

    var body: some View {
        SavedImage(model: model, shot: .visit(entry), preview: true) { image in
            Button { show(entry) } label: {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.rule, lineWidth: 0.8) }
                    .overlay(alignment: .bottomTrailing) {
                        Rune("arrow.up.left.and.arrow.down.right", 13)
                            .foregroundStyle(.white).padding(7).background(.black.opacity(0.65), in: Circle()).padding(8)
                    }
            }.buttonStyle(TapStyle()).accessibilityLabel("Open screenshot").help("Open screenshot")
        }.id(entry).modifier(WatchScreenshot(model: model, entry: entry))
    }
}

struct ScreenshotViewer: View {
    let model: Workspace
    let shot: Screenshot
    let close: () -> Void
    @State private var detail = false

    var body: some View {
        SavedImage(model: model, shot: shot, preview: false, unavailable: {
            if case .unlinked = shot { model.notice("Screenshot unavailable") }
            Shots.changed.send(shot.id)
        }) { image in
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    switch shot {
                    case .visit(let entry):
                        SourceBadge(e: entry, size: 24)
                        Text(entry.headline).font(.ui(15, .medium)).lineLimit(1)
                        timestamp(entry.date)
                    case .unlinked(let item):
                        Text("Unlinked screenshot").font(.ui(15, .medium))
                        timestamp(item.saved)
                    }
                    Spacer(minLength: 4)
                    Button(detail ? "Fit" : "Actual size") { detail.toggle() }
                        .buttonStyle(AthrenButton(height: 32)).fixedSize()
                    IconAction("x", "Close screenshot", action: close).keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 18).frame(height: 56)
                Rectangle().fill(Color.rule).frame(height: 1)
                GeometryReader { geo in
                    let picture = Image(decorative: image, scale: 1)
                    if detail {
                        ScrollView([.horizontal, .vertical]) {
                            picture.frame(minWidth: geo.size.width, minHeight: geo.size.height)
                        }
                    } else {
                        picture.resizable().scaledToFit().frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(shot.label)
                .padding(12).background(Color.wash)
            }
            .foregroundStyle(Color.ink).background(Color.paper)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.onChange(of: model.unlinkedScreenshots) {
            if case .unlinked(let item) = shot, !model.unlinkedScreenshots.contains(item) { close() }
        }.onReceive(Shots.changed) { id in
            if id == nil || id == shot.id { close() }
        }
    }
    private func timestamp(_ date: Date) -> some View {
        Text(date, format: .dateTime.month(.abbreviated).day().hour().minute().second())
            .font(.ui(13)).monospacedDigit().foregroundStyle(Color.muted)
    }
}
