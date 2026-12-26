#!/usr/bin/env bash
set -euo pipefail

# Updates Casks/hercai.rb with the exact release version, DMG SHA-256, and GitHub owner/repo.
# Usage:
#   ./scripts/update-homebrew-cask.sh <version> <sha256> [owner/repo]

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <version> <sha256> [owner/repo]" >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CASK_FILE="${ROOT_DIR}/Casks/hercai.rb"
VERSION="${1#v}"
SHA256="$2"
REPO_SLUG="${3:-}"

if [[ ! -f "${CASK_FILE}" ]]; then
  echo "Error: ${CASK_FILE} not found" >&2
  exit 1
fi

python3 - "${CASK_FILE}" "${VERSION}" "${SHA256}" "${REPO_SLUG}" <<'PY'
import re, sys

path, version, sha, repo = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
content = open(path, "r", encoding="utf-8").read()

content = re.sub(r'version\s+"[^"]+"', f'version "{version}"', content, count=1)
content = re.sub(r'sha256\s+.*', f'sha256 "{sha}"', content, count=1)

if repo:
    content = re.sub(
        r'https://github\.com/[^/]+/[^/]+/releases/download/',
        f'https://github.com/{repo}/releases/download/',
        content,
    )
    content = re.sub(
        r'homepage\s+"https://github\.com/[^"]+"',
        f'homepage "https://github.com/{repo}"',
        content,
    )

open(path, "w", encoding="utf-8").write(content)
print(f"Updated {path}: version={version}, sha256={sha[:12]}..., repo={repo or '(unchanged)'}")
PY
