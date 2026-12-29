#!/usr/bin/env bash
# Base Sepolia deployment, run by the holder of the deployer keystore. Every subcommand that needs the
# deployer asks for the keystore password at Foundry's prompt; nothing here reads or stores a key.
#
#   bash scripts/deploy.sh balances   the deployer's ETH and USDC (reads its address from the keystore)
#   bash scripts/deploy.sh dry        simulate script/DeployV32BaseSepolia.s.sol against the chain; sends nothing
#   bash scripts/deploy.sh send       the same, then broadcast, one transaction at a time
#   bash scripts/deploy.sh check      check the broadcast against the chain, read-only, and complete the record
#
# Environment: RPC (default https://sepolia.base.org), ACCOUNT (default exactzk-v3-deployer).
# `send` refuses to run with uncommitted changes to the contracts, the script or the fixtures, so that the
# deployed code is a commit, and if deployments/base-sepolia-v3.2.json exists. The script writes that record
# when it broadcasts; Forge writes the transactions to broadcast/DeployV32BaseSepolia.s.sol/84532/run-latest.json.
# v3.2 is the sources at tag v3.2.0-testnet: `dry` and `send` refuse where src/ or lib/ differ from it, and
# `check` compares the chain with a build of the tag, not of this checkout.
set -euo pipefail
cd "$(dirname "$0")/.."

RPC="${RPC:-https://sepolia.base.org}"
ACCOUNT="${ACCOUNT:-exactzk-v3-deployer}"
USDC=0x036CbD53842c5426634e7929541eC2318f3dCF7e
SCRIPT=script/DeployV32BaseSepolia.s.sol
RECORD=deployments/base-sepolia-v3.2.json
RUN=broadcast/DeployV32BaseSepolia.s.sol/84532/run-latest.json
TAG=v3.2.0-testnet

# The script records what it deploys as v3.2, so it may only build v3.2's sources.
at_tag() {
  git diff --quiet "$TAG" -- src lib && return
  echo "src/ or lib/ differ from $TAG (or the tag is not in this clone): this would not deploy v3.2" >&2
  exit 1
}

[ "$(cast chain-id --rpc-url "$RPC")" = 84532 ] || { echo "RPC is not Base Sepolia" >&2; exit 1; }

case "${1:-}" in
  balances)
    a=$(cast wallet address --account "$ACCOUNT")
    echo "ETH:  $(cast balance "$a" --rpc-url "$RPC" --ether)"
    echo "USDC: $(cast erc20-token balance "$USDC" "$a" --rpc-url "$RPC") units (1 USDC = 1000000)"
    echo "next nonce: $(cast nonce "$a" --rpc-url "$RPC")"
    ;;
  dry)
    at_tag
    echo "commit $(git rev-parse --short HEAD)"
    forge script "$SCRIPT" --rpc-url "$RPC" --account "$ACCOUNT"
    ;;
  send)
    at_tag
    if [ -n "$(git status --porcelain -- src script test/fixtures foundry.toml lib)" ]; then
      echo "uncommitted changes under src/, script/, test/fixtures/, lib/ or foundry.toml: commit first" >&2
      exit 1
    fi
    [ ! -e "$RECORD" ] || { echo "$RECORD exists: v3.2 is already deployed" >&2; exit 1; }
    echo "commit $(git rev-parse HEAD)"
    DEPLOY_COMMIT="$(git rev-parse HEAD)" forge script "$SCRIPT" --rpc-url "$RPC" --account "$ACCOUNT" --broadcast --slow
    ;;
  check)
    python3 scripts/check_deployment.py "$RUN" "$RPC" --write "$RECORD"
    ;;
  *)
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
