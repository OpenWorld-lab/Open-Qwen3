#!/usr/bin/env bash
# Open-Qwen3 - roda o Qwen3 em qualquer Linux ou macOS, so com a CPU e a RAM.
#
# Uso:
#   ./run.sh                    # escolhe o melhor modelo para a sua RAM e abre o chat
#   MODEL=4B ./run.sh        # escolhe um modelo especifico
#   ./run.sh server             # interface web + API em http://localhost:8080
#   ./run.sh list               # lista os modelos e mostra quais cabem neste PC
#   ./run.sh info               # mostra o que foi detectado
#   (tambem aceita CTX=, THREADS=, PORT=)
#
# Em uma linha:
#   curl -fsSL https://raw.githubusercontent.com/OpenWorld-lab/Open-Qwen3/main/run.sh | bash
set -euo pipefail

MODE="${1:-chat}"
LLAMA_TAG="b13081"
PORT="${PORT:-8080}"

# id | nome | repo | arquivo | tamanho GB | RAM minima GB   (do maior para o menor)
MODELS="
8B|Qwen3 8B|Qwen/Qwen3-8B-GGUF|Qwen3-8B-Q4_K_M.gguf|5.03|12
4B|Qwen3 4B|Qwen/Qwen3-4B-GGUF|Qwen3-4B-Q4_K_M.gguf|2.5|8
1.7B|Qwen3 1.7B|Qwen/Qwen3-1.7B-GGUF|Qwen3-1.7B-Q8_0.gguf|1.83|7
0.6B|Qwen3 0.6B|Qwen/Qwen3-0.6B-GGUF|Qwen3-0.6B-Q8_0.gguf|0.64|5
"

if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
else
  ROOT="$HOME/open-qwen3"
fi
BIN="$ROOT/bin"; MODELDIR="$ROOT/models"
mkdir -p "$BIN" "$MODELDIR"

say()  { printf '\033[36m[open-qwen3]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[open-qwen3]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[open-qwen3]\033[0m %s\n' "$*" >&2; exit 1; }

download() {
  curl -L --fail --retry 5 --retry-delay 3 -C - -o "$2.part" "$1" || die "Falha ao baixar $1"
  mv -f "$2.part" "$2"
}

OS="$(uname -s)"; ARCH="$(uname -m)"
case "$OS" in
  Linux)
    RAM_KB=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
    RAM_GB=$(awk "BEGIN{printf \"%.1f\", $RAM_KB/1048576}")
    CORES=$(lscpu -p=core,socket 2>/dev/null | grep -v '^#' | sort -u | wc -l || true)
    [ "${CORES:-0}" -gt 0 ] || CORES=$(nproc)
    CPU_NAME=$(awk -F: '/model name/ {print $2; exit}' /proc/cpuinfo | sed 's/^ *//')
    case "$ARCH" in x86_64|amd64) ASSET="ubuntu-x64";; aarch64|arm64) ASSET="ubuntu-arm64";; *) die "Arquitetura $ARCH nao suportada";; esac
    ;;
  Darwin)
    RAM_GB=$(awk "BEGIN{printf \"%.1f\", $(sysctl -n hw.memsize)/1073741824}")
    CORES=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu)
    CPU_NAME=$(sysctl -n machdep.cpu.brand_string)
    case "$ARCH" in arm64) ASSET="macos-arm64";; *) ASSET="macos-x64";; esac
    ;;
  *) die "Sistema $OS nao suportado (no Windows use run.ps1)";;
esac
FREE_GB=$(df -Pk "$ROOT" | awk 'NR==2 {printf "%.1f", $4/1048576}')
RAM_INT=${RAM_GB%.*}

if [ "$MODE" = "list" ]; then
  say "RAM deste PC: $RAM_GB GB"
  while IFS='|' read -r id label repo file size minram; do
    [ -z "$id" ] && continue
    if [ "$RAM_INT" -ge "$minram" ]; then fit="cabe"; else fit="precisa de $minram GB"; fi
    printf '  %-10s %-22s %5s GB   %s\n' "$id" "$label" "$size" "$fit"
  done <<< "$MODELS"
  exit 0
fi

pick=""; last=""
while IFS='|' read -r id label repo file size minram; do
  [ -z "$id" ] && continue
  last="$id|$label|$repo|$file|$size|$minram"
  if [ -n "${MODEL:-}" ]; then
    [ "$id" = "$MODEL" ] && { pick="$last"; break; }
  elif [ "$RAM_INT" -ge "$minram" ]; then
    pick="$last"; break
  fi
done <<< "$MODELS"
if [ -z "$pick" ]; then
  [ -n "${MODEL:-}" ] && die "Modelo desconhecido: $MODEL (veja ./run.sh list)"
  pick="$last"
fi
IFS='|' read -r M_ID M_LABEL M_REPO M_FILE M_SIZE M_MINRAM <<< "$pick"

THREADS="${THREADS:-$CORES}"
if [ -z "${CTX:-}" ]; then if [ "$RAM_INT" -ge 16 ]; then CTX=8192; else CTX=4096; fi; fi

say "CPU: $CPU_NAME ($CORES nucleos, $OS $ARCH)"
say "RAM: $RAM_GB GB | Disco livre: $FREE_GB GB"
say "Modelo: $M_LABEL (~$M_SIZE GB) | contexto $CTX | $THREADS threads"
[ "$RAM_INT" -lt "$M_MINRAM" ] && warn "Este modelo pede $M_MINRAM GB de RAM. Vai rodar, mas pode ficar bem lento."
[ "$MODE" = "info" ] && exit 0

if [ ! -x "$BIN/llama-server" ]; then
  TGZ="llama-$LLAMA_TAG-bin-$ASSET.tar.gz"
  say "Baixando llama.cpp ($TGZ)..."
  download "https://github.com/ggml-org/llama.cpp/releases/download/$LLAMA_TAG/$TGZ" "$ROOT/$TGZ"
  TMP="$ROOT/llama-tmp"; rm -rf "${TMP:?}"; mkdir -p "$TMP"
  tar -xzf "$ROOT/$TGZ" -C "$TMP"
  SRC="$(dirname "$(find "$TMP" -name llama-server -type f | head -n1)")"
  [ -n "$SRC" ] || die "llama-server nao encontrado no pacote"
  cp -a "$SRC"/. "$BIN"/
  rm -rf "${TMP:?}" "${ROOT:?}/${TGZ:?}"
fi

MODEL_PATH="$MODELDIR/$M_FILE"
if [ ! -f "$MODEL_PATH" ]; then
  awk "BEGIN{exit !($FREE_GB < $M_SIZE + 1)}" && die "Disco cheio: precisa de ~$M_SIZE GB + 1 livres, tem $FREE_GB GB."
  say "Baixando o modelo ($M_SIZE GB). Se a internet cair, rode de novo que ele continua de onde parou."
  download "https://huggingface.co/$M_REPO/resolve/main/$M_FILE" "$MODEL_PATH"
fi

COMMON=(-m "$MODEL_PATH" -c "$CTX" -t "$THREADS" -ngl 0 --jinja)
if [ "$MODE" = "server" ]; then
  say "Abra http://localhost:$PORT no navegador (Ctrl+C para parar)."
  exec "$BIN/llama-server" "${COMMON[@]}" --host 127.0.0.1 --port "$PORT"
else
  say "Chat no terminal. Digite /exit para sair."
  exec "$BIN/llama-cli" "${COMMON[@]}" </dev/tty
fi
