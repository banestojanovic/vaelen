#!/bin/bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
version=${1:?usage: build-vaelen-php-packages.sh <version>}
family=$(printf '%s' "$version" | cut -d. -f1,2)

required_extensions="bcmath,ctype,curl,dom,fileinfo,filter,gd,iconv,intl,mbstring,mysqli,mysqlnd,openssl,pcntl,pdo,pdo_mysql,phar,session,simplexml,sodium,tokenizer,xml,xmlreader,xmlwriter,zip"
extra_extensions="apcu,bz2,calendar,dba,exif,ftp,gmp,igbinary,imap,msgpack,pgsql,posix,readline,redis,shmop,soap,sockets,sysvmsg,sysvsem,sysvshm,xsl"
sqlite_extensions="pdo_sqlite,sqlite3,opcache"
extensions=$(printf '%s,%s,%s' "$required_extensions" "$extra_extensions" "$sqlite_extensions" | tr ',' '\n' | sort -u | paste -sd, -)

work=${TMPDIR:-/tmp}/vaelen-php-build-$version
tools="$work/tools"
cache_dir="$repo_root/.build/php-provider/v3/bulk/$version"
mkdir -p "$tools" "$cache_dir"

extract() {
  tar xzf "$repo_root/Sources/VaelenCore/Resources/PHPXdebugBuildTools/$1" -C "$tools"
}
extract spc.tar.gz
extract pkgconf.tar.gz
chmod +x "$tools/spc" "$tools/pkgconf"
cp "$tools/pkgconf" "$tools/pkg-config"
chmod +x "$tools/pkg-config"

export PATH="$tools:$PATH:/opt/homebrew/bin:/usr/local/bin"
export SPC_CMD_VAR_PHP_EMBED_TYPE=static
export SPC_CMD_VAR_PHP_MAKE_EXTRA_LDFLAGS="-Wl,-export_dynamic"

cd "$work"
"$tools/spc" build:php "$extensions" \
  --build-cli --build-fpm \
  "--dl-with-php=$family" \
  "--dl-custom-url=php-src:https://www.php.net/distributions/php-$version.tar.xz" \
  --with-packages=brotli \
  --dl-prefer-binary --dl-parallel=8 --dl-retry=2 --no-interaction -v \
  > "$work/build.log" 2>&1 || { tail -40 "$work/build.log" >&2; exit 1; }

cli="$work/buildroot/bin/php"
fpm="$work/buildroot/bin/php-fpm"
test -x "$cli" && test -x "$fpm"
[ "$("$cli" -r 'echo PHP_VERSION;')" = "$version" ] || { echo "CLI reports wrong version" >&2; exit 1; }
"$fpm" -v | grep -q "PHP $version" || { echo "FPM reports wrong version" >&2; exit 1; }
modules=$("$cli" -m | tr '[:upper:]' '[:lower:]')
for ext in $(printf '%s' "$extensions" | tr ',' ' '); do
  if [ "$ext" = "opcache" ]; then
    grep -Fxq "zend opcache" <<<"$modules" || { echo "built $version is missing extension $ext" >&2; exit 1; }
  else
    grep -Fxq "$ext" <<<"$modules" || { echo "built $version is missing extension $ext" >&2; exit 1; }
  fi
done
for binary in "$cli" "$fpm"; do
  file "$binary" | grep -q "Mach-O 64-bit executable arm64" || { echo "unexpected architecture: $binary" >&2; exit 1; }
  if otool -L "$binary" | grep -qE "/opt/homebrew/|/usr/local/|Application Support/Herd"; then
    echo "binary links external runtime: $binary" >&2
    exit 1
  fi
done

runtime_dir=$(mktemp -d)
cat > "$runtime_dir/fpm.conf" <<EOF
[global]
pid = $runtime_dir/php-fpm.pid
error_log = $runtime_dir/php-fpm.log
daemonize = no

[vaelen-build-validation]
listen = $runtime_dir/php-fpm.sock
listen.mode = 0600
pm = static
pm.max_children = 1
clear_env = no
EOF
"$fpm" -y "$runtime_dir/fpm.conf" -F >/dev/null 2>&1 &
fpm_pid=$!
attempts=0
while [[ ! -S "$runtime_dir/php-fpm.sock" && $attempts -lt 80 ]]; do
  sleep 0.25
  attempts=$((attempts + 1))
done
if [[ ! -S "$runtime_dir/php-fpm.sock" ]]; then
  kill -TERM "$fpm_pid" 2>/dev/null || true
  cat "$runtime_dir/php-fpm.log" >&2 || true
  rm -rf "$runtime_dir"
  echo "built FPM never bound its socket" >&2
  exit 1
fi
kill -TERM "$fpm_pid" 2>/dev/null || true
wait "$fpm_pid" 2>/dev/null || true
rm -rf "$runtime_dir"

stage_cli="$work/stage-cli"
stage_fpm="$work/stage-fpm"
mkdir -p "$stage_cli" "$stage_fpm"
install -m 755 "$cli" "$stage_cli/php"
install -m 755 "$fpm" "$stage_fpm/php-fpm"
tar czf "$cache_dir/php-$version-cli-macos-aarch64.tar.gz" -C "$stage_cli" php
tar czf "$cache_dir/php-$version-fpm-macos-aarch64.tar.gz" -C "$stage_fpm" php-fpm

for kind in cli fpm; do
  archive="$cache_dir/php-$version-$kind-macos-aarch64.tar.gz"
  printf '%s %s %s\n' "$version" "$kind" "$(shasum -a 256 "$archive" | cut -d" " -f1) $(stat -f%z "$archive")"
done
