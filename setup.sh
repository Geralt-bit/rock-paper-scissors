#!/usr/bin/env bash
# One-time setup: git init, install forge-std, build and test. Requires Foundry (https://getfoundry.sh).
set -e
if [ ! -d .git ]; then
  git init -q
  git add -A
  git commit -qm "initial commit"
fi
forge install foundry-rs/forge-std
forge build
forge test
