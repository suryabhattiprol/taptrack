<p align="center"><img src="logo.svg" width="72" alt="TapTrack logo"></p>

# TapTrack

**A community map of water points where the people who use a tap or well report whether it works, so repair crews know which broken ones to fix first.**

Live: **https://taptrack-rho.vercel.app** · SDG 6, target 6.1 (safe and affordable drinking water for all)

![Status map](submission/screenshots/1-status-map-world.png)

## Why

Around 2 billion people still lack safely managed drinking water (WHO/UNICEF JMP, 2023). Often a community has a well or tap, but it has broken down, and the people who could fix it do not know. Survey data is collected every few years and goes out of date. The people who know the current state of a water point are the people who use it every day. TapTrack gives them a one-tap way to say so.

## Features

- **Status map** of 23,014 water points in 206 countries, colored working / broken / unsafe to drink / unknown, on satellite imagery or a street map, with labels on or off.
- **One-tap reporting.** Vote Working, Broken, or Unsafe to drink. With 3 or more votes, the community consensus replaces the survey status.
- **QR stickers.** A printable sticker for every water point; scanning it opens that point so anyone can report on it, with no app or account.
- **Nearest working water.** Click anywhere to find the three closest working water points, with walking distance and round-trip time compared with the 30-minute basic-access limit.
- **Repair priority.** Broken and unsafe points ranked by people served, with CSV export.
- **Population impact map**, **analytics** (by country, age, source type, continent, with 95% Wilson intervals), **filters** by location, source, status and data source, and **add a water point**.

| | |
|---|---|
| ![Water point with votes](submission/screenshots/2-water-point-votes.png) | ![QR sticker](submission/screenshots/3-qr-sticker.png) |
| ![Nearest working water](submission/screenshots/4-nearest-working-water.png) | ![Population impact](submission/screenshots/5-population-impact.png) |
| ![Analytics](submission/screenshots/6-analytics.png) | ![Repair priority](submission/screenshots/7-repair-priority.png) |

## Data

| Source | What | License |
|---|---|---|
| [Water Point Data Exchange (WPdx+)](https://www.waterpointdata.org) | Surveyed rural water points: ~460 per country across 19 countries, plus points around 43 cities | CC BY 4.0 |
| [OpenStreetMap](https://www.openstreetmap.org) via Overpass and Nominatim | Public taps, fountains, water points and wells around every city of 500k+ people and the largest city of every other country | ODbL |
| [GeoNames](https://www.geonames.org) | City locations and populations | CC BY 4.0 |
| Esri World Imagery, [OpenFreeMap](https://openfreemap.org) | Satellite imagery, vector tiles for labels, roads and the street map | See attribution on the map |

The data builders are in [`scripts/`](scripts). The in-app **Methods** tab documents every classification rule, statistic and limitation.

**Demo note:** baseline vote counts are simulated (seeded, loosely following each point's survey status) to show the voting layer at scale. Your own votes are added on top and, until the shared backend is connected, are stored in your browser.

## How it is built

- One static page, [`index.html`](index.html): HTML, CSS and JavaScript with [MapLibre GL JS](https://maplibre.org), no build step.
- Python data builders in [`scripts/`](scripts) write compact JSON to [`data/`](data).
- Optional shared backend: [`supabase/schema.sql`](supabase/schema.sql) (PostgreSQL with Row Level Security, anonymous server-issued sessions, validated functions and rate limits). Fill in `BACKEND` near the top of the script in `index.html` to turn it on.
- Hosted on Vercel.

## Run locally

```bash
python3 -m http.server 8000
```

Then open http://localhost:8000.
