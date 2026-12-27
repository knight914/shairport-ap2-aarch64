#!/bin/sh
# Build shairport-sync (AirPlay 2) + nqptp for aarch64/musl.
# Runs inside alpine:3.21 on an arm64 runner; /out is a host bind mount.
set -e

echo "=== deps"
apk add --no-cache build-base autoconf automake libtool pkgconf git xxd vim \
  libplist-dev ffmpeg-dev libconfig-dev soxr-dev openssl-dev \
  alsa-lib-dev popt-dev zlib-dev libsodium-dev libgcrypt-dev util-linux-dev linux-headers patchelf

# shairport's configure only *checks* for plistutil; Alpine has no such package.
printf '#!/bin/sh\nexit 0\n' > /usr/local/bin/plistutil && chmod +x /usr/local/bin/plistutil

echo "=== sources"
mkdir -p /src
cd /src
git clone --depth 1 -b 5.5.2 https://github.com/mikebrady/shairport-sync.git
git clone --depth 1 https://github.com/mikebrady/nqptp.git

echo "=== shairport-sync configure"
cd /src/shairport-sync
autoreconf -fi >/dev/null
if ! ./configure --with-airplay-2 --with-alsa --with-soxr --with-metadata \
      --with-ssl=openssl --with-tinysvcmdns --without-dbus --without-systemd \
      --prefix=/out >/tmp/conf.log 2>&1; then
  echo "full flag set failed, retry minimal"
  tail -20 /tmp/conf.log
  ./configure --with-airplay-2 --with-alsa --with-soxr --with-ssl=openssl \
      --with-tinysvcmdns --prefix=/out
fi

echo "=== shairport-sync make"
make -j"$(nproc)"

echo "=== nqptp"
cd /src/nqptp
autoreconf -fi >/dev/null
./configure --prefix=/out
make -j"$(nproc)"

echo "=== collect"
mkdir -p /out/bin /out/lib
cp /src/shairport-sync/shairport-sync /out/bin/
cp /src/nqptp/nqptp /out/bin/
: > /tmp/libs.txt
for b in /out/bin/shairport-sync /out/bin/nqptp; do
  ldd "$b" | awk '{print $3}' | grep '^/' >> /tmp/libs.txt || true
done
sort -u /tmp/libs.txt -o /tmp/libs.txt
cat /tmp/libs.txt
while read -r l; do [ -f "$l" ] && cp "$l" /out/lib/; done < /tmp/libs.txt
cp /lib/ld-musl-aarch64.so.1 /out/lib/

for b in /out/bin/*; do
  patchelf --set-interpreter /data/airplay2/ld-musl-aarch64.so.1 --set-rpath /data/airplay2 "$b"
done

echo "=== versions"
/out/bin/shairport-sync -V || true
/out/bin/nqptp -V || true
du -sh /out/bin /out/lib
