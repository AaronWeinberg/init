
#!/usr/bin/env bash
# Tier 2 (GNOME only)
# Applies dconf settings and enables installed GNOME extensions.
# Supports Ubuntu and Fedora.

set -euo pipefail

### CONFIG ####################################################################

BASE_URL="https://raw.githubusercontent.com/AaronWeinberg/init/master"
DCONF_URL="$BASE_URL/dotfiles/linux/.dconf"

### LOGGING ###################################################################

log() {
  printf '[tier2-desktop] %s\n' "$*"
}

die() {
  log "ERROR: $*"
  exit 1
}

### PLATFORM DETECTION ########################################################

detect_platform() {
  [[ -r /etc/os-release ]] || die "Cannot identify Linux distribution"

  # shellcheck disable=SC1091
  source /etc/os-release

  case "${ID:-}" in
    ubuntu)
      DISTRO="ubuntu"
      ;;
    fedora)
      DISTRO="fedora"
      ;;
    *)
      die "Unsupported distribution: ${ID:-unknown}"
      ;;
  esac

  log "Detected $PRETTY_NAME"
}

### GUARDS ####################################################################

check_environment() {
  # Must not be root
  [[ "$EUID" -ne 0 ]] || die "Do not run Tier-2 as root"

  # Must be GNOME
  command -v gnome-shell >/dev/null 2>&1 || {
    log "GNOME Shell not detected — exiting"
    exit 0
  }

  # Must be a running graphical session
  if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
    log "No graphical session detected — exiting"
    exit 0
  fi

  # Required commands
  local cmd
  for cmd in curl dconf gnome-extensions; do
    command -v "$cmd" >/dev/null 2>&1 ||
      die "Required command not found: $cmd"
  done
}

### DCONF #####################################################################

apply_dconf() {
  log "Applying dconf settings"

  curl -fsSL "$DCONF_URL" | dconf load /
}

### GNOME EXTENSIONS ##########################################################

enable_extensions() {
  log "Ensuring GNOME extensions are enabled"

  local uuids=(
    "autohide-battery@sitnik.ru"
    "autohide-volume@unboiled.info"
    "ddterm@amezin.github.com"
    "tilingshell@ferrarodomenico.com"
    "quicksettings-audio-devices-hider@marcinjahn.com"
    "emoji-copy@felipeftn"
  )

  local uuid

  for uuid in "${uuids[@]}"; do
    if gnome-extensions info "$uuid" &>/dev/null; then
      log "Enabling $uuid"
      gnome-extensions enable "$uuid" || \
        log "WARNING: Could not enable $uuid"
    else
      log "Skipping $uuid — extension not installed"
    fi
  done

  if [[ "${XDG_SESSION_TYPE:-}" == "wayland" ]]; then
    log "NOTE: Some extension changes may require logging out and back in on Wayland"
    log "NOTE: ddterm may specifically require a new login"
  fi
}

### MAIN ######################################################################

main() {
  log "Starting Tier-2 GNOME configuration"

  detect_platform
  check_environment

  apply_dconf
  enable_extensions

  log "Tier-2 GNOME configuration complete"
}

main "$@"
