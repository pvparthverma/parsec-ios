import StreamKit
import SwiftUI

struct ComputersView: View {
    @Environment(AppModel.self) private var app
    @Environment(Preferences.self) private var preferences
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: StreamModel?
    @State private var showsSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if let error = app.loadError { notice(error) }
                    section(nil, computers: app.computers.filter(\.isOnline))
                    section("Offline", computers: app.computers.filter { !$0.isOnline })
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .overlay { emptyState }
            .background { SkyBackdrop() }
            .navigationTitle("Computers")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showsSettings = true }
                }
            }
            .refreshable { await app.refresh() }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // Machines wake and sleep, so keep the list current while it's on screen.
            while !Task.isCancelled {
                if session == nil { await app.refresh() }
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .fullScreenCover(item: $session) { session in
            StreamScreen(model: session) { self.session = nil }
        }
    }

    @ViewBuilder private func section(_ title: String?, computers: [Computer]) -> some View {
        if !computers.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if let title { Text(title).font(.headline).foregroundStyle(.secondary) }
                GlassEffectContainer(spacing: 14) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14)], spacing: 14) {
                        ForEach(computers) { computer in
                            ComputerCard(computer: computer, sharedBy: app.sharedBy(computer)) { connect(to: computer) }
                                .contextMenu {
                                    if !computer.isOnline {
                                        Button("Remove from list", systemImage: "trash", role: .destructive) { app.forget(computer) }
                                    }
                                }
                        }
                    }
                }
            }
        }
    }

    private func notice(_ text: String) -> some View {
        Label(text, systemImage: "wifi.exclamationmark")
            .font(.callout)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    @ViewBuilder private var emptyState: some View {
        if app.computers.isEmpty {
            if !app.hasLoaded {
                ProgressView("Looking for your computers").controlSize(.large)
            } else if app.loadError == nil {
                ContentUnavailableView {
                    Label("No computers yet", systemImage: "desktopcomputer")
                } description: {
                    Text("Open Parsec on your PC, sign in with this account and turn on hosting. It'll show up here.")
                } actions: {
                    Button("Check again") { Task { await app.refresh() } }.primaryAction()
                }
            }
        }
    }

    private func connect(to computer: Computer) {
        guard let token = app.token else { return }
        session = StreamModel(computer: computer, token: token, endpoints: app.endpoints, preferences: preferences, previews: app.previews)
    }
}

extension StreamModel: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

private struct ComputerCard: View {
    let computer: Computer
    let sharedBy: String?
    let connect: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(Preferences.self) private var preferences

    var body: some View {
        Button(action: connect) {
            VStack(spacing: 0) {
                screen
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(computer.name).font(.title3.weight(.semibold)).lineLimit(1)
                        Text(detail).font(.subheadline).foregroundStyle(.primary.opacity(0.7)).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if computer.isOnline {
                        Image(systemName: "arrow.up.right").font(.body.weight(.semibold)).foregroundStyle(Color.signal)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 10)
            }
            .padding(10)
            .contentShape(.rect(cornerRadius: 30))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(computer.isOnline), in: .rect(cornerRadius: 30))
        .opacity(computer.isOnline ? 1 : 0.7)
        .disabled(!computer.isOnline)
        .task { await app.previews.load(computer.id) }
        .accessibilityElement(children: .combine)
        .accessibilityHint(computer.isOnline ? "Connects to this computer" : "")
    }

    private var preview: PreviewStore.Preview? {
        preferences.showsPreviews ? app.previews.preview(for: computer.id) : nil
    }

    private var screen: some View {
        // Looks like a screen that's switched off, day or night.
        LinearGradient(colors: [.skyTop, .skyBottom], startPoint: .top, endPoint: .bottom)
            .environment(\.colorScheme, .dark)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let preview {
                    Image(uiImage: preview.image)
                        .resizable()
                        .scaledToFill()
                        .saturation(computer.isOnline ? 1 : 0)
                        .transition(.opacity)
                } else {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 44, weight: .ultraLight))
                        .foregroundStyle(computer.isOnline ? AnyShapeStyle(Color.signal) : AnyShapeStyle(.white.opacity(0.5)))
                        .environment(\.colorScheme, .dark)
                }
            }
            .clipShape(.rect(cornerRadius: 20))
            .animation(.smooth, value: preview?.date)
            .accessibilityHidden(true)
    }

    private var detail: String {
        var parts: [String] = []
        if let sharedBy { parts.append("Shared by \(sharedBy)") }
        if !computer.isOnline {
            parts.append("Offline")
        } else if computer.guestCount > 0 {
            parts.append(computer.guestCount == 1 ? "1 person connected" : "\(computer.guestCount) people connected")
        }
        if let preview {
            let isRecent = preview.date.timeIntervalSinceNow > -60
            parts.append("Last opened \(isRecent ? "just now" : preview.date.formatted(.relative(presentation: .named)))")
        } else if parts.isEmpty {
            parts.append("Ready to connect")
        }
        return parts.joined(separator: " · ")
    }
}
