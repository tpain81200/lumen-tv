# Lumen TV: Modern IPTV Player

**Most IPTV players start with a list of channels. Lumen TV starts with what's on.**

An IPTV service can have thousands of channels, with names like "USA ESPN HD"
sorted into dozens of groups. The usual player gives you that list and a guide,
and finding something to watch is up to you. Lumen TV reads the guide for you
and opens on the games, films and shows that are on right now, with pictures,
the way a modern live TV streaming service does.

You bring your own IPTV service: an Xtream Codes login or an M3U playlist.

![Home: the games being played now, with both teams' logos, live scores and the time left](docs/screenshots/home.jpg)

## What makes it different

### You pick a show, not a channel

- **Home is about what's on.** Cards are named after the show, with the channel
  in small print. A film on five channels gets one card, and Lumen picks the
  channel that suits you best: your favourites and the ones you watch first.
- **Search finds shows.** Look up a show and you get one page for it: every
  channel showing it now or later, 24/7 channels that play it, and its seasons
  if your service has it on demand.
- **Follow a show, not a channel.** My Shows tells you when it's on in the next
  24 hours, on any channel, and can remind you when it starts.

### Live TV has artwork

- Many players show posters for movies and series, but live TV stays a list of
  channel logos. In Lumen TV, **what's on live gets a picture too**, on Home, in
  the Live tab and in My Shows.
- Pictures come from your service's own movies and series, then from
  [TMDB](https://www.themoviedb.org/) with a free key. When nothing matches, you
  see the channel's logo.
- TMDB also tells Lumen what people really watch, so "Popular" means popular,
  not just the newest thing your provider added. The rows of popular films and
  shows on now need this key and an Xtream service with movies and series.

![The Live tab: every channel shows a picture of what's on, both teams for a game or a still from the film](docs/screenshots/live.jpg)

### Made for sports

- **Live games** is a row on Home with the games being played now, the biggest
  first. Each card shows both teams' logos and colours, the score, and the
  period and time left, updated about every 30 seconds.
- **Replays are left out.** Sports channels repeat games day and night, and the
  guide lists a replay just like the real thing. Lumen checks ESPN's
  scoreboards to see which games are really being played.
- Covers the NFL, NBA, WNBA, MLB, NHL, college football and basketball, and
  the big football (soccer) leagues. UFC, golf, racing and tennis are there too,
  going by the guide and without scores.

### How it compares

| | Typical IPTV player | Lumen TV |
| --- | --- | --- |
| Opens on | Channel groups or a guide | Games, films and shows on now |
| A card or row is | A channel | A show, on the best channel for you |
| Live TV looks like | Channel logos and text | Pictures of what's on |
| The same show on five channels | Five entries | One |
| Finding a game | Look through the sports channels | The Live games row, with scores and without replays |

The channel list and the full guide grid are still there when you want them.

**What it doesn't do:** record, play several channels at once, or open your
provider's catch-up archive. If you need those, a player like TiviMate is a
better fit.

## More screenshots

| | |
| --- | --- |
| ![TV guide with the channel playing in the corner](docs/screenshots/guide.jpg)<br>Guide | ![Full-screen player with pause, rewind and Go live](docs/screenshots/player.jpg)<br>Live TV |
| ![Movies, with a large preview of the selected one](docs/screenshots/movies.jpg)<br>Movies | ![A show's page: the channels showing it and its seasons](docs/screenshots/series.jpg)<br>A show's page |
| ![My Shows: followed shows on now and coming up](docs/screenshots/my-shows.jpg)<br>My Shows | ![Home, Live and Movies on a phone](docs/screenshots/phone.png)<br>On a phone |

**About these pictures:** the games and scores were real, taken on 31 December
2026. Most channel names are real too, but the listings are examples, not always
what those channels were showing. Lumen TV comes with no channels or content, and
isn't connected to any channel, league or team shown: names and logos belong to
their owners. You add your own service.

<details>
<summary>Picture credits</summary>

Stills are cropped, with titles added to the posters.

- *Big Buck Bunny*, *Sintel* and *Tears of Steel*: © Blender Foundation,
  [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/)
- *Spring*: © Blender Foundation, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)
- *Elephants Dream*: © Blender Foundation / Netherlands Media Art Institute,
  [CC BY 2.5](https://creativecommons.org/licenses/by/2.5/)
- *Charade*, *His Girl Friday*, *Night of the Living Dead* and *A Trip to the
  Moon*: public domain in the United States, via Wikimedia Commons
- The other films and shows, and their artwork, are made up, as are the channels
  on the show's page and in My Shows.

</details>

## How it works

Lumen TV comes in two parts:

- **The apps** (`lumen_tv/`, Flutter): Android TV (built for a remote: D-pad,
  OK, Back), Android phones and tablets, Linux desktop, and the website.
- **The Lumen TV server** (`server/`, Dart + ffmpeg, runs in Docker). It signs
  in to your IPTV services, loads the channel list and guide, finds what's on,
  and relays the streams. It also serves the website version of the player.
  Your provider logins stay on the server; the apps never see them.

**No server?** The Android and Linux apps also work without one, signed straight
in to one Xtream Codes provider: pick "Xtream login" on the sign-in screen. You
still get the pictures and the rows of what's on. Shared favourites, several
services, long rewind and the website need the server.

`lumen_core/` is the code both share: playlist and guide parsers, search,
finding games and pictures, and the data models.

## All features

**Home and finding things**

- A large preview of whatever is selected (the live picture when a channel is
  playing), then your favourite channels, suggested channels (from what you
  watch, pin and follow), Live games, popular movies and shows on now, and
  popular on-demand movies and series.
- Search across channels, shows, movies and series.
- My Shows: followed shows, with reminders that pop up on every device that has
  the app open. In the guide, press OK on a later show, or hold OK on one that's
  on now.

**Live TV**

- Pause, rewind and "Go live", as far back as when the channel was started: up
  to 30 minutes, or 450 MB, whichever comes first (the server keeps it in
  memory). With a direct Xtream login only short pauses work. Remote: OK
  pauses, Left/Right skip (hold to go faster).
- Quick guide over the picture (hold OK, or G on a keyboard): recent channels,
  favourites, topics and your group, with what's on now and next.
- Guide grid with categories you can reorder, hide and add to (Edit, the last
  button in the row).
- Topics the app makes itself (Sports, News, Movies, Kids) from every group,
  with your own region first, and pinned groups (hold OK on a group).
- Favourites (hold OK on a channel), in any order: in the Favourites group, hold
  OK on a channel, choose **Move**, then press Up/Down and OK. With the server
  they're shared by every device.

**Movies and series** (Xtream logins)

- Rows by group with a large preview, and a page per title with seasons and
  episodes. With a free TMDB key, Popular and every genre are sorted by how many
  people rated a title, and how well.
- The player remembers where you stopped on every device, picks audio and
  subtitle tracks (Down), skips with Left/Right (hold to go faster) and offers
  the next episode at the end.

**Devices**

- Android TV home screen: up to 12 favourites in a "Favorite channels" row, with
  what's on now. Picking one opens that channel full screen.
- Phones: picture-in-picture while something plays.
- TV remote: Back returns to what's playing; hold Back (or press Up at the top of
  a page) for the tabs.
- Several IPTV services on one server; switch between them in Settings (the gear
  at the top right).

Team logos and scoreboards come from ESPN's public pages, which aren't an
official service and could change; without them Lumen TV goes by the guide. This
product uses the TMDB API but is not endorsed or certified by TMDB. Lumen TV
isn't connected to ESPN, the leagues or any other company named here.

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

The lists of teams and their logos are built in; `dart run tool/update_teams.dart`
in `lumen_core/` refreshes them.
