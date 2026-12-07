#!/usr/bin/env bash
# pg-backup — portable full-cluster PostgreSQL dump with compression,
# verification, and retention.
#
# Defaults to dumping into the CURRENT DIRECTORY. Override with -o,
# $BACKUP_DIR, or ~/.config/pg-backup/config.env.
set -euo pipefail

# ---- defaults -------------------------------------------------------------
: "${BACKUP_DIR:=.}"
: "${RETENTION_DAYS:=14}"
: "${ZSTD_LEVEL:=3}"
: "${ZSTD_THREADS:=0}"           # 0 = all cores
: "${COMPRESSION:=zstd}"         # zstd | gzip | none
: "${DB_USER:=postgres}"
: "${BACKUP_PREFIX:=full_backup}"
: "${KEEP_LATEST:=8}"            # newest N always kept, regardless of age

# ---- config file (optional) ----------------------------------------------
cfg="${XDG_CONFIG_HOME:-$HOME/.config}/pg-backup/config.env"
if [[ -f "$cfg" ]]; then
  # shellcheck source=/dev/null
  . "$cfg"
fi

# ---- CLI ------------------------------------------------------------------
while (($#)); do
  case "$1" in
    -o|--output-dir)  BACKUP_DIR="$2";       shift 2 ;;
    -d|--retention)   RETENTION_DAYS="$2";   shift 2 ;;
    -u|--user)        DB_USER="$2";          shift 2 ;;
    -c|--compression) COMPRESSION="$2";      shift 2 ;;
    -h|--help)        sed -n '2,/^set -euo/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# ---- deps -----------------------------------------------------------------
need() { command -v "$1" >/dev/null 2>&1 || { echo "error: '$1' not found in PATH" >&2; exit 1; }; }
need pg_dumpall; need date; need mkdir; need mv; need du; need find; need rm
case "$COMPRESSION" in
  zstd) need zstd ;;
  gzip) need gzip ;;
  none) : ;;
  *) echo "error: bad COMPRESSION='$COMPRESSION' (zstd|gzip|none)" >&2; exit 2 ;;
esac

# ---- setup ----------------------------------------------------------------
mkdir -p "$BACKUP_DIR"
[[ -w "$BACKUP_DIR" ]] || { echo "error: $BACKUP_DIR not writable" >&2; exit 1; }
# Resolve to absolute so log output and `find` are unambiguous
BACKUP_DIR="$(cd "$BACKUP_DIR" && pwd)"

ts="$(date +%Y-%m-%d_%H%M%S)"
case "$COMPRESSION" in
  zstd) ext=".sql.zst" ;;
  gzip) ext=".sql.gz"  ;;
  none) ext=".sql"     ;;
esac
out="$BACKUP_DIR/${BACKUP_PREFIX}_${ts}${ext}"
tmp="${out}.part"
trap 'rm -f "$tmp"' EXIT INT TERM

# ---- dump -----------------------------------------------------------------
echo ">> dumping as '$DB_USER' -> $out"
run_dump() {
  case "$COMPRESSION" in
    zstd) pg_dumpall --clean --username="$DB_USER" \
            | zstd -T"$ZSTD_THREADS" "-$ZSTD_LEVEL" --progress -o "$tmp" ;;
    gzip) pg_dumpall --clean --username="$DB_USER" | gzip -9 > "$tmp" ;;
    none) pg_dumpall --clean --username="$DB_USER" > "$tmp" ;;
  esac
}
if ! run_dump; then
  echo "error: pg_dumpall / compressor failed" >&2
  exit 1
fi

# ---- verify ---------------------------------------------------------------
[[ -s "$tmp" ]] || { echo "error: backup is empty" >&2; exit 1; }
echo ">> verifying archive"
case "$COMPRESSION" in
  zstd) zstd -t "$tmp" >/dev/null ;;
  gzip) gzip -t "$tmp" ;;
esac

mv -f "$tmp" "$out"
trap - EXIT INT TERM
printf '>> wrote %s (%s)\n' "$out" "$(du -h "$out" | cut -f1)"

# ---- retention ------------------------------------------------------------
echo ">> pruning >${RETENTION_DAYS}d in $BACKUP_DIR"
find "$BACKUP_DIR" -maxdepth 1 -type f \
  -name "${BACKUP_PREFIX}_*${ext}" ! -name '*.part' \
  -mtime "+${RETENTION_DAYS}" -print -delete

if (( KEEP_LATEST > 0 )); then
  # Timestamped names sort lexically in time order
  find "$BACKUP_DIR" -maxdepth 1 -type f \
    -name "${BACKUP_PREFIX}_*${ext}" ! -name '*.part' \
    | sort -r | tail -n +$((KEEP_LATEST + 1)) \
    | while IFS= read -r f; do echo "  pruning (keep-latest) $f"; rm -f -- "$f"; done
fi

echo ">> done"