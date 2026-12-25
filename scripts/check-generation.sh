#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

go generate ./...
git diff --exit-code -- cmd/ internal/cli/man/
test -z "$(git ls-files --others --exclude-standard -- cmd/ internal/cli/man/)"
