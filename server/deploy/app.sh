#!/usr/bin/env bash
# Build market-monk-ibkr on Glass and install it on Pi. Pi receives only the compiled binary and installer,
# never a checkout.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
host=${DEPLOY_HOST:-pi}

if [[ -n $(git status --porcelain -- .) ]]; then
  echo "Refusing to deploy uncommitted changes." >&2
  exit 1
fi

go vet ./...
go test -race ./...

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -o "$stage/market-monk-ibkr-flex" .
cp deploy/install.sh "$stage/"

remote=$(ssh "$host" mktemp -d /var/tmp/deploy.XXXXXX)
trap 'ssh "$host" rm -rf -- "$remote"; rm -rf "$stage"' EXIT
(cd "$stage" && sha256sum -- * >SHA256SUMS)
scp -q "$stage"/* "$host:$remote/"
ssh "$host" "cd '$remote' && sha256sum -c --quiet SHA256SUMS"
ssh "$host" sudo -n bash "$remote/install.sh" "$remote"
