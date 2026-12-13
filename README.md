# Spotify Island

A small, personal "Dynamic Island" for the MacBook notch that shows and controls Spotify,
in the spirit of [Tuneful](https://tuneful.app/). Native Swift/SwiftUI, no dependencies.

- **Collapsed:** album art on the left of the notch, animated equalizer on the right.
- **Hover the notch to expand:** title/artist, a draggable progress bar (seek), previous / play-pause / next,
  shuffle, repeat, **loop this song**, a volume bar, and a **playlist browser** (pick a playlist,
  then tap any song to play it inside that playlist).
- **Right-click** the expanded island for: Open at Login, Connect/Disconnect Spotify account, Quit.
- Shows itself only while Spotify is running and hides when Spotify quits. It opens at login
  by itself (turned on the first time it runs), so you never launch it by hand.

Requires macOS 14 (Sonoma) or later and the Spotify desktop app. Works on Macs without a notch
too: it draws a small black pill in the middle of the menu bar.

## Build and install

You need Xcode or the Command Line Tools (`xcode-select --install`).

```bash
mkdir -p ~/Developer && cd ~/Developer
```

```bash
git clone https://github.com/PranavKunisetty/Mac_Dynamic_Island.git
```

```bash
cd Mac_Dynamic_Island && ./scripts/build-app.sh --install
```

This builds `build/Spotify Island.app`, copies it to `~/Applications` and starts it.
The first time you press a control, macOS asks **"Spotify Island wants to control Spotify"**: click **OK**.
If you clicked "Don't Allow", turn it on in *System Settings › Privacy & Security › Automation*.

## Updating

Changes arrive as pull requests. Merge one on GitHub, then on your Mac:

```bash
cd ~/Developer/Mac_Dynamic_Island && git pull && ./scripts/build-app.sh --install
```

That pulls the change, rebuilds, replaces the installed app and restarts it.

**Keep the "control Spotify" permission across updates.** macOS remembers that permission per
code signature. The build script automatically signs with your **Apple Development** certificate
if you have one, and then you approve it only once. To get a free one: Xcode › Settings › Accounts,
add your Apple ID, then *Manage Certificates… › + › Apple Development*. Without it the app is
signed ad-hoc and macOS asks again after each update. The script prints which one it used.
The first signed build may ask to let `codesign` use the key: click **Always Allow**.

Each push to GitHub also builds the app on a macOS runner (Actions tab › latest run › `SpotifyIsland` artifact).
That download is not notarized, so run `xattr -dr com.apple.quarantine "Spotify Island.app"` before opening it,
or just build it yourself with the script.

## Playlist browser (optional, one-time setup)

Play/pause/skip/seek/shuffle/repeat/volume need **no** setup. Only browsing playlists uses the
Spotify Web API, which needs your own (free) developer app:

1. Go to <https://developer.spotify.com/dashboard> and **Create app** (any name and description).
2. Add the Redirect URI **`http://127.0.0.1:8974/callback`** exactly, and tick **Web API**.
3. Copy the app's **Client ID**.
4. Hover the island, click the playlist button (♫), click **Set Client ID…**, paste, then **Connect Spotify**.
   Your browser opens Spotify's login, and you can close the tab afterwards.

Songs you pick in the browser are started through the Web API, so Spotify plays them without
its window coming forward (or macOS switching to the desktop Spotify is on). If that ever fails,
the island falls back to AppleScript and then sends focus back to the app you were in.
If you connected before this existed, the browser shows a **Reconnect** button once.

No client secret is used (PKCE login). The token can read your playlists and start playback, and is
stored in `~/Library/Application Support/SpotifyIsland/token.json`, readable only by you.

Spotify limits as of 2026 for this kind of personal app ("Development Mode"):
the app owner needs **Spotify Premium**, and Spotify only returns the songs of playlists you
**own or collaborate on**. For playlists you merely follow, the island still lists them and
the **Play** button still works, but the song list is not available.

## How it works (research notes)

| Need | How it's done | Why |
|---|---|---|
| Now playing, play/pause, next/prev, seek, shuffle, repeat, volume, play a song | Spotify's **AppleScript** dictionary (`player state`, `player position`, `current track`, `artwork url`, `shuffling`, `repeating`, `sound volume`, `play track … in context …`) | Local, instant, no account, no Premium, no network |
| Updates without polling | Spotify posts the `com.spotify.client.PlaybackStateChanged` **distributed notification** on every state change; the app reads details only then | ~0% CPU when idle |
| Show only when Spotify runs | `NSWorkspace` launch/terminate notifications; the app never sends AppleScript unless Spotify is already running (a `tell` would otherwise launch it) | |
| Notch position and size | `NSScreen.safeAreaInsets` + `auxiliaryTopLeftArea`/`auxiliaryTopRightArea` | Exact notch width on every MacBook model |
| Floating over the menu bar on all Spaces and over full-screen apps | Borderless, non-activating `NSPanel` at `mainMenu + 3` level, `canJoinAllSpaces` + `fullScreenAuxiliary`, never key | Never steals focus from the app you're typing in |
| Hover to expand | Global `mouseMoved` event monitor with a rectangle check (no Accessibility permission needed) | The window ignores clicks while collapsed, so the menu bar keeps working |
| Equalizer animation | Core Animation layers with a capped frame rate | Rendered by the window server, not the app's CPU |
| Progress bar | SwiftUI `TimelineView`, 2 updates/s, only while expanded and playing | |
| Loop one song | Done in the app: just before the song ends it seeks back to 0 (plus a safety net for crossfade) | Spotify's AppleScript only exposes repeat on/off, not "repeat one"; the Web API's repeat-one endpoint needs Premium |
| Playing a song from a playlist | Web API `PUT /v1/me/player/play` on this Mac's Spotify Connect device, falling back to AppleScript | AppleScript's `play track` makes Spotify bring its window forward (and switch Spaces) |
| Playlists | Spotify Web API (`/v1/me/playlists`, `/v1/playlists/{id}/items`) with PKCE login on a `127.0.0.1` loopback redirect | AppleScript can't list playlists. Spotify no longer allows `localhost` redirect URIs, only `127.0.0.1` |
| Launch at login | `SMAppService.mainApp` | |

Expected footprint: no Dock icon, no menu bar item, ~0% CPU while idle or collapsed, and
roughly 30–50 MB of memory (mostly SwiftUI and the album art).

### Limits

- **Repeat** toggles Spotify's normal repeat (playlist/album). **Loop this song** is the island's own
  repeat-one; Spotify's app won't show it as "repeat one".
- With a long crossfade, loop-one may let a second or two of the next song through before jumping back.
- Liking songs and showing the queue would need more Web API scopes and endpoints that Spotify has been
  restricting for personal apps. They're left out for now.

## Project layout

```
Package.swift                     Swift package (no Xcode project needed)
Resources/Info.plist              App bundle info: background app, Automation usage text
scripts/build-app.sh              Builds and signs the .app, optional install
Sources/SpotifyIsland/
  main.swift, AppDelegate.swift   App entry, single instance, Edit menu, open at login
  SpotifyController.swift         AppleScript bridge, notifications, loop-one, artwork
  SpotifyAPI.swift                Web API, PKCE login, loopback redirect, playlists
  NotchPanel.swift                The notch window, placement, hover expand/collapse
  IslandViews.swift               Collapsed/expanded UI, scrubber, controls, equalizer
  LibraryViews.swift              Playlist and song browser
```
