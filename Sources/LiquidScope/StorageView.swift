import SwiftUI

struct StorageView: View {
    @ObservedObject var model: StorageModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let volume = model.volume {
                    capacity(volume)
                } else if model.updated != nil {
                    ContentUnavailableView("Volume unavailable", systemImage: "externaldrive.badge.questionmark")
                } else {
                    ProgressView("Reading disk capacity…")
                }
                folders
                Label("Estimates use allocated space. Shared APFS blocks can count in more than one folder.",
                      systemImage: "info.circle")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(maxWidth: 970, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .navigationTitle("Storage")
        .task { await model.refresh() }
        .onDisappear { model.cancel() }
    }

    private func capacity(_ volume: VolumeSpace) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(volume.name, systemImage: "internaldrive.fill")
                    .font(.headline).foregroundStyle(.secondary)
                Spacer()
                if let date = model.updated {
                    Text(date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
                Button("Refresh capacity", systemImage: "arrow.clockwise") {
                    Task { await model.refresh() }
                }.labelStyle(.iconOnly).buttonStyle(.glass).help("Refresh disk capacity")
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(capacityText(volume.free)).font(.system(size: 32, weight: .semibold, design: .rounded))
                Text("free of \(capacityText(volume.total))").font(.title3).foregroundStyle(.secondary)
                Spacer()
                Text(volume.fraction, format: .percent.precision(.fractionLength(1)))
                    .font(.title2.weight(.medium)).monospacedDigit()
                Text("used").foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                Rectangle().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(volume.fraction >= 0.95 ? Color.orange : Color.teal)
                            .frame(width: proxy.size.width * volume.fraction)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }.frame(height: 20).accessibilityHidden(true)
            HStack {
                Circle().fill(volume.fraction >= 0.95 ? Color.orange : Color.teal).frame(width: 9, height: 9)
                Text("\(capacityText(volume.used)) used").foregroundStyle(.secondary).font(.callout)
                Circle().fill(.quaternary).frame(width: 9, height: 9).padding(.leading, 10)
                Text("\(capacityText(volume.free)) free").foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("Storage Settings…", systemImage: "gearshape") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(.glass)
            }
        }
        .padding(20)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }

    private func tint(_ icon: String) -> Color {
        switch icon {
        case "hammer", "archivebox": .blue
        case "iphone": .indigo
        case "globe": .teal
        case "terminal": .purple
        default: .orange
        }
    }

    private func badge(_ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white).frame(width: 25, height: 25)
            .background(tint(icon).gradient, in: RoundedRectangle(cornerRadius: 6))
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Developer & Agent Data").font(.title3.weight(.semibold))
                    Text(model.status).foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                if model.scanning != nil {
                    Button("Stop Scan") { model.cancel() }.buttonStyle(.glass)
                } else {
                    Button(model.folders.isEmpty ? "Check Folders" : "Rescan", systemImage: "folder.badge.gearshape") {
                        model.scan()
                    }.buttonStyle(.glassProminent)
                }
            }
            if let current = model.scanning {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(current).foregroundStyle(.secondary)
                }
            }
            if model.folders.isEmpty && model.scanning == nil {
                Divider()
                HStack { badge("hammer"); Text("Xcode builds, archives and simulators") }
                HStack { badge("shippingbox"); Text("Playwright, Homebrew, npm and Rust caches") }
                HStack { badge("terminal"); Text("Claude projects and Codex sessions") }
                Text("Read-only. No files are removed.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.folders) { folder in
                Divider()
                HStack(spacing: 12) {
                    badge(folder.icon)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(folder.title).fontWeight(.medium)
                        Text((folder.url.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).font(.caption)
                    }
                    Spacer()
                    let largest = max(model.folders.first?.size ?? 0, 1)
                    Capsule().fill(.quaternary).frame(width: 120, height: 6)
                        .overlay(alignment: .leading) {
                            Capsule().fill(tint(folder.icon))
                                .frame(width: 120 * Double(folder.size ?? 0) / Double(largest))
                        }
                        .help("Relative to the largest measured folder")
                    Text(capacityText(folder.size ?? 0)).monospacedDigit().frame(width: 88, alignment: .trailing)
                    Button("Reveal in Finder", systemImage: "magnifyingglass") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder.url])
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Reveal \(folder.title) in Finder")
                }
            }
        }.padding(20).background(.background, in: RoundedRectangle(cornerRadius: 20))
    }
}
