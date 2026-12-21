# Lumen TV server: Dart API + ffmpeg, serving the prebuilt Flutter web app.
# Build context: this folder, containing lumen_core/, server/ and web/.
FROM dart:stable AS build
WORKDIR /src
COPY lumen_core ./lumen_core
COPY server ./server
WORKDIR /src/server
RUN mkdir -p /out && dart pub get && dart compile exe bin/server.dart -o /out/lumen-server

FROM debian:trixie-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /out/lumen-server /app/lumen-server
COPY web /app/web
ENV LUMEN_WEB_DIR=/app/web \
    LUMEN_HLS_DIR=/tmp/lumen-hls \
    LUMEN_CACHE_DIR=/cache \
    LUMEN_PORT=8097
USER 1000:1000
EXPOSE 8097
HEALTHCHECK --interval=60s --timeout=5s --start-period=20s \
  CMD bash -c 'exec 3<>/dev/tcp/127.0.0.1/8097 && printf "GET /healthz HTTP/1.0\r\n\r\n" >&3 && grep -q ok <&3'
ENTRYPOINT ["/app/lumen-server"]
