#!/bin/sh
# Prepara una publicación en dist/release. No sube nada.
#   sh scripts/release.sh 0.2.0 [novedades.txt]
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KEY="${MACSWEEP_KEY_DIR:-$HOME/.config/macsweep}/update-key.pem"
CONF="${MACSWEEP_UPDATE_CONF:-$ROOT/packaging/update.conf}"
VERSION_FILE="${MACSWEEP_VERSION_FILE:-$ROOT/packaging/VERSION}"
DIST="${MACSWEEP_DIST:-$ROOT/dist}"
OUT="$DIST/release"
OPENSSL=/usr/bin/openssl

die() { echo "Error: $*" >&2; exit 1; }

[ $# -ge 1 ] && [ $# -le 2 ] || { echo "Uso: sh scripts/release.sh X.Y.Z [novedades.txt]" >&2; exit 2; }
VERSION="$1"
NOTES_FILE="${2:-}"
valid() {
    [ "$(printf '%s' "$1" | wc -l)" -eq 0 ] &&
        printf '%s\n' "$1" | grep -Eqx '(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})'
}
valid "$VERSION" || die "versión no válida «$VERSION» (se espera X.Y.Z, por ejemplo 0.2.0)."
[ -z "$NOTES_FILE" ] || [ -f "$NOTES_FILE" ] || die "no existe el archivo de novedades $NOTES_FILE"
NOTES=""
if [ -n "$NOTES_FILE" ]; then
    [ "$(wc -c < "$NOTES_FILE")" -le 4000 ] || die "las novedades son demasiado largas (máximo 4000 bytes)."
    iconv -f UTF-8 -t UTF-8 "$NOTES_FILE" >/dev/null 2>&1 || die "las novedades deben estar en UTF-8."
    NOTES="$(cat "$NOTES_FILE")"
fi

CURRENT="$(cat "$VERSION_FILE")"
newest="$(printf '%s\n%s\n' "$CURRENT" "$VERSION" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)"
[ "$newest" = "$VERSION" ] || die "$VERSION es anterior a la versión actual ($CURRENT)."
[ -f "$CONF" ] || die "las actualizaciones no están configuradas: ejecuta antes scripts/setup-updates.sh"
[ -f "$KEY" ] || die "no encuentro la clave privada $KEY"

# La clave privada tiene que ser la pareja de la pública que llevan las apps instaladas.
PUBLIC="$("$OPENSSL" ec -in "$KEY" -pubout -outform DER 2>/dev/null | tail -c 65 | base64)"
[ "$PUBLIC" = "$(sed -n 's/^public_key=//p' "$CONF")" ] || die "la clave privada no corresponde a $CONF"

MACSWEEP_DIST="$DIST" MACSWEEP_UPDATE_CONF="$CONF" MACSWEEP_VERSION="$VERSION" \
    sh "$ROOT/scripts/package-macos.sh" ${MACSWEEP_PREBUILT_BIN:+"$MACSWEEP_PREBUILT_BIN"}
APP="$DIST/MacSweep.app"
PLIST="$APP/Contents/Info.plist"

rm -rf "$OUT"
mkdir -p "$OUT"
cp "$DIST/MacSweep.zip" "$OUT/MacSweep.zip"

MANIFEST="$OUT/latest.json"
# Un `{}` vacío se toma por el formato antiguo de Apple: se empieza con la versión, ya validada.
printf '{"version":"%s"}' "$VERSION" > "$MANIFEST"
plutil -insert zip_sha256 -string "$(shasum -a 256 "$OUT/MacSweep.zip" | cut -d' ' -f1)" "$MANIFEST"
plutil -insert zip_size -integer "$(stat -f %z "$OUT/MacSweep.zip")" "$MANIFEST"
plutil -insert minimum_macos -json '{}' "$MANIFEST"
for arch in arm64 x86_64; do
    plutil -insert "minimum_macos.$arch" \
        -string "$(plutil -extract "LSMinimumSystemVersionByArchitecture.$arch" raw "$PLIST")" "$MANIFEST"
done
plutil -insert notes -string "$NOTES" "$MANIFEST"

"$OPENSSL" dgst -sha256 -sign "$KEY" -out "$OUT/latest.json.sig" "$MANIFEST"

# Comprobación con openssl y, después, con el mismo código que usará la app instalada.
"$OPENSSL" ec -in "$KEY" -pubout 2>/dev/null > "$OUT/.publica.pem"
"$OPENSSL" dgst -sha256 -verify "$OUT/.publica.pem" -signature "$OUT/latest.json.sig" "$MANIFEST" >/dev/null ||
    die "la firma no se verifica"
rm -f "$OUT/.publica.pem"
"$APP/Contents/MacOS/MacSweep" --verify-release "$OUT"

printf '%s\n' "$VERSION" > "$VERSION_FILE"

URL="$(sed -n 's/^url=//p' "$CONF")"
echo
echo "Publicación $VERSION lista en $OUT"
echo
case "$URL" in
    https://github.com/*/releases/latest/download)
        echo "Súbela desde la web de GitHub:"
        echo "  1. Abre ${URL%/latest/download}/new"
        echo "  2. En «Choose a tag» escribe v$VERSION y pulsa «Create new tag»."
        echo "  3. Arrastra estos tres archivos (ninguno más):"
        ;;
    *)
        echo "Sube estos tres archivos (ninguno más) a $URL:"
        ;;
esac
echo "       $OUT/MacSweep.zip"
echo "       $OUT/latest.json"
echo "       $OUT/latest.json.sig"
case "$URL" in
    https://github.com/*) echo "  4. Deja marcado «Set as the latest release» y pulsa «Publish release»." ;;
esac
echo
echo "NUNCA subas la clave privada ($KEY)."
