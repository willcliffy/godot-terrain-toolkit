#!/usr/bin/env bash

set -euo pipefail

VERSION="${GODOT_VERSION:-4.7.2}"
INSTALL_DIR="${GODOT_INSTALL_DIR:-${HOME:?HOME must be set}/.local/share/godot/versions}"

case "$VERSION" in
  *[!0-9A-Za-z._-]*|'')
    echo "Invalid GODOT_VERSION: $VERSION" >&2
    exit 1
    ;;
esac

OS=$(uname -s)
ARCH=$(uname -m)

case "$OS" in
  Darwin)
    PLATFORM="macos.universal"
    ENGINE_RELATIVE_PATH="Godot.app/Contents/MacOS/Godot"
    SELF_CONTAINED_RELATIVE_PATH="Godot.app/Contents/MacOS/._sc_"
    EDITOR_DATA_RELATIVE_PATH="Godot.app/Contents/MacOS/editor_data"
    ;;
  Linux)
    if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then
      PLATFORM="linux.arm64"
    else
      PLATFORM="linux.x86_64"
    fi
    ENGINE_RELATIVE_PATH="Godot_v${VERSION}-stable_${PLATFORM}"
    SELF_CONTAINED_RELATIVE_PATH="_sc_"
    EDITOR_DATA_RELATIVE_PATH="editor_data"
    ;;
  MINGW*|MSYS*|CYGWIN*)
    PLATFORM="win64.exe"
    if [ -f "$INSTALL_DIR/$VERSION/Godot_v${VERSION}-stable_win64_console.exe" ]; then
      ENGINE_RELATIVE_PATH="Godot_v${VERSION}-stable_win64_console.exe"
    else
      ENGINE_RELATIVE_PATH="Godot_v${VERSION}-stable_${PLATFORM}"
    fi
    SELF_CONTAINED_RELATIVE_PATH="_sc_"
    EDITOR_DATA_RELATIVE_PATH="editor_data"
    ;;
  *)
    echo "Unsupported platform: $OS" >&2
    exit 1
    ;;
esac

VERSION_DIR="$INSTALL_DIR/$VERSION"
ENGINE_PATH="$VERSION_DIR/$ENGINE_RELATIVE_PATH"
TEMPLATE_DIR="$VERSION_DIR/$EDITOR_DATA_RELATIVE_PATH/export_templates/${VERSION}.stable"
BASE_URL="https://github.com/godotengine/godot/releases/download/${VERSION}-stable"
ENGINE_ZIP="Godot_v${VERSION}-stable_${PLATFORM}.zip"
TEMPLATES_TPZ="Godot_v${VERSION}-stable_export_templates.tpz"
TEMP_DIR=""

cleanup() {
  if [ -n "$TEMP_DIR" ] && [ -d "$TEMP_DIR" ]; then
    rm -rf -- "$TEMP_DIR"
  fi
}
trap cleanup EXIT

require_tools() {
  local tool
  for tool in curl unzip; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      echo "Required command not found: $tool" >&2
      exit 1
    fi
  done
}

download() {
  local url=$1
  local destination=$2
  echo "Downloading $url"
  curl --fail --location --progress-bar --output "$destination" "$url"
}

install_templates() {
  local target_dir=$1
  local archive=$2
  local extract_dir="$TEMP_DIR/templates"
  local destination="$target_dir/$EDITOR_DATA_RELATIVE_PATH/export_templates/${VERSION}.stable"

  mkdir -p "$extract_dir"
  unzip -q "$archive" -d "$extract_dir"

  if [ ! -d "$extract_dir/templates" ]; then
    echo "Export template archive has an unexpected layout" >&2
    exit 1
  fi

  mkdir -p "$(dirname "$destination")"
  rm -rf -- "$destination"
  mv "$extract_dir/templates" "$destination"
  mkdir -p "$(dirname "$target_dir/$SELF_CONTAINED_RELATIVE_PATH")"
  : > "$target_dir/$SELF_CONTAINED_RELATIVE_PATH"
}

install_engine_and_templates() {
  require_tools
  mkdir -p "$INSTALL_DIR"
  TEMP_DIR=$(mktemp -d "$INSTALL_DIR/.godot-${VERSION}.XXXXXX")

  local staging_dir="$TEMP_DIR/install"
  local engine_archive="$TEMP_DIR/$ENGINE_ZIP"
  local template_archive="$TEMP_DIR/$TEMPLATES_TPZ"

  mkdir -p "$staging_dir"
  download "$BASE_URL/$ENGINE_ZIP" "$engine_archive"
  echo "Extracting Godot $VERSION"
  unzip -q "$engine_archive" -d "$staging_dir"

  if [ ! -f "$staging_dir/$ENGINE_RELATIVE_PATH" ]; then
    echo "Engine archive has an unexpected layout" >&2
    exit 1
  fi

  download "$BASE_URL/$TEMPLATES_TPZ" "$template_archive"
  echo "Installing export templates for Godot $VERSION"
  install_templates "$staging_dir" "$template_archive"

  rm -rf -- "$VERSION_DIR"
  mv "$staging_dir" "$VERSION_DIR"
  chmod +x "$ENGINE_PATH"
  echo "Installed Godot $VERSION in $VERSION_DIR"
}

install_missing_templates() {
  require_tools
  mkdir -p "$INSTALL_DIR"
  TEMP_DIR=$(mktemp -d "$INSTALL_DIR/.godot-${VERSION}.XXXXXX")

  local template_archive="$TEMP_DIR/$TEMPLATES_TPZ"
  download "$BASE_URL/$TEMPLATES_TPZ" "$template_archive"
  echo "Installing export templates for Godot $VERSION"
  install_templates "$VERSION_DIR" "$template_archive"
}

if [ ! -f "$ENGINE_PATH" ]; then
  install_engine_and_templates
elif [ ! -d "$TEMPLATE_DIR" ]; then
  install_missing_templates
else
  mkdir -p "$(dirname "$VERSION_DIR/$SELF_CONTAINED_RELATIVE_PATH")"
  : > "$VERSION_DIR/$SELF_CONTAINED_RELATIVE_PATH"
fi

cleanup
TEMP_DIR=""
exec "$ENGINE_PATH" "$@"
