# Studio⁺⁹¹ Museum

A live, shared 3D gallery. Visitors walk around a ring of picture frames, hang
their own images, and see each other as beige wisp-avatars in real time.

Built with Three.js + Supabase (auth / DB / storage) + a Cloudflare Worker
using [`partyserver`](https://github.com/cloudflare/partykit) for ephemeral
multiplayer presence.

Live at: https://studiomuseum.vercel.app

## Repo layout

```
museum/                   static site (a single index.html, deployed on Vercel)
  index.html.example      template — copy to index.html and fill in your keys
  pattern.jpg             tileable wall texture
  museum_fav.png          favicon
  supabase_schema.sql     one-time Supabase SQL setup
museum-presence/          Cloudflare Worker that powers the presence channel
  src/index.ts            Durable-Object-based WebSocket server + JWT verify
  wrangler.toml.example   template — copy to wrangler.toml and fill in your ref
  package.json
  tsconfig.json
```

## First-time setup

### 1. Supabase

Create a project on [supabase.com](https://supabase.com), then:

- Authentication → Sign In / Providers → turn ON **Allow anonymous sign-ins**.
- SQL editor → run [`museum/supabase_schema.sql`](museum/supabase_schema.sql).
- Storage → create a bucket named `art`, public, 5 MB limit, `image/*` only. Apply the policies documented at the bottom of the schema file.

### 2. Client config

```
cp museum/index.html.example museum/index.html
```

Then edit `museum/index.html` and fill in:

- `SUPABASE_URL` — e.g. `https://yourref.supabase.co`
- `SUPABASE_ANON_KEY` — the *publishable* / anon key from Supabase dashboard
- `PRESENCE_HOST` — your deployed worker host (see step 3), or `''` to run
  without live multiplayer

### 3. Presence Worker

```
cd museum-presence
cp wrangler.toml.example wrangler.toml
# edit wrangler.toml: set SUPABASE_PROJECT_REF to your ref
npm install
npx wrangler login
npx wrangler deploy
```

The deploy prints a URL like `museum-presence.yoursubdomain.workers.dev` —
paste the host (without the `https://`) back into `PRESENCE_HOST` in
`museum/index.html`.

For local dev: `npx wrangler dev` serves on `http://localhost:8787` and you
set `PRESENCE_HOST = 'localhost:8787'` temporarily.

### 4. Deploy the static site

Any static host works. With Vercel:

```
cd museum
npx vercel --prod
```

## How it works

- **Frames**: 200 canvas picture frames arranged around a Three.js torus.
  The second half of the ring (frames 100–199) visually mirrors the first
  half when a slot is unclaimed, so the gallery looks full even with partial
  occupancy.
- **Claims**: each claim is a row in the `frames` Postgres table with RLS
  allowing public read and own-user inserts only. The image itself lives in
  the `art` Cloud Storage bucket under `{uid}/{frameId}/{uuid}.jpg`.
- **Realtime frame updates**: Supabase Realtime streams INSERT/DELETE events
  on the `frames` table so every client re-renders live.
- **Presence (avatars)**: a Cloudflare Durable Object holds an in-memory room.
  Every ~1s, each connected visitor posts their position/rotation over WebSocket;
  the DO broadcasts to peers (excluding the sender). JWT-gated via Supabase's
  JWKS endpoint at the edge, before the DO even spins up.

## Security notes

- `SUPABASE_ANON_KEY` is a *publishable* key — RLS policies enforce who can
  read/write. Safe to expose to the browser.
- Admin privileges come from rows in the `admin_users` table. Only the
  service-role (dashboard) can manage that table.
- The presence Worker rejects any WebSocket upgrade that lacks a valid
  Supabase access token. No token → no connection.
