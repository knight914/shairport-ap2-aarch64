#!/bin/sh
# Build shairport-sync (AirPlay 2) + nqptp for aarch64/musl with a MINIMAL ffmpeg.
# Runs inside alpine:3.21 on an arm64 runner; /out is a host bind mount.
set -e

echo "=== deps"
apk add --no-cache build-base autoconf automake libtool pkgconf git xxd vim \
  libplist-dev libconfig-dev soxr-dev openssl-dev alsa-lib-dev popt-dev zlib-dev \
  libsodium-dev libgcrypt-dev util-linux-dev linux-headers nasm yasm patchelf

# shairport's configure only *checks* for plistutil; Alpine has no such package.
printf '#!/bin/sh\nexit 0\n' > /usr/local/bin/plistutil && chmod +x /usr/local/bin/plistutil

echo "=== minimal ffmpeg (aac/alac only)"
cd /src/ffmpeg 2>/dev/null || { mkdir -p /src; cd /src; git clone --depth 1 -b n6.1 https://github.com/FFmpeg/FFmpeg.git ffmpeg; cd ffmpeg; }
./configure --prefix=/opt/ff \
  --disable-everything --disable-programs --disable-doc --disable-avdevice \
  --disable-swscale --disable-postproc --disable-network --disable-autodetect \
  --disable-avfilter --enable-shared \
  --enable-decoder=aac --enable-decoder=alac \
  --enable-parser=aac --enable-demuxer=aac --enable-demuxer=mov \
  --enable-protocol=file >/tmp/ffconf.log 2>&1 || { tail -20 /tmp/ffconf.log; exit 1; }
make -j"$(nproc)" >/tmp/ffmake.log 2>&1 || { tail -20 /tmp/ffmake.log; exit 1; }
make install >/dev/null

echo "=== sources"
cd /src
[ -d shairport-sync ] || git clone --depth 1 -b 5.5.2 https://github.com/mikebrady/shairport-sync.git
[ -d nqptp ] || git clone --depth 1 -b 1.2.8 https://github.com/mikebrady/nqptp.git

echo "=== shairport-sync"
cd /src/shairport-sync
autoreconf -fi >/dev/null
PKG_CONFIG_PATH=/opt/ff/lib/pkgconfig ./configure \
  --with-airplay-2 --with-alsa --with-soxr --with-ssl=openssl \
  --with-tinysvcmdns --prefix=/out
make -j"$(nproc)"

echo "=== nqptp"
cd /src/nqptp
autoreconf -fi >/dev/null
./configure --prefix=/out
make -j"$(nproc)"

echo "=== collect flat layout"
rm -rf /out/bin /out/lib
mkdir -p /out
cp /src/shairport-sync/shairport-sync /out/
cp /src/nqptp/nqptp /out/
: > /tmp/libs.txt
export LD_LIBRARY_PATH=/opt/ff/lib
cp -n /opt/ff/lib/*.so* /out/ 2>/dev/null || true
for b in /out/shairport-sync /out/nqptp; do
  ldd "$b" | awk '{print $3}' | grep '^/' >> /tmp/libs.txt || true
done
sort -u /tmp/libs.txt -o /tmp/libs.txt
while read -r l; do [ -f "$l" ] && cp -n "$l" /out/; done < /tmp/libs.txt
cp /lib/ld-musl-aarch64.so.1 /out/

for b in /out/shairport-sync /out/nqptp; do
  patchelf --set-interpreter /data/airplay2/ld-musl-aarch64.so.1 --set-rpath /data/airplay2 "$b"
done

echo "=== strip"
for f in /out/*.so* /out/shairport-sync /out/nqptp; do strip --strip-unneeded "$f" 2>/dev/null || true; done

echo "=== versions"
/out/shairport-sync -V || true
/out/nqptp -V || true
du -sh /out
ls -l /out | head -40
