# syntax=docker/dockerfile:1

# Build: läuft immer nativ, das Ergebnis (JS/HTML) ist plattformunabhängig
FROM --platform=$BUILDPLATFORM node:26-bookworm-slim AS build
WORKDIR /src
ENV CI=true HUSKY=0
COPY . .
RUN npm install -g "$(node -p "require('./package.json').packageManager")"
RUN pnpm install --frozen-lockfile

# Ohne VITE_APP_PRERENDER, damit kein Chromium nötig ist
RUN pnpm exec vite build \
 && rm -f build/allkaraoke_party/.dev.vars \
 && node -p "require('./package.json').devDependencies.wrangler" > build/wrangler-version

# Index-Generator: nutzt den Parser der App selbst
COPY <<'TS' /src/gen-index.ts
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { getSongPreview } from '~/modules/songs/utils';
import convertTxtToSong from '~/modules/songs/utils/convert-txt-to-song';

const SOURCE = process.env.SONGS_DIR ?? '/songs';
const TARGET = process.env.SONGS_TARGET ?? '/app/build/client/songs';

const findTxt = (dir: string): string[] =>
  readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) return findTxt(path);
    return /\.txt$/i.test(entry.name) ? [path] : [];
  });

// UltraStar-Dateien sind oft Windows-1252 statt UTF-8
const read = (path: string) => {
  const bytes = readFileSync(path);
  let text: string;
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    text = new TextDecoder('windows-1252').decode(bytes);
  }
  return text.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n');
};

rmSync(TARGET, { recursive: true, force: true });
mkdirSync(TARGET, { recursive: true });
const index = new Map<string, object>();

for (const path of existsSync(SOURCE) ? findTxt(SOURCE).sort() : []) {
  try {
    const text = read(path);
    const song = convertTxtToSong(text);
    if (!song.title || !song.artist) throw new Error('#TITLE oder #ARTIST fehlt');
    if (!song.video) throw new Error('kein YouTube-Video (#VIDEO:v=... oder #VIDEOURL)');
    if (!song.tracks.some((t) => t.sections.some((s) => s.type === 'notes'))) throw new Error('keine Noten');
    if (/[\/\\]|\.\./.test(song.id)) throw new Error('ungültige ID');
    if (index.has(song.id)) throw new Error('doppelter Song');
    const shortId =
      song.shortId >= 0 ? song.shortId : parseInt(createHash('sha1').update(song.id).digest('hex').slice(0, 7), 16);
    const lastUpdate = song.lastUpdate ?? statSync(path).mtime.toISOString();
    index.set(song.id, getSongPreview({ ...song, shortId, lastUpdate }));
    writeFileSync(join(TARGET, `${song.id}.txt`), text);
  } catch (error) {
    console.warn(`Übersprungen: ${path}: ${(error as Error).message}`);
  }
}

writeFileSync(join(TARGET, 'index.json'), JSON.stringify([...index.values()]));
console.log(`${index.size} Songs geladen`);
TS
RUN pnpm dlx esbuild@0.28.1 gen-index.ts --bundle --platform=node --format=esm --tsconfig=tsconfig.json --outfile=build/gen-index.mjs

# Laufzeit: nur Wrangler (lokale Cloudflare-Worker-Umgebung) + Build
FROM node:26-bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build /src/build ./build
RUN npm init -y >/dev/null \
 && npm install "wrangler@$(cat build/wrangler-version)" \
 && mkdir /data \
 && chown -R node:node /app /data

ENV CI=true \
    WRANGLER_SEND_METRICS=false \
    X_LOCAL_EXPLORER=false \
    CLOUDFLARE_INCLUDE_PROCESS_ENV=true
USER node
VOLUME /data
EXPOSE 3000
# Erst den Song-Index aus /songs erzeugen, dann den Server starten
CMD ["sh", "-c", "node build/gen-index.mjs && exec npx wrangler dev -c build/allkaraoke_party/wrangler.json --ip 0.0.0.0 --port 3000 --persist-to /data --show-interactive-dev-session=false"]
