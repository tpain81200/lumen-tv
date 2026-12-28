# Lumen TV: Modern IPTV Player

A TV player for IPTV services (Xtream Codes logins and M3U playlists): live
channels with a TV guide, favourites and search, plus the provider's movies
and series. It comes in two parts:

- **The Lumen TV server** (`server/`, Dart + ffmpeg, runs in Docker). It signs
  in to your IPTV services, loads the channel list and guide, and relays the
  streams. It also serves the website version of the player. Your provider
  logins stay on the server; the apps never see them.
- **The apps** (`lumen_tv/`, Flutter): Android TV (built for a remote: D-pad,
  OK, Back), Android phones and tablets, Linux desktop, and the website.

`lumen_core/` is the code both share: playlist and guide parsers, search and
the data models.

You can also use the Android and Linux apps without a server, signed straight
in to one Xtream Codes provider (pick "Xtream login" instead of "Lumen TV
server" on the sign-in screen). Shared favourites, several services and the website need the server.

## Screenshots

![Home: what's on now, favourite and suggested channels](docs/screenshots/home.jpg)

| | |
| --- | --- |
| ![TV guide with the channel playing in the corner](docs/screenshots/guide.jpg)<br>Guide | ![Full-screen player with pause, rewind and Go live](docs/screenshots/player.jpg)<br>Live TV |
| ![Movies, with a large preview of the selected one](docs/screenshots/movies.jpg)<br>Movies | ![A show's page: the channels showing it and its seasons](docs/screenshots/series.jpg)<br>A show's page |
| ![My Shows: followed shows on now and coming up](docs/screenshots/my-shows.jpg)<br>My Shows | ![Home, Live and Movies on a phone](docs/screenshots/phone.png)<br>On a phone |

The channels, shows and artwork in these pictures are made up. Lumen TV comes
with no channels or content: you add your own service.

## Features

- Guide grid, channel list with groups, and search across channels and shows.
- Favourites (hold OK on a channel) that you can put in any order. In the
  Favourites group, hold OK on a channel, choose **Move**, then press Up/Down
  and OK. With the server, favourites are shared by every device.
- Pinned groups (hold OK on a group), and topics the app makes itself (Sports,
  News, Movies, Kids) from every group, with your own region first.
- Pause, rewind and "Go live" on live TV, as far back as when the channel was
  started: up to 30 minutes, or 450 MB, whichever comes first (the server
  keeps it in memory). Needs the server; with a direct Xtream login only
  short pauses work. Remote: OK pauses, Left/Right skip (hold to go faster).
- Quick guide over the picture (hold OK, or G on a keyboard): recent channels,
  favourites, topics and your group, with what's on now and next.
- Home: favourites, suggested channels (from what you watch, pin and follow), and
  popular movies and series.
- My Shows: follow a show to see when it's on in the next 24 hours, and set
  reminders that pop up on every device that has the app open. In the guide,
  press OK on a later show, or hold OK on one that's on now.
- Search lists each show once: its page has the channels showing it now and
  later, and its seasons if it's on demand.
- Home also has rows for games being played now (replays left out, the biggest
  first), and the best-known films and shows on now.
- What's on has a picture on Home, Live and My Shows: from the on-demand titles,
  TMDB (with a key; without a server, set it in the app's Settings), or both teams' logos for a game (from ESPN's public team
  lists; `dart run tool/update_teams.dart` in `lumen_core/` refreshes them). This product uses the TMDB API but is not endorsed or certified by TMDB.
- The categories above the guide can be reordered, hidden and added to with
  Edit, the last button in the row.
- A show's page and My Shows also list 24/7 channels that play it, found by
  name since they have no listings.
- Movies and series (Xtream logins): rows by group with a large preview of
  whatever is selected, a page per title with seasons and episodes, Continue
  watching, and search. With a free TMDB key, Popular and every genre are
  sorted by real popularity (how many people rated a title, and how well);
  the server fetches TMDB's lists once a day. The player skips with Left/Right (hold to go faster),
  remembers where you stopped on every device, picks audio and subtitle
  tracks (Down), and offers the next episode at the end. The apps play the
  provider's file through the server, so seeking is instant; the website gets
  a converted stream that restarts at the new point when you skip far ahead.
- Home: what's on now in a large preview (the live picture when a channel is
  playing), then favourite channels with what they're showing, Continue
  watching, and new movies and series. Pages are tabs along the top (Home,
  Live, Guide, Movies, Series, Search). TV remote: Back returns to what's
  playing; hold Back (or press Up at the top of a page) for the tabs.
- Several IPTV services on one server; switch between them in Settings (the
  gear at the top right).
- Android TV home screen: up to 12 favourites are published to Android TV's
  standard TvProvider as a "Favorite channels" preview row, with full-screen
  artwork and what's on now. Picking one opens that channel full screen.
- Phones: picture-in-picture while something plays.

## 1. Set up the server

You need Docker with Compose on the machine that will run it, and Flutter on
the machine you build with (it can be the same one).

1. Build the website and collect the server's files:

   ```bash
   deploy/assemble.sh
   ```

   This builds the web app and puts everything the Docker image needs in
   `deploy/context/`. If the server is another machine, copy the whole
   `deploy/` folder there afterwards.

2. In `deploy/`, make the settings and compose files:

   ```bash
   cd deploy
   cp .env.example .env && chmod 600 .env
   cp docker-compose.example.yml docker-compose.yml
   mkdir -p data cache && sudo chown 1000:1000 data cache
   ```

   Edit `.env`: add at least one service (an Xtream login, or an M3U playlist
   URL with an optional XMLTV guide URL), choose the login for the apps
   (`LUMEN_APP_USER`, `LUMEN_APP_PASSWORD`), and set `LUMEN_SESSION_SECRET` to
   the output of `openssl rand -hex 32`. Set your time zone in
   `docker-compose.yml`.

3. Start it:

   ```bash
   docker compose up -d --build
   ```

   The server listens on port 8097. Open `http://<server-address>:8097` in a
   browser and sign in with the login from `.env`.

**Using it from outside your home network:** put it behind a reverse proxy
with HTTPS (Caddy, Nginx Proxy Manager, Traefik...) and point a domain at it.
The server trusts the proxy's forwarded client address only when the proxy is
on a private network address. Sign-in attempts are rate-limited per address.

**Sending provider traffic through a VPN:** run the container in a VPN
container's network (see the comment at the end of
`docker-compose.example.yml`). With Mullvad, `LUMEN_REQUIRE_MULLVAD=true`
makes the server refuse to start streams unless its traffic really leaves
through Mullvad, so nothing leaks if the VPN drops.

**Updating:** pull the new code, run `deploy/assemble.sh` again, then
`docker compose up -d --build` in `deploy/`.

Settings (in `.env`):

| Setting | What it does |
| --- | --- |
| `LUMEN_SOURCE_<n>_NAME` | Name of service *n* (1 to 20) |
| `LUMEN_SOURCE_<n>_XTREAM_SERVER` / `_USERNAME` / `_PASSWORD` | An Xtream Codes login |
| `LUMEN_SOURCE_<n>_PLAYLIST_URL` / `_EPG_URL` | An M3U playlist and optional XMLTV guide |
| `LUMEN_APP_USER` / `LUMEN_APP_PASSWORD` | The login for the website and the apps |
| `LUMEN_SESSION_SECRET` | Signs login cookies (32+ random characters) |
| `LUMEN_REQUIRE_MULLVAD` | `true`: only stream when traffic goes through Mullvad |
| `LUMEN_REFRESH_HOURS` | How often to reload the channel list and guide (default 6) |
| `LUMEN_PORT` | Port to listen on (default 8097) |
| `LUMEN_TMDB_KEY` | Optional free [TMDB](https://www.themoviedb.org/settings/api) key: sorts movies and series by popularity, and finds pictures for what's on |

Services can also be added and removed from the apps (Settings → TV service);
those are kept in `data/`, along with where each movie and episode was left
off (`progress-<service>.json`). Posters are cached in `cache/vodimg`
(kept under 400 MB). Like live channels, a movie uses the one provider
connection: while someone watches one, others can't start something else.

## 2. Build and connect the apps

Install Flutter, then in `lumen_tv/`:

```bash
flutter build apk --release        # Android TV and phones (one APK for both)
flutter build linux --release      # Linux desktop; start it with ./run-linux.sh
```

Install the APK on the TV box (for example with `adb install`, or a file
manager) or phone. On first start, enter the server's address (for example
`192.168.1.20:8097` at home, or `tv.example.com` behind HTTPS) and the login
from `.env`. Plain addresses and IPs use `http://`; names use `https://`
unless you type `http://`.

To have the address filled in already, build with your server's address:

```bash
flutter build apk --release --dart-define=LUMEN_DEFAULT_SERVER=https://tv.example.com
```

The website needs nothing extra: it's served by the server itself.

### Notes for Android TV

- The app turns off Flutter's Impeller renderer, which garbles text on some
  TV boxes (for example the NVIDIA Shield).
- The home-screen row needs a launcher that reads TvProvider preview channels.
  The artwork is served by the app itself through a read-only content
  provider, so it works on launchers without internet access. Without a
  TvProvider (most phones) the feature simply stays off.

## Development

```bash
cd lumen_tv && flutter test          # app tests
cd server && dart test               # server tests
cd lumen_core && dart test           # shared code tests
cd lumen_tv/android && ./gradlew :app:testDebugUnitTest   # Android unit tests
```
