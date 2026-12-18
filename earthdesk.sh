#!/usr/bin/env bash
# earthdesk.sh — downloads satellite images, joins them side by side and sets
# the result as the desktop wallpaper.
#
# Usage:
#   ./earthdesk.sh                 # fetches the latest images (GOES-19 / CPTEC-INPE)
#   ./earthdesk.sh <URL1> <URL2>   # uses specific images (left, right)
#
# Requires: curl or wget, GNU date (Linux), and one of: GraphicsMagick,
# ImageMagick or ffmpeg.
# Supports: GNOME, Cinnamon, MATE, KDE Plasma, XFCE, Sway, macOS and, as a
# last resort, feh (i3, bspwm, Openbox, etc.).

set -euo pipefail

BASE_URL="https://ftp.cptec.inpe.br/goes/goes19/goes19_web"

# Products, from left to right: "<folder> <file prefix>".
# Files follow the pattern <folder>/YYYY/MM/<prefix>_YYYYMMDDhhmm.jpg (UTC).
PRODUCTS=(
  "ams_ret_ch02_baixa S11161202"   # channel 02 — visible
  "ams_ret_ch13_baixa S11161213"   # channel 13 — infrared
)

STEP_MIN=10        # interval between images, in minutes
MAX_LOOKBACK_H=6   # how many hours back to search

CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/earthdesk"
BG_COLOR="#000000"

log() { printf '[earthdesk] %s\n' "$*"; }
die() { printf '[earthdesk] erro: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------- network access
fetch_text() {  # fetch_text <url> → content on stdout
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 15 "$1"
  else
    wget -q --timeout=15 -O - "$1"
  fi
}

url_exists() {  # url_exists <url> → 0 if the file exists
  if command -v curl >/dev/null 2>&1; then
    curl -fsS --connect-timeout 10 -r 0-0 -o /dev/null "$1" 2>/dev/null
  else
    wget -q --timeout=10 --spider "$1"
  fi
}

# -------------------------------------------------------- find the latest
# First tries to read the month's directory listing (current and previous).
# If the server does not list it, probes timestamps every STEP_MIN minutes,
# from the most recent backwards.
find_latest() {  # find_latest <folder> <prefix> → URL on stdout
  local product="$1" prefix="$2"
  local now month_dir name m

  now=$(date -u +%s)

  for m in 0 1; do
    month_dir=$(date -u -d "@$((now - m * 28 * 86400))" +%Y/%m)
    name=$(fetch_text "$BASE_URL/$product/$month_dir/" 2>/dev/null \
      | grep -o "${prefix}_[0-9]\{12\}\.jpg" | sort -u | tail -n1 || true)
    if [[ -n "$name" ]]; then
      echo "$BASE_URL/$product/$month_dir/$name"
      return
    fi
  done

  local step=$((STEP_MIN * 60)) t url
  t=$(( now / step * step ))
  local limit=$(( now - MAX_LOOKBACK_H * 3600 ))
  while (( t >= limit )); do
    url="$BASE_URL/$product/$(date -u -d "@$t" +%Y/%m)/${prefix}_$(date -u -d "@$t" +%Y%m%d%H%M).jpg"
    if url_exists "$url"; then
      echo "$url"
      return
    fi
    t=$(( t - step ))
  done

  return 1
}

# ---------------------------------------------------------------- download
download() {  # download <url> <destination>
  local url="$1" dest="$2" tmp="$2.part"

  log "baixando $url"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --connect-timeout 15 -o "$tmp" "$url" \
      || die "falha no download (curl): $url"
  elif command -v wget >/dev/null 2>&1; then
    wget -q --tries=3 --timeout=15 -O "$tmp" "$url" \
      || die "falha no download (wget): $url"
  else
    die "instale curl ou wget"
  fi

  # Make sure we got a real JPEG (FF D8 FF signature), not an error page.
  [[ -s "$tmp" ]] || die "arquivo baixado está vazio: $url"
  if [[ "$(head -c 3 "$tmp" | od -An -tx1 | tr -d ' \n')" != "ffd8ff" ]]; then
    rm -f "$tmp"
    die "o conteúdo baixado não é um JPEG: $url"
  fi
  mv "$tmp" "$dest"
}

# -------------------------------------------------------------- composition
# Joins the images side by side using the first available tool:
# ImageMagick, GraphicsMagick or ffmpeg.
compose() {  # compose <output> <img1> <img2> ...
  local out="$1"; shift
  local tool height_cmd

  if command -v magick >/dev/null 2>&1; then
    tool=magick;  height_cmd=(magick identify -format '%h')
  elif command -v convert >/dev/null 2>&1 && command -v identify >/dev/null 2>&1; then
    tool=convert; height_cmd=(identify -format '%h')
  elif command -v gm >/dev/null 2>&1; then
    tool=gm;      height_cmd=(gm identify -format '%h')
  elif command -v ffmpeg >/dev/null 2>&1 && command -v ffprobe >/dev/null 2>&1; then
    tool=ffmpeg;  height_cmd=(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0)
  else
    die "instale uma destas ferramentas: graphicsmagick, imagemagick ou ffmpeg (ex.: sudo apt install graphicsmagick)"
  fi

  # Use the smallest height among the images, so none gets upscaled.
  local img h min_h=""
  for img in "$@"; do
    h=$("${height_cmd[@]}" "$img" | head -n1 | tr -dc '0-9')
    [[ -n "$h" ]] || die "não consegui ler a altura de $img"
    if [[ -z "$min_h" ]] || (( h < min_h )); then min_h=$h; fi
  done

  log "juntando ${#} imagens lado a lado com $tool (altura ${min_h}px)"
  case "$tool" in
    magick|convert)
      "$tool" "$@" -resize "x${min_h}" -background "$BG_COLOR" -gravity center \
        +append -quality 92 "$out"
      ;;
    gm)
      gm convert "$@" -resize "x${min_h}" -background "$BG_COLOR" -gravity center \
        +append -quality 92 "$out"
      ;;
    ffmpeg)
      local inputs=() filter="" labels="" n=0
      for img in "$@"; do
        inputs+=(-i "$img")
        filter+="[$n:v]scale=-2:${min_h}[v$n];"
        labels+="[v$n]"
        n=$((n + 1))
      done
      if (( n > 1 )); then
        filter+="${labels}hstack=inputs=$n"
      else
        filter="[0:v]scale=-2:${min_h}"
      fi
      ffmpeg -loglevel error -y "${inputs[@]}" -filter_complex "$filter" \
        -frames:v 1 -q:v 2 "$out"
      ;;
  esac
}

# ---------------------------------------------------------------- wallpaper
set_wallpaper() {  # set_wallpaper <file>
  local file="$1" uri="file://$1"

  # macOS
  if [[ "$(uname)" == "Darwin" ]]; then
    osascript -e "tell application \"System Events\" to tell every desktop to set picture to \"$file\""
    return
  fi

  local de="${XDG_CURRENT_DESKTOP:-${DESKTOP_SESSION:-}}"
  de="${de,,}"  # lowercase

  case "$de" in
    *gnome*|*unity*|*budgie*|*pop*|*ubuntu*)
      gsettings set org.gnome.desktop.background picture-uri "$uri"
      gsettings set org.gnome.desktop.background picture-uri-dark "$uri" 2>/dev/null || true
      gsettings set org.gnome.desktop.background picture-options 'scaled'
      gsettings set org.gnome.desktop.background primary-color "$BG_COLOR"
      ;;
    *cinnamon*)
      gsettings set org.cinnamon.desktop.background picture-uri "$uri"
      gsettings set org.cinnamon.desktop.background picture-options 'scaled'
      ;;
    *mate*)
      gsettings set org.mate.background picture-filename "$file"
      gsettings set org.mate.background picture-options 'scaled'
      ;;
    *kde*|*plasma*)
      command -v plasma-apply-wallpaperimage >/dev/null 2>&1 \
        || die "plasma-apply-wallpaperimage não encontrado (requer Plasma 5.24+)"
      plasma-apply-wallpaperimage "$file"
      ;;
    *xfce*)
      # Apply to every monitor/workspace.
      xfconf-query -c xfce4-desktop -l | grep 'last-image$' | while read -r prop; do
        xfconf-query -c xfce4-desktop -p "$prop" -s "$file"
      done
      ;;
    *sway*)
      swaymsg output '*' bg "$file" fit "$BG_COLOR"
      ;;
    *)
      if command -v feh >/dev/null 2>&1; then
        feh --bg-max --image-bg black "$file"
      else
        die "ambiente '$de' não reconhecido; instale 'feh' ou abra uma issue"
      fi
      ;;
  esac
}

# --------------------------------------------------------------------- main
main() {
  mkdir -p "$CACHE_DIR"

  # URLs given on the command line, or the latest of each product.
  local urls=() url p
  if (( $# > 0 )); then
    urls=("$@")
  else
    for p in "${PRODUCTS[@]}"; do
      read -r product prefix <<<"$p"
      log "procurando a imagem mais recente de $product"
      url=$(find_latest "$product" "$prefix") \
        || die "nenhuma imagem de $product nas últimas ${MAX_LOOKBACK_H}h"
      urls+=("$url")
    done
  fi

  # If the images are the same as in the last run, there is nothing to do.
  local state="$CACHE_DIR/last-urls"
  if [[ -f "$state" ]] && [[ "$(cat "$state")" == "$(printf '%s\n' "${urls[@]}")" ]] \
     && compgen -G "$CACHE_DIR/wallpaper-*.jpg" >/dev/null; then
    log "nenhuma imagem nova desde a última execução"
    return
  fi

  local images=() i=0 dest
  for url in "${urls[@]}"; do
    i=$((i + 1))
    dest="$CACHE_DIR/$i-$(basename "$url")"
    [[ -s "$dest" ]] || download "$url" "$dest"
    images+=("$dest")
  done

  # Unique name on every run: some desktops (e.g. GNOME) do not reload the
  # wallpaper if the file path does not change.
  local out
  out="$CACHE_DIR/wallpaper-$(date +%Y%m%d%H%M%S).jpg"
  compose "$out" "${images[@]}"

  set_wallpaper "$out"

  # Remove old composites and images, keeping only the current ones.
  find "$CACHE_DIR" -maxdepth 1 -name 'wallpaper-*.jpg' ! -path "$out" -delete
  local img keep
  for img in "$CACHE_DIR"/[0-9]-*.jpg; do
    [[ -e "$img" ]] || continue
    keep=0
    for dest in "${images[@]}"; do [[ "$img" == "$dest" ]] && keep=1; done
    (( keep )) || rm -f "$img"
  done
  printf '%s\n' "${urls[@]}" > "$state"

  log "imagens: ${urls[*]##*/}"
  log "papel de parede atualizado: $out ✔"
}

main "$@"