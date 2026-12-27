#!/bin/sh
# Build shairport-sync (AirPlay 2) + nqptp for aarch64/musl with a MINIMAL ffmpeg.
# Runs inside alpine:3.21 on an arm64 runner; /out is a host bind mount.
set -e

echo "=== deps"
apk add --no-cache build-base autoconf automake libtool pkgconf git xxd vim \
  libplist-dev libconfig-dev soxr-dev openssl-dev alsa-lib-dev popt-dev zlib-dev \
  libsodium-dev libgcrypt-dev util-linux-dev linux-headers nasm yasm patchelf

# Alpine has no plistutil package; the codegen script pipes "plistutil -i x.xml"
# through xxd -i, so this shim must really emit a binary plist.
cat > /tmp/plistutil.c <<'EOF'
#include <plist/plist.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
  const char *in = NULL, *out = NULL;
  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "-i") && i + 1 < argc) in = argv[++i];
    else if (!strcmp(argv[i], "-o") && i + 1 < argc) out = argv[++i];
  }
  if (!in) return 1;
  FILE *f = fopen(in, "rb");
  if (!f) return 1;
  fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
  char *buf = malloc(n);
  if (fread(buf, 1, n, f) != (size_t)n) { fclose(f); return 1; }
  fclose(f);
  plist_t p = NULL;
  plist_format_t fmt = PLIST_FORMAT_XML;
  plist_from_memory(buf, (uint32_t)n, &p, &fmt);
  free(buf);
  if (!p) return 1;
  FILE *o = out ? fopen(out, "wb") : stdout;
  if (!o) return 1;
  plist_write_to_stream(p, o, PLIST_FORMAT_BINARY, PLIST_OPT_NONE);
  if (out) fclose(o);
  plist_free(p);
  return 0;
}
EOF
cc -O2 -o /usr/local/bin/plistutil /tmp/plistutil.c -lplist-2.0
/usr/local/bin/plistutil -h >/dev/null 2>&1 || true
echo "--- plistutil sanity"
printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>a</key><string>b</string></dict></plist>' > /tmp/t.plist
/usr/local/bin/plistutil -i /tmp/t.plist | head -c 8 | xxd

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
