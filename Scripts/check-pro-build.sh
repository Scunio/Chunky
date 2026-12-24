#!/bin/bash
# Dice se Chunky Pro è in vendita in una app già costruita e, se lo è, rifiuta un numero di build
# non superiore a `firstProBuild`: chi la scaricasse per primo risulterebbe un utente di prima e
# avrebbe Pro senza pagarlo.
#
# Uso: Scripts/check-pro-build.sh <percorso di Chunky.app>
set -euo pipefail

APP="${1:?uso: $0 <percorso di Chunky.app>}"
PLIST="$APP/Info.plist"
[[ -f "$PLIST" ]] || PLIST="$APP/Contents/Info.plist"
[[ -f "$PLIST" ]] || { echo "error: Info.plist non trovato in $APP" >&2; exit 1; }

value() { plutil -extract "$1" raw -o - "$PLIST" 2>/dev/null || true; }

# Gli stessi valori che l'app considera un sì (`ProEntitlement.isOnSale`).
case "$(value ChunkyProOnSale | tr '[:lower:]' '[:upper:]')" in
  YES | TRUE | 1) ;;
  *)
    echo "    Chunky Pro: non in vendita"
    exit 0
    ;;
esac

SOURCE="$(dirname "$0")/../Sources/Chunky/Services/Pro/ProEntitlement.swift"
FIRST="$(sed -nE 's/.*static let current = ProCutoff\(firstProBuild: ([0-9_]+).*/\1/p' "$SOURCE" | tr -d '_')"
[[ "$FIRST" =~ ^[0-9]{12}$ ]] || { echo "error: firstProBuild non trovato in $SOURCE" >&2; exit 1; }

BUILD="$(value CFBundleVersion)"
if ! [[ "$BUILD" =~ ^[0-9]+$ ]] || (( 10#$BUILD <= 10#$FIRST )); then
  echo "error: questa build vende Chunky Pro ma il suo numero ($BUILD) non è superiore a firstProBuild ($FIRST)." >&2
  exit 1
fi
echo "    Chunky Pro: in vendita (build $BUILD)"
