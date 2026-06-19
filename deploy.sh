#!/usr/bin/env bash
#
# deploy.sh — Despliega el frontend estático de OFID en el bucket S3 servido
# por la distribución CloudFront que crea el stack de infraestructura
# (FrontendStack). El bucket y la distribución YA existen; este script solo
# recibe sus nombres/identificadores y publica los archivos.
#
# Qué hace:
#   1. Genera config.js con el endpoint del WebSocket (window.OFID_CONFIG).
#   2. Arma un build temporal: "Chat OFID.dc.html" -> index.html, support.js,
#      config.js  (index.html es el default_root_object de CloudFront).
#   3. Sube los archivos al bucket con sus Content-Type / Cache-Control.
#   4. Invalida la caché de CloudFront (la distribución usa CACHING_OPTIMIZED).
#
# Uso:
#   ./deploy.sh -b <bucket> -d <distribution-id> -w <wss-endpoint> [opciones]
#
#   -b  Nombre del bucket S3            (req.)  ej: ofid-frontend-402631154390
#   -d  ID de la distribución CloudFront(req.)  ej: E1A2B3C4D5E6F7
#   -w  Endpoint WebSocket (wss://...) (req.)  ej: wss://abc.execute-api.us-east-1.amazonaws.com/socket/
#   -a  ARN del runtime de AgentCore   (opc.)  ej: arn:aws:bedrock-agentcore:us-east-1:402631154390:runtime/dpibancowagent_MyAgent-XXXX
#   -r  Región AWS                     (opc., default: us-east-1)
#   -p  Perfil AWS CLI                 (opc.)
#   -m  Modelo de inferencia           (opc., default: amazon.nova-pro-v1:0)
#   -s  Streaming (true|false)         (opc., default: true)
#   -h  Ayuda
#
# Requisitos: aws CLI v2 autenticado con permisos s3:PutObject y
# cloudfront:CreateInvalidation sobre los recursos indicados.
set -euo pipefail

# ── Defaults ──────────────────────────────────────────────────────────────
REGION="us-east-1"
PROFILE=""
MODEL_NAME="amazon.nova-pro-v1:0"
STREAMING="true"
BUCKET=""
DISTRIBUTION_ID=""
WS_ENDPOINT=""
AGENTCORE_RUNTIME_ARN=""

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_HTML="$SCRIPT_DIR/Chat OFID.dc.html"
SRC_JS="$SCRIPT_DIR/support.js"

usage(){ sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

# ── Parseo de argumentos ──────────────────────────────────────────────────
while getopts ":b:d:w:a:r:p:m:s:h" opt; do
  case "$opt" in
    b) BUCKET="$OPTARG" ;;
    d) DISTRIBUTION_ID="$OPTARG" ;;
    w) WS_ENDPOINT="$OPTARG" ;;
    a) AGENTCORE_RUNTIME_ARN="$OPTARG" ;;
    r) REGION="$OPTARG" ;;
    p) PROFILE="$OPTARG" ;;
    m) MODEL_NAME="$OPTARG" ;;
    s) STREAMING="$OPTARG" ;;
    h) usage 0 ;;
    :) echo "Error: la opción -$OPTARG requiere un valor." >&2; usage 1 ;;
    \?) echo "Error: opción desconocida -$OPTARG." >&2; usage 1 ;;
  esac
done

# ── Validaciones ──────────────────────────────────────────────────────────
missing=""
[ -z "$BUCKET" ]          && missing="$missing -b<bucket>"
[ -z "$DISTRIBUTION_ID" ] && missing="$missing -d<distribution-id>"
[ -z "$WS_ENDPOINT" ]     && missing="$missing -w<wss-endpoint>"
if [ -n "$missing" ]; then
  echo "Error: faltan parámetros obligatorios:$missing" >&2
  usage 1
fi
case "$WS_ENDPOINT" in
  wss://*) : ;;
  *) echo "Aviso: el endpoint no empieza con 'wss://' (recibido: $WS_ENDPOINT)." >&2 ;;
esac
case "$STREAMING" in true|false) : ;; *) echo "Error: -s debe ser true o false." >&2; exit 1 ;; esac
[ -f "$SRC_HTML" ] || { echo "Error: no se encuentra '$SRC_HTML'." >&2; exit 1; }
[ -f "$SRC_JS" ]   || { echo "Error: no se encuentra '$SRC_JS'." >&2; exit 1; }

command -v aws >/dev/null 2>&1 || { echo "Error: 'aws' CLI no está instalado o no está en PATH." >&2; exit 1; }

AWS_ARGS=(--region "$REGION")
[ -n "$PROFILE" ] && AWS_ARGS+=(--profile "$PROFILE")

# ── Build temporal ────────────────────────────────────────────────────────
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

cp "$SRC_HTML" "$BUILD_DIR/index.html"
cp "$SRC_JS"   "$BUILD_DIR/support.js"

cat > "$BUILD_DIR/config.js" <<EOF
// Generado por deploy.sh — no editar a mano.
window.OFID_CONFIG = {
  wsEndpoint: "$WS_ENDPOINT",
  agentcoreRuntimeArn: "$AGENTCORE_RUNTIME_ARN",
  modelName: "$MODEL_NAME",
  streaming: $STREAMING,
};
EOF

echo "==> Publicando frontend OFID"
echo "    Bucket        : s3://$BUCKET"
echo "    Distribución  : $DISTRIBUTION_ID"
echo "    WS endpoint   : $WS_ENDPOINT"
echo "    Runtime ARN   : ${AGENTCORE_RUNTIME_ARN:-(no definido)}"
echo "    Región        : $REGION"

# ── Subida a S3 ───────────────────────────────────────────────────────────
# HTML y config: sin caché para que los cambios se reflejen siempre.
aws "${AWS_ARGS[@]}" s3 cp "$BUILD_DIR/index.html" "s3://$BUCKET/index.html" \
  --content-type "text/html; charset=utf-8" \
  --cache-control "no-cache, must-revalidate"

aws "${AWS_ARGS[@]}" s3 cp "$BUILD_DIR/config.js" "s3://$BUCKET/config.js" \
  --content-type "application/javascript; charset=utf-8" \
  --cache-control "no-cache, must-revalidate"

# Runtime: cacheable (se versiona junto con la invalidación de cada deploy).
aws "${AWS_ARGS[@]}" s3 cp "$BUILD_DIR/support.js" "s3://$BUCKET/support.js" \
  --content-type "application/javascript; charset=utf-8" \
  --cache-control "public, max-age=86400"

# ── Invalidación de CloudFront ────────────────────────────────────────────
echo "==> Invalidando caché de CloudFront ($DISTRIBUTION_ID)"
INVALIDATION_ID="$(aws "${AWS_ARGS[@]}" cloudfront create-invalidation \
  --distribution-id "$DISTRIBUTION_ID" \
  --paths "/*" \
  --query 'Invalidation.Id' --output text)"

echo "==> Listo. Invalidación creada: $INVALIDATION_ID"
echo "    El sitio quedará actualizado al completarse la invalidación."
