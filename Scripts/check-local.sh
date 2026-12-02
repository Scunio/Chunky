#!/bin/bash
# Tutto quello che controlla la CI, più i test UI, sul Mac locale: un solo comando da lanciare
# prima di un commit. Si ferma al primo passo fallito e mostra la riga del log che serve.
#
# Uso: Scripts/check-local.sh [--quick] [--no-ui]
#   --quick   solo build, plist e SwiftLint (niente test)
#   --no-ui   test unitari ma non i test UI (che accendono i simulatori e sono i più lenti)
#
# Variabili: IPHONE_NAME (default "iPhone 18 Pro"), IPAD_NAME (default "iPad Pro 11-inch (M5)").
# Differenze dalla CI: usa l'Xcode installato qui (la CI usa il 16.4: le API più recenti
# vanno protette con #if compiler(>=6.2)) e i test UI girano firmati, perché Keychain e
# CloudKit hanno bisogno degli entitlement; il test UI macOS resta alla CI per lo stesso motivo.
set -uo pipefail
cd "$(dirname "$0")/.."

QUICK=0; UI=1
for arg in "$@"; do
    case "$arg" in
        --quick) QUICK=1 ;;
        --no-ui) UI=0 ;;
        *) echo "Opzione sconosciuta: $arg"; exit 2 ;;
    esac
done

IPHONE_NAME="${IPHONE_NAME:-iPhone 18 Pro}"
IPAD_NAME="${IPAD_NAME:-iPad Pro 11-inch (M5)}"
OUT="build/check-local"
DD="$OUT/DerivedData"
mkdir -p "$OUT"
FAILED=0
START=$(date +%s)

step() { printf '\n▶ %s\n' "$1"; }
ok()   { echo "✅ $1"; }
bad()  { echo "❌ $1"; FAILED=1; }

# run_xcode <nome> <testo che deve comparire> <comando xcodebuild...>
run_xcode() {
    local name="$1" expect="$2"; shift 2
    local log="$OUT/$name.log"
    "$@" > "$log" 2>&1
    if grep -q "$expect" "$log"; then
        ok "$name"
    else
        bad "$name (log: $log)"
        grep -E "error:|✘|Testing failed|failed" "$log" | head -8
        return 1
    fi
}

# Accende un simulatore per nome e aspetta che sia pronto: se lo accende xcodebuild, il primo test
# paga l'avvio a freddo (su iPad anche 15 minuti) e può scadere.
boot_simulator() {
    local udid
    udid=$(xcrun simctl list devices available -j | python3 -c "
import json, sys
name = sys.argv[1]
for devices in json.load(sys.stdin)['devices'].values():
    for d in devices:
        if d['name'] == name:
            print(d['udid']); sys.exit(0)
" "$1")
    if [ -z "$udid" ]; then echo "⚠️  simulatore \"$1\" non trovato"; return 0; fi
    xcrun simctl boot "$udid" 2> /dev/null || true
    xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1
}

step "Genera il progetto"
xcodegen generate > "$OUT/xcodegen.log" 2>&1 && ok "xcodegen" || { bad "xcodegen (log: $OUT/xcodegen.log)"; exit 1; }

step "Build (senza firma, come la CI)"
run_xcode build-iOS "BUILD SUCCEEDED" xcodebuild build -project Chunky.xcodeproj -scheme Chunky_iOS \
    -configuration Debug -destination "generic/platform=iOS Simulator" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO || exit 1
run_xcode build-macOS "BUILD SUCCEEDED" xcodebuild build -project Chunky.xcodeproj -scheme Chunky_macOS \
    -configuration Debug -destination "platform=macOS,arch=arm64" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO || exit 1
run_xcode build-tvOS "BUILD SUCCEEDED" xcodebuild build -project Chunky.xcodeproj -scheme Chunky_tvOS \
    -configuration Debug -destination "generic/platform=tvOS Simulator" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO || exit 1

step "Info.plist"
if Scripts/verify-plists.sh "$DD" both > "$OUT/plists.log" 2>&1; then ok "plist"; else bad "plist (log: $OUT/plists.log)"; grep "❌" "$OUT/plists.log"; exit 1; fi

step "SwiftLint"
if command -v swiftlint > /dev/null; then
    ERRORS=$(swiftlint 2>&1 | grep -c "error:")
    [ "$ERRORS" = "0" ] && ok "swiftlint (nessun errore)" || { bad "swiftlint: $ERRORS errori"; exit 1; }
else
    echo "⚠️  swiftlint non installato: passo saltato"
fi

if [ "$QUICK" = 0 ]; then
    step "Test unitari"
    run_xcode unit-iOS "TEST SUCCEEDED" xcodebuild test -project Chunky.xcodeproj -scheme Chunky_iOS \
        -destination "platform=iOS Simulator,name=$IPHONE_NAME" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO || exit 1
    run_xcode unit-macOS "TEST SUCCEEDED" xcodebuild test -project Chunky.xcodeproj -scheme Chunky_macOS \
        -destination "platform=macOS,arch=arm64" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO || exit 1

    if [ "$UI" = 1 ]; then
        step "Test UI (firmati: servono gli entitlement)"
        boot_simulator "$IPHONE_NAME"
        boot_simulator "$IPAD_NAME"
        run_xcode ui-iPhone "TEST SUCCEEDED" xcodebuild test -project Chunky.xcodeproj -scheme ChunkyUI_iOS \
            -destination "platform=iOS Simulator,name=$IPHONE_NAME" -derivedDataPath "$DD" || exit 1
        run_xcode ui-iPad "TEST SUCCEEDED" xcodebuild test -project Chunky.xcodeproj -scheme ChunkyUI_iOS \
            -destination "platform=iOS Simulator,name=$IPAD_NAME" -derivedDataPath "$DD" || exit 1
    fi
fi

ELAPSED=$(( $(date +%s) - START ))
echo
if [ "$FAILED" = 0 ]; then echo "✅ Tutto verde in $((ELAPSED / 60)) min $((ELAPSED % 60)) s"; else echo "❌ Qualcosa è fallito"; exit 1; fi
