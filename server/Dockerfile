FROM node:22-bookworm-slim AS build
WORKDIR /build
COPY package*.json ./
RUN npm ci --no-audit --no-fund
COPY src src
COPY web web
COPY tsconfig*.json schema.sql ./
COPY public public
RUN npm run build && npm prune --omit=dev --no-audit --no-fund

FROM mwader/static-ffmpeg:8.0.1@sha256:252705ff88532fa338e7065c21792756552f8fe7c212f84bc503d3c340689594 AS tools
FROM node:22-bookworm-slim
COPY --from=tools /ffmpeg /ffprobe /usr/local/bin/
RUN mkdir -p /data/media && chown node:node /data/media
WORKDIR /srv/lumado
COPY COPYING.AGPLv3 ./
COPY --from=build /build/package.json /build/schema.sql ./
COPY --from=build /build/node_modules node_modules
COPY --from=build /build/dist dist
COPY --from=build /build/public public
ENV NODE_ENV=production PORT=8080 BIND=0.0.0.0 LOCAL_STORAGE_PATH=/data/media MALLOC_ARENA_MAX=2
EXPOSE 8080
USER node
CMD ["node","dist/index.js"]
