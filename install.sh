#!/bin/bash
# Installs mac-check. No sudo: uses /usr/local/bin if writable, else ~/.local/bin.
# Override the location with MAC_CHECK_DIR=/some/dir
main() {
  set -eu
  local url="https://raw.githubusercontent.com/faridulreza/mac-check/main/mac-check.sh" dir tmp
  [ "$(uname -s)" = Darwin ] || { echo "mac-check only runs on macOS." >&2; exit 1; }
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] || { echo "mac-check supports Apple Silicon Macs (M1 and later) only." >&2; exit 1; }
  dir=${MAC_CHECK_DIR:-}
  if [ -z "$dir" ]; then if [ -w /usr/local/bin ]; then dir=/usr/local/bin; else dir=$HOME/.local/bin; fi; fi
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/.mac-check.XXXXXX")
  trap 'rm -f "${tmp:-}"' EXIT
  if command -v curl >/dev/null; then curl -fsSL "$url" -o "$tmp"; else wget -qO "$tmp" "$url"; fi
  # A complete download parses and ends by calling main.
  bash -n "$tmp" && [ "$(tail -n 1 "$tmp")" = 'main "$@"' ] || { echo "Download incomplete, nothing installed." >&2; exit 1; }
  chmod 755 "$tmp"; mv -f "$tmp" "$dir/mac-check"; tmp=""
  echo "Installed $("$dir/mac-check" --version) to $dir/mac-check"
  case ":$PATH:" in
    *":$dir:"*) echo "Run: mac-check";;
    *) echo "Run: $dir/mac-check"; echo "To use just 'mac-check', add $dir to your PATH.";;
  esac
}
main "$@"
