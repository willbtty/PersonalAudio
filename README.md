# PersonalAudio

A native SwiftUI iPhone app for your self-hosted [Audiobookshelf](https://www.audiobookshelf.org) server.
It's built to feel like a first-party iOS app: Liquid Glass, a mini player in the tab bar, a full-screen
Now Playing view, lock screen controls and offline downloads.

The headline feature is **automatic server failover**. You give the app a primary address (your domain or home
IP) and a backup address (for example your Tailscale IP). It always uses whichever one answers, and switches
back and forth by itself, even in the middle of a chapter.

## Features

- **Primary + backup server addresses.** Both are probed concurrently and the primary wins whenever it
  answers. Switching happens when you change networks (Wi-Fi ↔ cellular, Tailscale VPN on/off), when a
  request fails, and when the app returns to the foreground. While on the backup, the app checks every
  minute whether the primary is back. Settings shows live status for each address and which one is in use.
- **Home:** Continue Listening, Recently Added, Continue Series, Discover, Listen Again, Recent Series and
  Newest Authors, from your server's personalized shelves. These are cached, so they appear instantly and offline.
- **Library:** Books (grid or list, sort and filter by progress), Series, Authors and Collections, plus search
  across books, series, authors and narrators.
- **Player:**
  - full-screen Now Playing with a chapter-level scrubber, time left in the book, previous/next chapter and
    skip buttons with configurable intervals
  - playback speed from 0.75× to 3×, a sleep timer (minutes or end of chapter, with fade-out) and AirPlay
  - lock screen and Control Center controls; headphone double/triple-press skips chapters
  - smart rewind when you resume after a pause
- **Progress sync:** listening sessions are reported to Audiobookshelf every 15 seconds and on pause, so
  progress and listening stats show up in the web UI and other apps.
- **Bookmarks:** add, rename and delete them. They sync with Audiobookshelf's own bookmarks.
- **Offline downloads:** downloads run in the background and continue while the app is suspended.
  Downloaded books play with no connection. Progress and bookmarks made offline are queued and uploaded
  when the server is reachable again.

## Requirements

- Xcode 26 or later
- An iPhone running iOS 26 or later
- An Audiobookshelf server (tested against the v2.x API; works with both the new JWT login in 2.26+ and older
  servers' API tokens)

## Getting started

1. Open `PersonalAudio.xcodeproj` in Xcode.
2. Select the **PersonalAudio** target. Under **Signing & Capabilities**, choose your Team and, if needed,
   change the bundle identifier (`com.personalaudio.app`) to something unique.
3. Connect your iPhone and press **Run**.
4. In the app, enter:
   - **Server Address:** what you normally use, e.g. `https://abs.example.com` or `http://192.168.1.20:13378`
   - **Backup Address:** e.g. your Tailscale IP `http://100.101.102.103:13378` or MagicDNS name
     `http://nas.tailnet-name.ts.net:13378`
   - your Audiobookshelf username and password

   Use **Test Connection** to check that both addresses answer before you sign in.

If you leave out the scheme, the app assumes `http://` for IP addresses, `.local` names and single-word
hostnames, and `https://` for everything else. Reverse-proxy sub-paths (`https://example.com/audiobookshelf`)
are supported.

> **Free Apple developer accounts:** apps installed with a free account expire after 7 days and need to be
> re-run from Xcode. A paid account (or TestFlight) avoids this.

## How failover works

- `ConnectionManager` holds the ordered address list. It probes `GET /status` on every address in parallel.
  That endpoint needs no login and also confirms the host really is Audiobookshelf. The highest-priority
  address that answers wins. If only the backup has answered, the primary still gets a 1.5 s grace period,
  so a dead home IP never costs you a full timeout.
- Every API request goes through `ABSClient`. On a connectivity error (timeout, connection refused, host not
  found, and so on) it re-resolves and retries once on the new address. A `401` triggers a single shared
  token refresh.
- Audio streams use Audiobookshelf's session-scoped track URL (`/public/session/{id}/track/{n}`). Your login
  token expires after an hour, but these URLs keep working. When the address changes, the player rebuilds its
  queue on the new address at the same position.
- Both addresses must reach the **same** Audiobookshelf server. Your login and playback sessions are shared
  between them.

## Networking notes

Tailscale and LAN addresses are usually plain `http://`, so the app allows non-TLS connections
(`NSAllowsArbitraryLoads` in `Config/Info.plist`). The first time you connect to a LAN address, iOS asks for
**Local Network** permission; allow it.

## Project layout

```
PersonalAudio/
  App/          app entry point, AppModel (wires services together), RootView
  Networking/   ConnectionManager (failover), ABSClient, endpoints, auth token storage, API models
  Playback/     PlayerController (AVQueuePlayer engine), lock screen integration, sleep timer, timeline math
  Downloads/    background download manager
  Sync/         offline sync queue
  Images/       authenticated, cached cover loader
  Components/   shared views (covers, tiles, rows, routes)
  Features/     Home, Library, Item detail, Now Playing, Search, Downloads, Settings, Onboarding
PersonalAudioTests/   unit tests (Swift Testing)
Config/Info.plist     background audio, ATS and local network settings
```

The Xcode project uses folder-synchronized groups, so new files added under `PersonalAudio/` are picked up
automatically.

## Tests and CI

GitHub Actions (`.github/workflows/ios.yml`) builds the app and runs the unit tests on an iOS simulator for
every push. The tests cover:

- address selection and failover/fail-back
- retry on the backup after a connection error
- single-flight token refresh
- URL normalization
- JSON decoding against Audiobookshelf response shapes
- track and chapter time mapping
- the sleep timer
- the offline sync queue

A second CI job runs **end-to-end UI tests** against a small mock Audiobookshelf server
(`ci/mock_abs_server.py`, Python standard library only). The main test sets the primary address to a dead
port and the backup to the mock server, then:

1. signs in, which only works if failover to the backup works
2. checks that Settings reports the backup address as in use
3. opens a book and starts streaming
4. confirms the playback position actually advances
5. walks through Now Playing, chapters, the mini player and the library, taking screenshots along the way

To run the unit tests locally: **Product › Test** (⌘U) in Xcode. To run the UI tests locally, start the mock
server first:

```bash
python3 ci/mock_abs_server.py 13378
```

Then run the `PersonalAudioUITests` target. The mock server's login is `demo` / `demo`.
