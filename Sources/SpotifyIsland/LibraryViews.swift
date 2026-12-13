import SwiftUI

/// Playlist browser. Needs the optional Spotify Web API connection; playback itself
/// still goes through AppleScript, so it works without Premium on the playback side.
struct LibraryView: View {
    @EnvironmentObject private var api: SpotifyAPI
    @State private var selected: Playlist?

    var body: some View {
        Group {
            if api.clientID.isEmpty {
                LibraryMessage(
                    icon: "key.fill",
                    text: "To browse playlists, create a free app at developer.spotify.com with the redirect URI \(SpotifyConfig.redirectURI), then paste its Client ID.",
                    buttonTitle: "Set Client ID…"
                ) { api.promptForClientID() }
            } else if !api.isAuthorized {
                LibraryMessage(
                    icon: "person.crop.circle",
                    text: api.lastError ?? "Connect your Spotify account to browse your playlists.",
                    buttonTitle: api.isConnecting ? "Waiting for browser…" : "Connect Spotify"
                ) { Task { await api.connect() } }
            } else {
                VStack(spacing: 0) {
                    if !api.canControlPlayback {
                        ReconnectBanner()
                    }
                    if let playlist = selected {
                        PlaylistTracksView(playlist: playlist) { selected = nil }
                    } else {
                        PlaylistListView { selected = $0 }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

struct LibraryMessage: View {
    let icon: String
    let text: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(Color.white.opacity(0.6))
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: action) {
                Text(buttonTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.15)))
            }
            .buttonStyle(PressScaleStyle())
        }
        .padding(20)
    }
}

struct PlaylistListView: View {
    @EnvironmentObject private var api: SpotifyAPI
    let onSelect: (Playlist) -> Void

    init(onSelect: @escaping (Playlist) -> Void) { self.onSelect = onSelect }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(api.playlists) { playlist in
                    Button { onSelect(playlist) } label: {
                        HStack(spacing: 10) {
                            RemoteThumb(url: playlist.imageURL, size: 34)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(playlist.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Text(subtitle(for: playlist))
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.white.opacity(0.5))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.35))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                }
            }
            .padding(.vertical, 6)
        }
        .overlay {
            if api.playlists.isEmpty {
                if api.isLoadingPlaylists {
                    ProgressView().controlSize(.small)
                } else {
                    Text(api.lastError ?? "No playlists found.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
        }
        .task { await api.loadPlaylists() }
    }

    private func subtitle(for playlist: Playlist) -> String {
        var parts: [String] = []
        if let total = playlist.total { parts.append("\(total) songs") }
        if !playlist.owner.isEmpty { parts.append(playlist.owner) }
        return parts.joined(separator: " · ")
    }
}

struct PlaylistTracksView: View {
    @EnvironmentObject private var api: SpotifyAPI
    @EnvironmentObject private var spotify: SpotifyController
    let playlist: Playlist
    let onBack: () -> Void
    @State private var tracks: [PlaylistTrack] = []
    @State private var loading = true
    @State private var message: String?

    init(playlist: Playlist, onBack: @escaping () -> Void) {
        self.playlist = playlist
        self.onBack = onBack
    }

    var body: some View {
        let accent = Color(nsColor: spotify.accent)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                Text(playlist.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button { spotify.playFromLibrary(track: nil, context: playlist.uri, using: api) } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(PressScaleStyle())
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 4)

            if let message {
                Spacer()
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                Spacer()
            } else if loading {
                Spacer()
                ProgressView().controlSize(.small)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(tracks) { track in
                            row(track, accent: accent)
                        }
                    }
                    .padding(.bottom, 6)
                }
            }
        }
        .task(id: playlist.id) {
            loading = true
            do {
                tracks = try await api.tracks(for: playlist)
                message = tracks.isEmpty ? "This playlist is empty." : nil
            } catch {
                message = api.describe(error)
            }
            loading = false
        }
    }

    private func row(_ track: PlaylistTrack, accent: Color) -> some View {
        let isCurrent = spotify.track?.id == track.uri
        return Button { spotify.playFromLibrary(track: track.uri, context: playlist.uri, using: api) } label: {
            HStack(spacing: 10) {
                RemoteThumb(url: track.imageURL, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isCurrent ? accent : Color.white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if isCurrent {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(accent)
                }
                Text(formatTime(track.duration))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.4))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// Logins made before songs were started through the Web API lack the playback permission.
struct ReconnectBanner: View {
    @EnvironmentObject private var api: SpotifyAPI

    var body: some View {
        HStack(spacing: 8) {
            Text("Reconnect so songs play without switching to Spotify.")
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(2)
            Spacer(minLength: 4)
            Button { Task { await api.connect() } } label: {
                Text(api.isConnecting ? "Waiting…" : "Reconnect")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(PressScaleStyle())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.05))
    }
}
