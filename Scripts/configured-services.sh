#!/bin/bash
# Stampa quali servizi online sono configurati in una app già costruita, così un ID mancante si
# nota prima dell'upload. Solo i nomi, mai i valori.
#
# Uso: Scripts/configured-services.sh <percorso di Chunky.app>
set -euo pipefail

APP="${1:?uso: $0 <percorso di Chunky.app>}"
PLIST="$APP/Info.plist"
[[ -f "$PLIST" ]] || PLIST="$APP/Contents/Info.plist"
[[ -f "$PLIST" ]] || { echo "error: Info.plist non trovato in $APP" >&2; exit 1; }

for SERVICE in AniList:AniListClientID Dropbox:DropboxAppKey OneDrive:OneDriveClientID; do
  VALUE="$(plutil -extract "${SERVICE#*:}" raw -o - "$PLIST" 2>/dev/null)" || VALUE=""
  if [[ -n "${VALUE// /}" && "$VALUE" != *'$('* ]]; then
    echo "    ${SERVICE%%:*}: configurato"
  else
    echo "    ${SERVICE%%:*}: non configurato"
  fi
done
