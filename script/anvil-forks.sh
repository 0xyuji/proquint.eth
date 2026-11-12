#!/usr/bin/env bash

# ── Two anvil forks for manual bridge testing ──
#   L1 (ethereum mainnet) → anvil :8545 (chain 31337)
#   L2 (OP mainnet)       → anvil :9545 (chain 31338)
# Fork URLs come from .env (L1_RPC_URL / L2_RPC_URL).
# For automated fork tests, `forge test` uses vm.createFork — see test/fork/.
# Usage: ./script/anvil-forks.sh   (Ctrl+C stops both)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

set -a
# shellcheck source=/dev/null
[ -f "$PROJECT_ROOT/.env" ] && source "$PROJECT_ROOT/.env"
set +a

: "${L1_RPC_URL:?set L1_RPC_URL in .env (see .env.example)}"
: "${L2_RPC_URL:?set L2_RPC_URL in .env (see .env.example)}"

L1_PORT=${L1_PORT:-8545}
L2_PORT=${L2_PORT:-9545}
PIDS=()

cleanup() {
  echo ""
  echo "Stopping anvil forks..."
  kill "${PIDS[@]}" 2>/dev/null || true
  wait "${PIDS[@]}" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

echo "═══════════════════════════════════════════"
echo "  Proquint · Anvil Fork Pair"
echo "═══════════════════════════════════════════"
echo "▸ L1 fork (ethereum)  → http://localhost:${L1_PORT}  (chain 31337)"
anvil --fork-url "$L1_RPC_URL" --port "$L1_PORT" --chain-id 31337 --silent &
PIDS+=($!)

echo "▸ L2 fork (OP)        → http://localhost:${L2_PORT}  (chain 31338)"
anvil --fork-url "$L2_RPC_URL" --port "$L2_PORT" --chain-id 31338 --silent &
PIDS+=($!)

sleep 2
for port in "$L1_PORT" "$L2_PORT"; do
  if ! cast chain-id --rpc-url "http://localhost:${port}" &>/dev/null; then
    echo "  ✗ fork on :${port} failed to start"
    exit 1
  fi
done
echo "  ✓ Both forks running. Ctrl+C to stop."
wait "${PIDS[@]}"
