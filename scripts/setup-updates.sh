#!/bin/sh
# Prepara las actualizaciones desde la app. Se ejecuta una vez, en el Mac donde se compila.
#   sh scripts/setup-updates.sh https://github.com/USUARIO/REPO/releases/latest/download
# Crea (si no existe) la clave privada fuera del proyecto y escribe packaging/update.conf.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KEY_DIR="${MACSWEEP_KEY_DIR:-$HOME/.config/macsweep}"
KEY="$KEY_DIR/update-key.pem"
CONF="${MACSWEEP_UPDATE_CONF:-$ROOT/packaging/update.conf}"
OPENSSL=/usr/bin/openssl

URL="${1:-}"
URL="${URL%/}"
if [ $# -ne 1 ] || ! printf '%s' "$URL" | grep -Eqx 'https://[A-Za-z0-9._~:/%+-]+'; then
    echo "Uso: sh scripts/setup-updates.sh https://servidor/carpeta" >&2
    exit 2
fi

case "$KEY_DIR/" in
    "$ROOT"/*) echo "Error: la clave no puede guardarse dentro del proyecto." >&2; exit 1 ;;
esac

umask 077
mkdir -p "$KEY_DIR"
chmod 700 "$KEY_DIR"
if [ -e "$KEY" ]; then
    echo "Se conserva la clave que ya existe: $KEY"
else
    TMP="$KEY_DIR/.update-key.$$"
    trap 'rm -f "$TMP"' EXIT
    "$OPENSSL" ecparam -name prime256v1 -genkey -noout -out "$TMP"
    chmod 600 "$TMP"
    # `ln` falla si la clave apareció mientras tanto: nunca se sobrescribe.
    ln "$TMP" "$KEY"
    echo "Clave privada creada: $KEY"
fi

# Los últimos 65 bytes de la clave pública DER son el punto que lee macOS.
PUBLIC="$("$OPENSSL" ec -in "$KEY" -pubout -outform DER 2>/dev/null | tail -c 65 | base64)"
[ "${#PUBLIC}" -eq 88 ] || { echo "Error: no se pudo leer la clave de $KEY" >&2; exit 1; }

printf 'url=%s\npublic_key=%s\n' "$URL" "$PUBLIC" > "$CONF"
chmod 644 "$CONF"

echo "Configuración escrita en $CONF"
echo
echo "Guarda una copia de $KEY en un lugar seguro (por ejemplo, tu gestor de contraseñas)."
echo "NUNCA la subas a GitHub ni la envíes. Si la pierdes, habrá que volver a instalar a mano."
