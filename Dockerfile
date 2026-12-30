# syntax=docker/dockerfile:1

# Build: läuft immer nativ, das Ergebnis (JS/HTML) ist plattformunabhängig
FROM --platform=$BUILDPLATFORM node:26-bookworm-slim AS build
WORKDIR /src
ENV CI=true HUSKY=0
COPY . .
RUN npm install -g "$(node -p "require('./package.json').packageManager")"
RUN pnpm install --frozen-lockfile

ARG VITE_APP_SONGS_URL=""
ENV VITE_APP_SONGS_URL=$VITE_APP_SONGS_URL
# Ohne VITE_APP_PRERENDER, damit kein Chromium nötig ist
RUN pnpm exec vite build \
 && rm -f build/allkaraoke_party/.dev.vars \
 && node -p "require('./package.json').devDependencies.wrangler" > build/wrangler-version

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
CMD ["npx", "wrangler", "dev", "-c", "build/allkaraoke_party/wrangler.json", \
     "--ip", "0.0.0.0", "--port", "3000", "--persist-to", "/data", \
     "--show-interactive-dev-session=false"]
