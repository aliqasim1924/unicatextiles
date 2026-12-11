# 🏏 Cricket Live — YouTube streaming with a live scorebar

One person films on an **iPhone** (with a clip-on telephoto lens). Another person scores on a **laptop**.
The scorebar is drawn into the video on the phone and goes straight to **YouTube Live**. You don't need OBS or a capture card.

```
 Laptop (scorer web app) ──writes──▶ Supabase ──realtime──▶ iPhone (CricketCam)
                                                              camera + scorebar ──RTMPS──▶ YouTube Live
```

| Folder | What it is |
|---|---|
| `web/` | Scorer web app (React + Vite). Ball-by-ball scoring, undo, scorecard, banners. Also a browser overlay for OBS if you ever need it. |
| `ios/` | **CricketCam** iPhone app (Swift/SwiftUI). Manual camera controls, lens lock, scorebar compositing, and RTMP/RTMPS straight to YouTube. |
| `supabase/schema.sql` | Database: matches + ball-by-ball events, with realtime and row-level security. |

---

## 1. Supabase (one-time, about 5 minutes)

1. Create a free project at [supabase.com](https://supabase.com).
2. **SQL Editor → New query**: paste all of `supabase/schema.sql` and click **Run**.
3. **Project Settings → API**: copy the **Project URL** and the **anon public** key. Both the laptop and the phone need them.
4. Optional: **Authentication → Providers → Email** → turn off "Confirm email" so the scorer account works straight away.

Why a database? The laptop and the phone are on different networks at the ground (Wi-Fi and 4G). Supabase relays each ball to the phone in under a second. It also keeps every match, so nothing is lost if a device restarts.

## 2. Scorer web app (laptop)

Needs Node.js 18+.

```bash
cd cricket-live/web
cp .env.example .env        # paste your Supabase URL + anon key into .env
npm install
npm run dev                 # open the printed http://localhost:5173
```

Create an account on the first screen, then **+ New match**. Enter the teams, short codes (shown on the bar), colours, overs and players (optional; you can add names while scoring).

To host it instead of running it locally (so any laptop or tablet can score), deploy `web/` to Vercel or Netlify. Build with `npm run build`, output folder `dist`, and add the same two `VITE_` variables in the host's settings.

### Scoring

| Key | Action |
|---|---|
| `0`–`6` | Runs off the bat |
| `W` / `N` / `B` / `L` | Arm wide / no-ball / bye / leg bye, then press the runs |
| `X` | Wicket: choose the type, who's out, the fielder, and runs completed for a run-out |
| `S` | Swap strike |
| `U` or `Backspace` | Undo the last action, as many times as you like |

The app handles strike rotation, end of overs, maidens, all-out, overs complete, the target and the result. After a wicket it asks for the new batter, and at each over end it asks for the next bowler (it won't let the same bowler bowl consecutive overs). Under **On-screen graphics** you can show or hide the bar and post a banner ("Drinks break", "Rain delay"…).

## 3. CricketCam (iPhone)

The phone app has to be built on a **Mac with Xcode 16+** (Apple requires this).

```bash
brew install xcodegen
cd cricket-live/ios
xcodegen generate
open CricketCam.xcodeproj
```

In Xcode: select the **CricketCam** target → **Signing & Capabilities** → pick your Team. A free Apple ID works, but the app expires after 7 days. A paid developer account ($99/yr) lasts a year. Plug in the iPhone, choose it as the run destination, and press **Run** ▶. The first time, the iPhone asks you to trust the developer: **Settings → General → VPN & Device Management**.

Optional: put your Supabase URL and anon key into `ios/CricketCam/Info.plist` (`SupabaseURL`, `SupabaseAnonKey`) before building, so the phone needs no typing.

### First-time phone setup

1. **Settings (gear)** → paste your **YouTube stream key**. It's stored in the iPhone Keychain.
2. **Settings** → **Scorer connection**: Supabase URL and anon key (if not prefilled), then **Save & reconnect**.
3. **Match** → pick the match you created on the laptop.

### YouTube setup (once)

YouTube Studio → **Create → Go live → Stream** tab:
- Copy the **Stream key** (the default reusable key is fine) into the app.
- **Stream latency: Low latency** is a good balance.
- Turn **Auto-start ON** and **Auto-stop OFF**, so a short network drop doesn't end the broadcast. The app reconnects by itself.
- The first time, YouTube can take up to 24 h to enable live streaming on a new channel. Do this before match day.

### Match day

1. Laptop: open the match, select the openers and bowler.
2. Phone: tripod, clip-on lens on, open CricketCam. Set the camera (below) and **lock the lens**.
3. Tap **GO LIVE**. The badge turns red with a timer. YouTube shows the stream within about 10 s.
4. Score on the laptop. The bar updates on the stream within about a second, with pop-ups for FOUR, SIX, WICKET, 50/100, end of innings and the result.

## Camera controls and lens lock

Tap the **Camera** (sliders) button:

- **Lens**: 0.5× / 1× / 3×. Pick the lens your clip-on sits over, then **Lock this lens**. The app only ever uses that one physical camera. Normal camera apps use a "virtual" camera that silently switches lenses in low light or at close range, which ruins a clip-on shot. That can't happen here. While locked, the lens, crop and flip can't be changed by accident, and they're restored the next time you open the app.
- **Crop / zoom**: clip-on lenses often show dark corners. Crop in (1.2–1.6× is typical) until they're gone.
- **Rotate 180° / Mirror**: some telephoto clip-ons flip the image.
- **Conditions presets**: Bright Sun, Overcast, Golden Hour, and Floodlights at 50 Hz or 60 Hz. The floodlight presets lock the shutter at 1/100 s or 1/120 s to stop flicker. They're starting points; fine-tune below.
- **Exposure**: Auto with an EV slider, Lock, or full Manual (ISO and shutter speed). 1/250–1/500 s freezes bat and ball.
- **White balance**: Auto, Lock, or Manual (temperature and tint) with quick buttons. Lock it once the grass looks right so the colour doesn't drift.
- **Focus**: Auto (with "far subjects only"), Lock, or Manual distance with an **Infinity** button. With a 22× lens, set it near infinity, check the stumps are sharp, and leave it.
- **Stabilisation**: Off on a tripod; Standard or Cinematic if handheld or windy.
- Tap the picture to focus and expose at that spot (in Auto modes).

The preview shows **exactly what YouTube receives**, scorebar included. Other buttons: **Mic** mutes ground audio. **Bar** hides the scorebar on the stream just from the phone, for example for a close-up. The scorer can also hide it from the laptop.

## Network and quality tips

- 1080p30 at 6 Mbps suits most 4G/5G. On a weak signal, use 720p at 2.5–4.5 Mbps in Settings.
- The app watches the upload. If it struggles, it lowers the bitrate and drops frames rather than falling behind, then recovers automatically. If the connection drops, it reconnects with back-off and the badge shows **RECONNECTING**.
- Keep the phone on power and in the shade. A heat warning appears if it gets hot. Lowering the bitrate or frame rate helps.
- The phone never sleeps while the app is open.

## Using OBS/vMix instead (optional)

If you ever stream from a computer, add a **Browser Source** (1920×1080) pointing at the overlay URL shown on the scorer page (`…/#/overlay/<match-id>`). The background is transparent.

## Development

```bash
cd web && npm test     # scoring-engine unit tests (vitest)
```

`web/src/lib/engine.ts` holds the cricket rules as pure functions: the event log is replayed into a full match state. `OverlayState` (in `web/src/lib/types.ts`) is the data contract with the phone. Keep it in sync with `ios/CricketCam/Score/OverlayState.swift`.
