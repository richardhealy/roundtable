#!/usr/bin/env bash
# Rebuild the project dossier PDF from dossier.md.
#
# Needs: pandoc 3, weasyprint, and Node (for npx @mermaid-js/mermaid-cli).
# Mermaid needs a Chromium; set PUPPETEER_EXECUTABLE_PATH to a local Chrome to
# avoid a download, e.g.
#   PUPPETEER_EXECUTABLE_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ./build.sh
set -euo pipefail

cd "$(dirname "$0")"
NAME="roundtable"

# 1. Render each Mermaid source to a PNG next to it.
puppeteer_cfg="$(mktemp)"
trap 'rm -f "$puppeteer_cfg"' EXIT
if [[ -n "${PUPPETEER_EXECUTABLE_PATH:-}" ]]; then
  printf '{"executablePath": "%s", "args": ["--no-sandbox"]}\n' "$PUPPETEER_EXECUTABLE_PATH" > "$puppeteer_cfg"
else
  printf '{"args": ["--no-sandbox"]}\n' > "$puppeteer_cfg"
fi
for src in diagrams/*.mmd; do
  PUPPETEER_SKIP_DOWNLOAD="${PUPPETEER_EXECUTABLE_PATH:+1}" \
    npx -y @mermaid-js/mermaid-cli -p "$puppeteer_cfg" -c diagrams/mermaid-config.json \
    -i "$src" -o "${src%.mmd}.png" -s 3 -b white
done

# 2. Markdown to PDF (images embedded, A4 page setup lives in style.css).
pandoc dossier.md \
  --standalone \
  --embed-resources \
  --css style.css \
  --pdf-engine=weasyprint \
  -o "${NAME}-dossier.pdf"

echo "Wrote docs/dossier/${NAME}-dossier.pdf"
