#!/usr/bin/env bash
# Tier 1
# Explicit, role-based configuration with side effects
# Supported: Ubuntu and Fedora

set -euo pipefail

### CONFIG ####################################################################
BASE_URL="https://raw.githubusercontent.com/AaronWeinberg/init/master"
DOTFILES_URL="$BASE_URL/dotfiles/linux"
PRIMARY_USER="aaron"
DEFAULT_SSH_PORT=22
SSH_PORT=""
GO_VERSION="1.22.1"

### LOGGING ###################################################################
log() { echo "[post-bootstrap] $*"; }
die() { echo "[post-bootstrap] ERROR: $*" >&2; exit 1; }

### MODE FLAGS ################################################################
MODE_DESKTOP=false
MODE_VPS=false
MODE_WSL=false

usage() {
  cat <<EOF
Usage: $0 [--desktop | --vps | --wsl] [--ssh-port PORT]

  --desktop        Desktop / workstation setup
  --vps            Server / VPS setup (SSH hardening only)
  --wsl            WSL environment
  --ssh-port PORT  SSH port (VPS mode only, optional)

Exactly one mode must be specified.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --desktop) MODE_DESKTOP=true ;;
    --vps) MODE_VPS=true ;;
    --wsl) MODE_WSL=true ;;
    --ssh-port)
      [[ $# -ge 2 ]] || die "--ssh-port requires a value"
      SSH_PORT="$2"
      shift
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1"; usage; exit 1 ;;
  esac
  shift
done

mode_count=0
[[ "$MODE_DESKTOP" == true ]] && ((mode_count+=1))
[[ "$MODE_VPS" == true ]] && ((mode_count+=1))
[[ "$MODE_WSL" == true ]] && ((mode_count+=1))
[[ "$mode_count" -eq 1 ]] || { usage; exit 1; }

if [[ -n "$SSH_PORT" ]]; then
  [[ "$MODE_VPS" == true ]] || die "--ssh-port is only valid with --vps"
  [[ "$SSH_PORT" =~ ^[0-9]+$ ]] || die "Invalid SSH port: $SSH_PORT"
  (( SSH_PORT >= 1 && SSH_PORT <= 65535 )) || die "SSH port must be between 1 and 65535"
fi

### PLATFORM ##################################################################
detect_platform() {
  [[ -r /etc/os-release ]] || die "Cannot identify operating system"
  # shellcheck disable=SC1091
  source /etc/os-release

  case "$ID" in
    ubuntu) DISTRO="ubuntu" ;;
    fedora) DISTRO="fedora" ;;
    *) die "Unsupported distribution: $ID (Ubuntu and Fedora are supported)" ;;
  esac

  ARCH="$(uname -m)"
  case "$ARCH" in
    x86_64) GO_ARCH="amd64" ;;
    aarch64) GO_ARCH="arm64" ;;
    *) die "Unsupported Go architecture: $ARCH" ;;
  esac
  GO_TARBALL="go${GO_VERSION}.linux-${GO_ARCH}.tar.gz"

  log "Detected ${PRETTY_NAME:-$ID}"
  log "Architecture: $ARCH"
}

require_root_privileges() {
  command -v sudo >/dev/null 2>&1 || die "sudo is required"
  sudo -v
}

### IDENTITY FAILSAFE #########################################################
fail_if_wrong_user() {
  local current
  current="$(id -un)"
  [[ "$current" == "$PRIMARY_USER" ]] || die "Must be run as '$PRIMARY_USER' (current: $current)"
}

ensure_no_cloud_users() {
  local candidates=(debian ubuntu ec2-user fedora rocky almalinux oracle centos admin)
  local current
  current="$(id -un)"

  for user in "${candidates[@]}"; do
    [[ "$user" == "$current" ]] && continue
    if id "$user" &>/dev/null; then
      die "Cloud user '$user' still exists. Tier-1 may not have completed successfully."
    fi
  done
}

### PACKAGE MANAGEMENT #######################################################
pkg_install() {
  case "$DISTRO" in
    ubuntu) sudo apt-get install -y "$@" ;;
    fedora) sudo dnf install -y "$@" ;;
  esac
}

pkg_update() {
  case "$DISTRO" in
    ubuntu) sudo apt-get update ;;
    fedora) sudo dnf makecache ;;
  esac
}

### HELIX #####################################################################
install_helix() {
  command -v hx >/dev/null 2>&1 && return
  log "Installing Helix editor"
  pkg_install helix
}

### GO ########################################################################
install_go() {
  if command -v go >/dev/null 2>&1; then
    local installed
    installed="$(go version | awk '{print $3}')"
    [[ "$installed" == "go${GO_VERSION}" ]] && return
    log "Replacing Go installation ($installed) with Go ${GO_VERSION}"
  else
    log "Installing Go ${GO_VERSION}"
  fi

  local tmp
  tmp="$(mktemp -d)"
  curl -fsSL "https://go.dev/dl/${GO_TARBALL}" -o "$tmp/$GO_TARBALL"
  sudo rm -rf /usr/local/go
  sudo tar -C /usr/local -xzf "$tmp/$GO_TARBALL"
  rm -rf "$tmp"
  log "Go ${GO_VERSION} installed"
}

### SSH HARDENING #############################################################
ssh_hardening() {
  log "Applying SSH hardening"
  pkg_install openssh-server

  local port_changed=false
  local port_conf="/etc/ssh/sshd_config.d/99-port.conf"

  if [[ -n "$SSH_PORT" ]]; then
    log "Setting SSH port to $SSH_PORT"
    echo "Port $SSH_PORT" | sudo tee "$port_conf" >/dev/null
    sudo chmod 644 "$port_conf"

    case "$DISTRO" in
      ubuntu)
        pkg_install ufw
        sudo ufw allow "${SSH_PORT}/tcp"
        ;;
      fedora)
        pkg_install firewalld
        sudo systemctl enable --now firewalld
        sudo firewall-cmd --permanent --add-port="${SSH_PORT}/tcp"
        sudo firewall-cmd --reload
        ;;
    esac
    port_changed=true
  else
    log "No --ssh-port provided; leaving SSH port unchanged"
  fi

  sudo sshd -t

  if [[ "$port_changed" == true ]]; then
    echo
    echo "SSH port changed to ${SSH_PORT}"
    echo "Your current session may disconnect."
    echo "Reconnect using:"
    echo "  ssh -p ${SSH_PORT} ${PRIMARY_USER}@$(hostname -I | awk '{print $1}')"
    echo

    case "$DISTRO" in
      ubuntu) sudo systemctl restart ssh ;;
      fedora) sudo systemctl restart sshd ;;
    esac
  fi

  local effective_port
  effective_port="$(sudo sshd -T | awk '/^port / {print $2; exit}')"
  log "Effective SSH port: ${effective_port}"
  log "SSH hardening complete"
}

### BYOBU #####################################################################
enable_byobu() {
  log "Enabling Byobu"
  pkg_install byobu
  byobu-enable
}

### BROWSERS ##################################################################
install_chrome() {
  command -v google-chrome >/dev/null 2>&1 && return
  log "Installing Google Chrome"

  case "$DISTRO" in
    ubuntu)
      sudo install -d -m 0755 /etc/apt/keyrings
      curl -fsSL https://dl.google.com/linux/linux_signing_key.pub |
        sudo gpg --dearmor --yes -o /etc/apt/keyrings/google-linux.gpg
      echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/google-linux.gpg] https://dl.google.com/linux/chrome/deb/ stable main" |
        sudo tee /etc/apt/sources.list.d/google-chrome.list >/dev/null
      pkg_update
      pkg_install google-chrome-stable
      ;;
    fedora)
      pkg_install https://dl.google.com/linux/direct/google-chrome-stable_current_x86_64.rpm
      ;;
  esac
}

install_edge() {
  command -v microsoft-edge >/dev/null 2>&1 && return
  log "Installing Microsoft Edge"

  case "$DISTRO" in
    ubuntu)
      sudo install -d -m 0755 /etc/apt/keyrings
      curl -fsSL https://packages.microsoft.com/keys/microsoft.asc |
        sudo gpg --dearmor --yes -o /etc/apt/keyrings/microsoft.gpg
      echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/microsoft.gpg] https://packages.microsoft.com/repos/edge stable main" |
        sudo tee /etc/apt/sources.list.d/microsoft-edge.list >/dev/null
      pkg_update
      pkg_install microsoft-edge-stable
      ;;
    fedora)
      sudo tee /etc/yum.repos.d/microsoft-edge.repo >/dev/null <<'EOF'
[microsoft-edge]
name=Microsoft Edge
baseurl=https://packages.microsoft.com/yumrepos/edge
enabled=1
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOF
      pkg_install microsoft-edge-stable
      ;;
  esac
}

### PROTON VPN ################################################################

install_protonvpn() {
  log "Installing / configuring Proton VPN"

  if ! command -v protonvpn >/dev/null 2>&1; then
    case "$DISTRO" in
      ubuntu)
        local tmp
        tmp="$(mktemp -d)"

        curl -fsSL \
          https://repo.protonvpn.com/debian/dists/stable/main/binary-all/protonvpn-stable-release_1.0.10_all.deb \
          -o "$tmp/protonvpn-release.deb"

        sudo dpkg -i "$tmp/protonvpn-release.deb"
        rm -rf "$tmp"

        pkg_update

        pkg_install \
          proton-vpn-gnome-desktop \
          wireguard \
          wireguard-tools \
          network-manager-wireguard
        ;;

      fedora)
        local fedora_version
        fedora_version="$(rpm -E %fedora)"

        local tmp
        tmp="$(mktemp -d)"
        local release_rpm="protonvpn-stable-release-1.0.5-1.noarch.rpm"
        local release_url="https://repo.protonvpn.com/fedora-${fedora_version}-stable/protonvpn-stable-release/${release_rpm}"

        curl -fsSL "$release_url" -o "$tmp/$release_rpm"

        sudo dnf install -y "$tmp/$release_rpm"
        rm -rf "$tmp"

        sudo dnf check-update --refresh || true

        pkg_install clang-libs
        pkg_install proton-vpn-gnome-desktop
        ;;
    esac
  else
    log "Proton VPN CLI already installed"
  fi

  command -v protonvpn >/dev/null 2>&1 ||
    die "Proton VPN CLI installation failed"

  configure_protonvpn_autoconnect
}

configure_protonvpn_autoconnect() {
  log "Configuring Proton VPN automatic connection"

  local bin_dir="$HOME/.local/bin"
  local systemd_dir="$HOME/.config/systemd/user"

  mkdir -p "$bin_dir" "$systemd_dir"

  cat > "$bin_dir/protonvpn-keepalive" <<'EOF'
#!/usr/bin/env bash

set -u

PROTONVPN_BIN="$(command -v protonvpn)" || exit 1

# Allow desktop networking to initialize.
sleep 10

while true; do
  status="$("$PROTONVPN_BIN" status 2>&1 || true)"

  if ! grep -Eiq '^Status:[[:space:]]*Connected' <<< "$status"; then
    echo "Proton VPN disconnected. Attempting reconnection..."
    "$PROTONVPN_BIN" connect || true
  fi

  sleep 60
done
EOF

  chmod 755 "$bin_dir/protonvpn-keepalive"

  cat > "$systemd_dir/protonvpn-connect.service" <<'EOF'
[Unit]
Description=Proton VPN Automatic Connection Monitor
After=default.target

[Service]
Type=simple
ExecStart=%h/.local/bin/protonvpn-keepalive
Restart=always
RestartSec=15

[Install]
WantedBy=default.target
EOF

  systemctl --user daemon-reload
  systemctl --user enable --now protonvpn-connect.service

  log "Proton VPN automatic connection enabled"
}

### STEAM #####################################################################
install_steam() {
  if command -v steam >/dev/null 2>&1; then
    log "Steam is already installed"
    return
  fi

  log "Installing Steam"
  case "$DISTRO" in
    ubuntu)
      if ! dpkg --print-foreign-architectures | grep -qx i386; then
        sudo dpkg --add-architecture i386
      fi
      pkg_update
      pkg_install steam-installer
      ;;
    fedora)
      local release
      release="$(rpm -E %fedora)"
      pkg_install \
        "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${release}.noarch.rpm" \
        "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${release}.noarch.rpm"
      sudo dnf makecache
      pkg_install steam
      ;;
  esac
}

### FLATPAK ###################################################################
configure_flathub() {
  if ! command -v flatpak >/dev/null 2>&1; then
    log "Installing Flatpak"
    pkg_install flatpak
  fi

  log "Ensuring the Flathub system repository is configured"
  sudo flatpak remote-add --system --if-not-exists \
    flathub https://flathub.org/repo/flathub.flatpakrepo
}

install_flatpak_app() {
  local app_id="$1"
  local app_name="$2"

  if flatpak info --system "$app_id" &>/dev/null; then
    log "$app_name is already installed"
    return
  fi

  log "Installing $app_name from Flathub"
  sudo flatpak install --system --noninteractive -y flathub "$app_id"
}

install_obsidian() {
  install_flatpak_app "md.obsidian.Obsidian" "Obsidian"
}

install_extension_manager() {
  install_flatpak_app "com.mattjakeman.ExtensionManager" "GNOME Extension Manager"
}

### VISUAL STUDIO CODE ########################################################
install_vscode() {
  if command -v code >/dev/null 2>&1; then
    log "Visual Studio Code is already installed"
    return
  fi

  log "Installing Visual Studio Code"
  case "$DISTRO" in
    ubuntu)
      sudo install -d -m 0755 /etc/apt/keyrings
      curl -fsSL https://packages.microsoft.com/keys/microsoft.asc |
        sudo gpg --dearmor --yes -o /etc/apt/keyrings/microsoft.gpg
      sudo chmod 644 /etc/apt/keyrings/microsoft.gpg

      local arch
      arch="$(dpkg --print-architecture)"
      cat <<EOF | sudo tee /etc/apt/sources.list.d/vscode.sources >/dev/null
Types: deb
URIs: https://packages.microsoft.com/repos/code
Suites: stable
Components: main
Architectures: ${arch}
Signed-By: /etc/apt/keyrings/microsoft.gpg
EOF
      pkg_update
      pkg_install code
      ;;
    fedora)
      sudo rpm --import https://packages.microsoft.com/keys/microsoft.asc
      sudo tee /etc/yum.repos.d/vscode.repo >/dev/null <<'EOF'
[code]
name=Visual Studio Code
baseurl=https://packages.microsoft.com/yumrepos/vscode
enabled=1
autorefresh=1
type=rpm-md
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOF
      sudo dnf makecache
      pkg_install code
      ;;
  esac
}

### GNOME EXTENSIONS ##########################################################
install_gnome_extensions() {
  log "Installing selected GNOME Shell extensions"

  command -v gnome-shell >/dev/null 2>&1 || die "GNOME Shell is not installed"
  command -v gnome-extensions >/dev/null 2>&1 || die "gnome-extensions command is unavailable"

  pkg_install curl jq

  local uuids=(
    "autohide-battery@sitnik.ru"
    "autohide-volume@unboiled.info"
    "ddterm@amezin.github.com"
    "tilingshell@ferrarodomenico.com"
    "quicksettings-audio-devices-hider@marcinjahn.com"
    "emoji-copy@felipeftn"
  )

  local shell_version
  shell_version="$(gnome-shell --version | awk '{print $3}' | cut -d. -f1)"

  for uuid in "${uuids[@]}"; do
    log "Checking extension: $uuid"

    local info
    info="$(curl -fsSL \
      "https://extensions.gnome.org/extension-info/?uuid=$uuid&shell_version=$shell_version" || true)"

    if [[ -z "$info" ]]; then
      log "Could not retrieve extension metadata for $uuid"
      continue
    fi

    local download_path
    download_path="$(jq -r '.download_url // empty' <<< "$info")"

    if [[ -z "$download_path" ]]; then
      log "No compatible download found for $uuid on GNOME $shell_version"
      continue
    fi

    local tmp
    tmp="$(mktemp)"
    if curl -fsSL "https://extensions.gnome.org${download_path}" -o "$tmp"; then
      gnome-extensions install --force "$tmp" || log "Could not install $uuid"
    fi
    rm -f "$tmp"
  done
}

### MAIN ######################################################################
main() {
  detect_platform
  require_root_privileges
  fail_if_wrong_user
  ensure_no_cloud_users

  log "Starting Tier-1 post-bootstrap"
  install_helix

  if [[ "$MODE_WSL" == true ]]; then
    install_go
    log "Tier-1 complete (WSL)"
    return
  fi

  if [[ "$MODE_VPS" == true ]]; then
    ssh_hardening
    log "Tier-1 complete (VPS)"
    return
  fi

  if [[ "$MODE_DESKTOP" == true ]]; then
    install_go
    enable_byobu

    # Only install GUI applications in a graphical session.
    if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
      install_chrome
      install_edge
      install_protonvpn
      install_steam

      configure_flathub
      install_obsidian
      install_extension_manager

      install_vscode
      install_gnome_extensions
    else
      log "No graphical session detected; skipping desktop applications"
    fi

    log "Tier-1 complete (Desktop)"
  fi
}

main "$@"
