#!/bin/bash
# install.sh — installe les dépendances d'exécution d'UPnPCast.
# Usage : ./install.sh [--check]
#   --check : rapport seulement, ne modifie rien (code 1 si incomplet).
set -uo pipefail

CHECK_ONLY=0
[[ "${1:-}" == "--check" ]] && CHECK_ONLY=1

ok()   { printf '  ✓ %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*"; }
fail() { printf '  ✗ %s\n' "$*"; }
step() { printf '\n[%s] %s\n' "$1" "$2"; }

MISSING=0

step 1/4 "Système"
VERSION="$(sw_vers -productVersion)"
MAJOR="${VERSION%%.*}"
if (( MAJOR < 12 )); then
  fail "macOS 12 ou plus récent requis (détecté : $VERSION)"
  exit 1
fi
ok "macOS $VERSION"

step 2/4 "Homebrew"
BREW=""
for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
  if [[ -x "$candidate" ]]; then BREW="$candidate"; break; fi
done
if [[ -z "$BREW" ]]; then
  BREW="$(command -v brew 2>/dev/null || true)"
fi
if [[ -z "$BREW" ]]; then
  fail "Homebrew introuvable."
  echo "    Installez-le depuis https://brew.sh puis relancez ce script."
  exit 1
fi
export HOMEBREW_NO_AUTO_UPDATE=1
ok "$BREW ($("$BREW" --version 2>/dev/null | head -1))"

step 3/4 "ffmpeg-full"
PREFIX="$("$BREW" --prefix 2>/dev/null || true)"
if [[ -z "$PREFIX" || ! -d "$PREFIX" ]]; then
  fail "impossible de déterminer le préfixe Homebrew (brew --prefix a échoué)"
  exit 1
fi
FFMPEG="$PREFIX/opt/ffmpeg-full/bin/ffmpeg"
FFPROBE="$PREFIX/opt/ffmpeg-full/bin/ffprobe"
if [[ -x "$FFMPEG" && -x "$FFPROBE" ]]; then
  ok "déjà installé : $FFMPEG"
elif (( CHECK_ONLY )); then
  MISSING=1
  fail "absent — installez avec : brew install ffmpeg-full"
else
  echo "  Installation de ffmpeg-full (téléchargement d'environ 100 Mo)…"
  if "$BREW" install ffmpeg-full; then
    ok "installé"
  else
    fail "l'installation a échoué"
    exit 1
  fi
fi

step 4/4 "Vérification"
if [[ -x "$FFMPEG" ]]; then
  # Pas de pipe vers grep : avec pipefail, le SIGPIPE de ffmpeg ferait échouer le test.
  FILTERS="$("$FFMPEG" -hide_banner -filters 2>/dev/null || true)"
  if grep -q " subtitles " <<<"$FILTERS"; then
    ok "filtre « subtitles » (libass) disponible"
  else
    fail "ce ffmpeg ne fournit pas le filtre « subtitles »"
    MISSING=1
  fi
else
  fail "ffmpeg-full non installé"
  MISSING=1
fi
if [[ -x "$FFPROBE" ]]; then
  ok "ffprobe disponible"
else
  fail "ffprobe manquant"
  MISSING=1
fi

# La chaîne Swift ne sert qu'à compiler : jamais bloquant pour l'application.
if command -v swift >/dev/null 2>&1; then
  ok "Swift présent (compilation possible)"
else
  warn "Swift absent — utile seulement pour compiler : xcode-select --install"
fi

echo
if (( MISSING )); then
  echo "Dépendances incomplètes."
  exit 1
fi
echo "Tout est prêt. Lancez UPnPCast."
