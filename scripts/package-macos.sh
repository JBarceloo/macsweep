#!/bin/sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="${MACSWEEP_DIST:-$ROOT/dist}"
APP="$DIST/MacSweep.app"
BIN="$APP/Contents/MacOS/MacSweep"
CERT_NAME="${MACSWEEP_SIGN_IDENTITY:-MacSweep Local Dev}"
ALLOW_ADHOC=1

export PATH="$HOME/.blood/bin:$PATH"

# Una sola versión para el Info.plist y la app (que la lee de ahí).
VERSION="${MACSWEEP_VERSION:-$(cat "$ROOT/packaging/VERSION")}"
if ! printf '%s\n' "$VERSION" | grep -Eqx '(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})'; then
    echo "Error: versión no válida «$VERSION» (se espera X.Y.Z)." >&2
    exit 1
fi

# Actualizaciones (opcional): dirección y clave pública, creadas con scripts/setup-updates.sh.
UPDATE_CONF="${MACSWEEP_UPDATE_CONF:-$ROOT/packaging/update.conf}"
UPDATE_URL=""
UPDATE_KEY=""
if [ -f "$UPDATE_CONF" ]; then
    UPDATE_URL="$(sed -n 's/^url=//p' "$UPDATE_CONF")"
    UPDATE_KEY="$(sed -n 's/^public_key=//p' "$UPDATE_CONF")"
    case "$UPDATE_URL" in
        https://?*) ;;
        *) echo "Error: la dirección de $UPDATE_CONF debe empezar por https://" >&2; exit 1 ;;
    esac
    [ "${#UPDATE_KEY}" -eq 88 ] || { echo "Error: falta la clave pública en $UPDATE_CONF" >&2; exit 1; }
fi

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/packaging/Info.plist" "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
if [ -n "$UPDATE_URL" ]; then
    plutil -insert MacSweepUpdateURL -string "$UPDATE_URL" "$APP/Contents/Info.plist"
    plutil -insert MacSweepUpdateKey -string "$UPDATE_KEY" "$APP/Contents/Info.plist"
    echo "Actualizaciones activadas: $UPDATE_URL"
fi
# Se sustituye el ejecutable en vez de sobrescribirlo: una copia abierta desde aquí no se cierra.
rm -f "$BIN"
# El icono se genera con `swift packaging/make-icon.swift` a partir de icon.svg.
cp "$ROOT/packaging/MacSweep.icns" "$APP/Contents/Resources/MacSweep.icns"
cp "$ROOT/THIRD-PARTY-LICENSES.txt" "$APP/Contents/Resources/"
if [ -d "$ROOT/packaging/fonts" ]; then
    mkdir -p "$APP/Contents/Resources/fonts"
    cp "$ROOT/packaging/fonts/"*.ttf "$APP/Contents/Resources/fonts/"
fi
# El binario incluye el runtime y las bibliotecas de Blood: sus licencias viajan con la app.
BLOOD_ROOT="${BLOOD_ROOT:-$HOME/.blood/toolchains/v$(sed -n 's/^ *toolchain: "\(.*\)"/\1/p' "$ROOT/package.blood")}"
mkdir -p "$APP/Contents/Resources/blood"
cp "$BLOOD_ROOT/LICENSE" "$BLOOD_ROOT/THIRD-PARTY-NOTICES.md" "$BLOOD_ROOT/UNICODE-LICENSE.txt" "$APP/Contents/Resources/blood/"

echo "Versión $VERSION"
if [ "${1:-}" != "" ] && [ -x "$1" ]; then
    cp "$1" "$BIN"
else
    # Universal: Apple Silicon (macOS 15+) e Intel (macOS 13+), compilados a la vez.
    STAGE="$(mktemp -d)"
    trap 'rm -rf "$STAGE"' EXIT
    cd "$ROOT"
    export BLOOD_CPU=generic
    blood build macsweep.main --release --target macos-arm64 -o "$STAGE/arm64" &
    ARM_PID=$!
    BLOOD_CC="$ROOT/tools/clang-macsweep-intel" \
        blood build macsweep.main --release --target macos-x64 --lto full -o "$STAGE/x86_64"
    wait "$ARM_PID"
    # Comprueba que el binario Intel sigue siendo compatible con macOS 13 (sin símbolos de macOS 14.4+).
    if ! otool -l "$STAGE/x86_64" | grep -Eq '^[[:space:]]*minos 13\.0$'; then
        echo "Error: el binario x86_64 no tiene minos 13.0." >&2
        exit 1
    fi
    if nm -u "$STAGE/x86_64" | grep -Eq '^_os_sync_(wait_on|wake_by)_address'; then
        echo "Error: el binario x86_64 importa símbolos os_sync_* de macOS 14.4+ y fallará en macOS 13." >&2
        exit 1
    fi
    lipo -create "$STAGE/arm64" "$STAGE/x86_64" -output "$BIN"
fi

chmod +x "$BIN"

# La firma ad-hoc genera un requisito basado en cdhash (cambia en cada recompilación,
# por lo que macOS puede pedir de nuevo Acceso total al disco).
# Si existe el certificado local en el Llavero, se usa automáticamente para mantener
# una identidad estable entre compilaciones.
if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
    echo "Firmando MacSweep.app con certificado local: $CERT_NAME"
    codesign --force --deep --sign "$CERT_NAME" "$APP"
elif [ "$ALLOW_ADHOC" -eq 1 ]; then
    echo "Aviso: no se encontró el certificado '$CERT_NAME'; usando firma ad-hoc (el permiso de Acceso total al disco puede caducar al recompilar)."
    echo "Consejo: crea un certificado autofirmado de Firma de Código llamado '$CERT_NAME' en Acceso a Llaveros."
    codesign --force --deep --sign - --identifier com.macsweep.app "$APP"
else
    echo "Error: falta el certificado de firma '$CERT_NAME'." >&2
    exit 1
fi

# Zip para copiar la app a otro Mac conservando firma y metadatos del paquete.
ZIP="$DIST/MacSweep.zip"
rm -f "$ZIP"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"

echo "Empaquetado en $APP"
echo "Zip para otro Mac en $ZIP"
