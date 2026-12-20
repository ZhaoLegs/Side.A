import SwiftUI

private func S(_ key: String.LocalizationValue) -> String { String(localized: key, table: "Spotify") }

private func message(_ error: Error) -> String {
    switch error as? SpotifySession.Failure {
    case .http(403): return S("Check Spotify Premium, app access and device permissions.")
    case .http(404): return S("Start playback on a Spotify device and try again.")
    case .http(429): return S("Spotify is limiting requests. Try again later.")
    case .notConfigured: return S("Spotify Client ID missing.")
    case .signedOut, .invalidCallback: return S("Please reconnect to Spotify.")
    case .keychain: return S("Unlock your device and try again.")
    default:
        return error is URLError ? S("Check your internet connection.") : S("Spotify could not complete the request.")
    }
}

@main
struct SpotifyApp: App {
    @StateObject private var session = SpotifySession.shared
    var body: some Scene {
        WindowGroup {
            Group {
                if session.isConnected {
                    SpotifyLibrary(session: session)
                } else {
                    SpotifyWelcome(session: session)
                }
            }
            .preferredColorScheme(.dark)
        }
    }
}

private let spotifyURL = URL(string: "https://open.spotify.com/")!

private struct SpotifyLogo: View {
    var body: some View {
        Link(destination: spotifyURL) {
            Image("SpotifyLogo").resizable().scaledToFit().frame(width: 94, height: 32)
        }.accessibilityLabel("Spotify")
    }
}

private struct SpotifyWelcome: View {
    let session: SpotifySession
    @State private var connecting = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 16) {
            SpotifyLogo().padding(.top, 16)
            Spacer(minLength: 20)
            Image("LaunchLogo").resizable().scaledToFit().frame(maxWidth: 168, maxHeight: 168)
                .accessibilityHidden(true)
            Text(S("Start with an album")).font(.system(size: 32, weight: .bold))
            Text(S("Browse your saved albums and control music on a Spotify device."))
                .font(.body).foregroundStyle(.secondary).frame(maxWidth: 320)
            Spacer(minLength: 20)
            if let failure { Text(failure).font(.callout).foregroundStyle(.red) }
            Button {
                guard !connecting else { return }
                connecting = true
                failure = nil
                Task {
                    defer { connecting = false }
                    do { try await session.connect() }
                    catch is CancellationError { }
                    catch { failure = message(error) }
                }
            } label: {
                ZStack {
                    Text(S("Connect to Spotify")).font(.headline).opacity(connecting ? 0 : 1)
                    if connecting { ProgressView().tint(.black) }
                }
                .foregroundStyle(.black).frame(maxWidth: .infinity, minHeight: 54)
                .background(Color(red: 0.118, green: 0.843, blue: 0.376), in: Capsule())
            }.buttonStyle(.pressShrink).disabled(connecting)
            Text(S("Playback requires Spotify Premium and an active device."))
                .font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(24).frame(maxWidth: 480)
    }
}

@MainActor @Observable
private final class SpotifyPlayer {
    let api: SpotifyAPI
    var playback: SpotifyPlayback?
    var pending = false
    var failure: String?
    var unavailable: String?
    var sampledAt = Date.now
    private var revision = 0

    init(session: SpotifySession) { api = SpotifyAPI(session: session) }

    func refresh() async {
        revision &+= 1
        let request = revision
        do {
            let state = try await api.playback()
            guard request == revision, !Task.isCancelled else { return }
            sampledAt = .now
            playback = state
            unavailable = nil
        } catch {
            guard request == revision, !Task.isCancelled else { return }
            playback = nil
            unavailable = message(error)
        }
    }

    func send(_ action: SpotifyAction) {
        guard !pending else { return }
        pending = true
        revision &+= 1
        Task {
            defer { pending = false }
            do {
                try await api.control(action)
                // Connect acknowledges commands before the active device updates its state.
                try await Task.sleep(for: .milliseconds(500))
                await refresh()
            } catch is CancellationError { }
            catch {
                failure = message(error)
                if case .http(404) = error as? SpotifySession.Failure { playback = nil }
            }
        }
    }
}

private struct SpotifyLibrary: View {
    let session: SpotifySession
    @Environment(\.scenePhase) private var phase
    @State private var player: SpotifyPlayer
    @State private var term = ""
    @State private var confirm = false
    private var query: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(session: SpotifySession) {
        self.session = session
        _player = State(initialValue: SpotifyPlayer(session: session))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if query.isEmpty {
                    SpotifyPages(load: player.api.saved, empty: S("Save an album in Spotify or search above.")) {
                        albumGrid($0)
                    }
                } else {
                    SpotifySearch(term: query)
                }
            }
            .navigationTitle(query.isEmpty ? S("Saved albums") : S("Search"))
            .searchable(text: $term, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: S("Albums and songs"))
            .toolbar {
                ToolbarItem(placement: .principal) { SpotifyLogo() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(S("Disconnect"), systemImage: "person.crop.circle") { confirm = true }
                        .confirmationDialog(S("Disconnect Spotify?"), isPresented: $confirm, titleVisibility: .visible) {
                            Button(S("Disconnect"), role: .destructive) { session.disconnect() }
                        }
                }
            }
            .navigationDestination(for: SpotifyAlbum.self) { album in
                ScrollView {
                    albumCover(album)
                        .frame(maxWidth: 320).padding(.top, 12)
                    Link(destination: album.link) {
                        VStack(spacing: 6) {
                            Text(album.name).font(.title2.bold())
                            Text(album.artist).foregroundStyle(.secondary)
                        }.multilineTextAlignment(.center)
                    }
                    Button(S("Play album"), systemImage: "play.fill") { player.send(.album(album)) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding(.vertical, 12)
                        .disabled(player.pending)
                    SpotifyPages(load: { try await player.api.tracks(album: album, offset: $0) },
                                 empty: S("No tracks available.")) {
                        SpotifyTracks(tracks: $0, album: album)
                    }
                }
                .padding(.horizontal, 20)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .principal) { SpotifyLogo() } }
            }
        }
        .safeAreaInset(edge: .bottom) { SpotifyBar() }
        .environment(player)
        .tint(.primary)
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                if !player.pending { await player.refresh() }
                let delay: Duration = player.playback == nil ? .seconds(60) : .seconds(15)
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
        .alert("Spotify", isPresented: Binding(get: { player.failure != nil }, set: { if !$0 { player.failure = nil } })) {
            Link(S("Open Spotify"), destination: spotifyURL)
            Button(S("OK"), role: .cancel) { player.failure = nil }
        } message: { Text(player.failure ?? "") }
    }
}

private struct SpotifyPages<Item, Content: View>: View {
    let load: (Int) async throws -> SpotifyPage<Item>
    let empty: String
    @ViewBuilder let content: ([Item]) -> Content
    @State private var items: [Item] = []
    @State private var offset: Int? = 0
    @State private var loading = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 16) {
            content(items)
            if loading || (offset == 0 && failure == nil) {
                ProgressView().padding()
            } else if let failure {
                Text(failure).multilineTextAlignment(.center)
                Button(S("Retry")) { Task { await more() } }
            } else if offset != nil {
                Button(S("Load more")) { Task { await more() } }.buttonStyle(.bordered)
            } else if items.isEmpty {
                Text(empty).foregroundStyle(.secondary).padding()
            }
        }
        .task { if offset == 0 { await more() } }
    }

    private func more() async {
        guard let offset, !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let page = try await load(offset)
            try Task.checkCancellation()
            items.append(contentsOf: page.items)
            self.offset = page.nextOffset
        } catch {
            if !Task.isCancelled { failure = message(error) }
        }
    }
}

private struct SpotifySearch: View {
    @Environment(SpotifyPlayer.self) private var player
    let term: String
    @State private var result: SpotifyResults?
    @State private var errorText: String?
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 20) {
            if let result {
                if result.tracks.isEmpty && result.albums.isEmpty {
                    Text(S("No results")).foregroundStyle(.secondary)
                }
                albumGrid(result.albums)
                SpotifyTracks(tracks: result.tracks, album: nil).padding(.horizontal, 20)
            } else if let errorText {
                Text(errorText)
                Button(S("Retry")) { retry += 1 }
            } else {
                ProgressView()
            }
        }.padding(.vertical, 12)
        .task(id: [term, String(retry)]) {
            errorText = nil
            result = nil
            do {
                try await Task.sleep(for: .milliseconds(350))
                let matches = try await player.api.search(term)
                try Task.checkCancellation()
                result = matches
            } catch {
                if !Task.isCancelled { errorText = message(error) }
            }
        }
    }
}

private func albumCover(_ album: SpotifyAlbum) -> some View {
    Color.secondary.opacity(0.08).aspectRatio(1, contentMode: .fit)
        .overlay {
            AsyncImage(url: album.cover) { phase in
                if let image = phase.image { image.resizable().scaledToFit() }
                else { Image(systemName: "opticaldisc").foregroundStyle(.secondary) }
            }
        }.accessibilityHidden(true)
}

private func albumGrid(_ albums: [SpotifyAlbum]) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 14)], spacing: 20) {
        ForEach(albums.indices, id: \.self) { index in
            let album = albums[index]
            VStack(alignment: .leading, spacing: 6) {
                NavigationLink(value: album) { albumCover(album) }
                    .accessibilityLabel(album.name)
                Link(destination: album.link) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(album.name).font(.headline)
                        Text(album.artist).font(.subheadline).foregroundStyle(.secondary)
                    }.lineLimit(1)
                }
            }
        }
    }.padding(.horizontal, 20)
}

private struct SpotifyTracks: View {
    @Environment(SpotifyPlayer.self) private var player
    let tracks: [SpotifyTrack]
    let album: SpotifyAlbum?

    var body: some View {
        LazyVStack(spacing: 4) {
            ForEach(tracks.indices, id: \.self) { index in
                let track = tracks[index]
                HStack(spacing: 12) {
                    Button {
                        player.send(.play(track, album: album))
                    } label: {
                        HStack(spacing: 12) {
                            if album == nil, let cover = track.album {
                                albumCover(cover).frame(width: 44)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.name).font(.body.weight(.medium))
                                Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                            }.lineLimit(1)
                            Spacer()
                            if let duration = track.durationMs {
                                Text(musicTime(Double(duration) / 1000)).font(.caption.monospacedDigit())
                            }
                        }.frame(minHeight: 52).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(player.pending || track.isPlayable == false)
                    Link(destination: track.link) { Image(systemName: "arrow.up.right").frame(width: 44, height: 44) }
                        .accessibilityLabel(S("Open Spotify"))
                }
            }
        }
    }
}

private struct SpotifyBar: View {
    @Environment(SpotifyPlayer.self) private var player
    @State private var seek: Double?
    var body: some View {
        VStack(spacing: 8) {
            if let state = player.playback, let track = state.item {
                HStack(spacing: 0) {
                    Link(destination: track.link) {
                        HStack {
                            if let album = track.album { albumCover(album).frame(width: 44) }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.name).font(.headline)
                                Text(track.artist).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1)
                            Spacer()
                        }
                    }
                    Group {
                        transport(.previous, "backward.fill", S("Previous"))
                        transport(state.isPlaying ? .pause : .resume, state.isPlaying ? "pause.fill" : "play.fill",
                                  state.isPlaying ? S("Pause") : S("Play"))
                        transport(.next, "forward.fill", S("Next"))
                    }.disabled(player.pending || state.device?.isRestricted == true)
                }
                if let duration = track.durationMs, duration > 0 {
                    TimelineView(.animation(minimumInterval: 1, paused: !state.isPlaying)) { context in
                        let elapsed = state.isPlaying ? context.date.timeIntervalSince(player.sampledAt) : 0
                        let position = Double(state.progressMs ?? 0) + max(0, elapsed * 1000)
                        Slider(value: Binding(get: { min(Double(duration), seek ?? position) }, set: { seek = $0 }),
                               in: 0...Double(duration)) { editing in
                            if !editing, let seek {
                                player.send(.seek(Int(seek)))
                                self.seek = nil
                            }
                        }
                        .accessibilityLabel(S("Playback position"))
                        .disabled(player.pending || state.device?.isRestricted == true)
                    }
                    .onChange(of: track.id) { seek = nil }
                }
            } else {
                HStack(spacing: 20) {
                    Link(S("Open Spotify"), destination: spotifyURL).font(.headline)
                    Button(S("Retry"), systemImage: "arrow.clockwise") {
                        Task { await player.refresh() }
                    }.labelStyle(.iconOnly)
                }
                Text(player.unavailable ?? S("Play a song in Spotify to activate a device."))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity).padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 14).padding(.bottom, 6)
    }

    private func transport(_ action: SpotifyAction, _ icon: String, _ label: String) -> some View {
        Button { player.send(action) } label: {
            Image(systemName: icon).frame(width: 44, height: 44)
        }.buttonStyle(.pressShrink).accessibilityLabel(label)
    }
}
