#!/bin/bash
# Rebuild mac-check.sh from src/ (needs Xcode command line tools; target Macs do not).
set -euo pipefail; cd "$(dirname "$0")"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
clang -Os -Wall -Wl,-x -arch arm64 -mmacosx-version-min=11.0 src/nvme_smart.c -framework IOKit -framework CoreFoundation -o "$T/h"
codesign -s - -f "$T/h" 2>/dev/null
gzip -9nc "$T/h" | base64 -b 100 > "$T/b64"
sed -e "/^@@HELPER@@\$/{r $T/b64" -e 'd;}' \
  -e '/^@@HTML@@$/{r src/hardware-test.html' -e 'd;}' -e '/^@@PDF@@$/{r src/pdf.js' -e 'd;}' src/template.sh > mac-check.sh; chmod +x mac-check.sh; bash -n mac-check.sh
