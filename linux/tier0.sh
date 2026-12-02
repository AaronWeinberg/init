
#!/usr/bin/env bash
# Tier 0 – minimal, deterministic, multi-distro system bootstrap
#
# Supported distributions:
#   - Ubuntu
#   - Fedora
#
# Supported modes:
#   --vps
#   --desktop
#   --wsl

set -Eeuo pipefail

### CONFIG ####################################################################

BASE_URL="https://raw.githubusercontent.com/AaronWeinberg/init/master"

LINUX_DOTFILES_URL="$BASE_URL/dotfiles/linux"
SHARED_GIT_URL="$BASE_URL/dotfiles/shared/git"
SHARED_HELIX_URL="$BASE_URL/dotfiles/shared/helix"
SSH_AUTH_KEYS_URL="$BASE_URL/dotfiles/shared/ssh/id_ed25519.pub"

PRIMARY_USER="aaron"

NVM_VERSION="v0.39.7"
DEFAULT_NODE_VERSION="--lts"

DEFAULT_USER_REMOVAL_SCHEDULED=0

### LOGGING ###################################################################

log() {
  printf '[bootstrap] %s\n' "$*"
}

die() {
  printf '[bootstrap] ERROR: %s\n' "$*" >&2
  exit 1
}

### MODE FLAGS ################################################################

MODE_VPS=0
MODE_DESKTOP=0
MODE_WSL=0

NEW_HOSTNAME=""

usage() {
  cat <<EOF
Usage: $0 [--vps | --desktop | --wsl]

Modes:
  --vps       Configure a VPS
  --desktop   Configure a desktop installation
  --wsl       Configure a WSL installation
EOF
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --vps)
      MODE_VPS=1
      NEW_HOSTNAME="vps"
      ;;
    --desktop)
      MODE_DESKTOP=1
      NEW_HOSTNAME="desktop"
      ;;
    --wsl)
      MODE_WSL=1
      NEW_HOSTNAME="wsl"
      ;;
    -h|--help)
      usage
      ;;
    *)
      usage
      ;;
  esac
  shift
done

(( MODE_VPS + MODE_DESKTOP + MODE_WSL == 1 )) || usage

### PRIVILEGES ################################################################

if [[ "$(id -u)" -ne 0 ]]; then
  die "Run this script as root: sudo $0 --desktop"
fi

### OS DETECTION ##############################################################

[[ -f /etc/os-release ]] || die "Cannot identify operating system"

source /etc/os-release

DISTRO="${ID:-unknown}"

case "$DISTRO" in
  ubuntu)
    DISTRO_FAMILY="debian"
    ;;
  fedora)
    DISTRO_FAMILY="fedora"
    ;;
  *)
    die "Unsupported distribution: ${PRETTY_NAME:-$DISTRO}"
    ;;
esac

log "Detected ${PRETTY_NAME:-$DISTRO}"

### HOSTNAME ##################################################################

configure_hostname() {
  log "Setting hostname to '$NEW_HOSTNAME'"

  if command -v hostnamectl &>/dev/null; then
    hostnamectl set-hostname "$NEW_HOSTNAME"
  else
    printf '%s\n' "$NEW_HOSTNAME" > /etc/hostname
    hostname "$NEW_HOSTNAME" || true
  fi
}

### PACKAGE MANAGEMENT ########################################################

install_packages() {
  case "$DISTRO_FAMILY" in
    debian)
      DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
      ;;
    fedora)
      dnf install -y "$@"
      ;;
  esac
}

update_package_metadata() {
  log "Updating package metadata"

  case "$DISTRO_FAMILY" in
    debian)
      apt-get update -y
      ;;
    fedora)
      dnf makecache --refresh
      ;;
  esac
}

install_base_packages() {
  log "Installing base packages"

  case "$DISTRO_FAMILY" in
    debian)
      install_packages \
        ca-certificates \
        curl \
        dos2unix \
        git \
        htop \
        wget \
        python3 \
        python3-pip \
        python3-venv \
        build-essential \
        locales \
        sudo
      ;;
    fedora)
      install_packages \
        ca-certificates \
        curl \
        dos2unix \
        git \
        htop \
        wget \
        python3 \
        python3-pip \
        gcc \
        gcc-c++ \
        make \
        glibc-langpack-en \
        sudo \
        policycoreutils
      ;;
  esac
}

### LOCALE ####################################################################

configure_locale() {
  log "Configuring locale"

  case "$DISTRO_FAMILY" in
    debian)
      if [[ -f /etc/locale.gen ]]; then
        sed -i \
          -e 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' \
          -e 's/^# *en_GB.UTF-8 UTF-8/en_GB.UTF-8 UTF-8/' \
          /etc/locale.gen

        locale-gen
      fi

      update-locale LANG=en_US.UTF-8
      ;;
    fedora)
      localectl set-locale LANG=en_US.UTF-8
      ;;
  esac
}

### USERS #####################################################################

configure_sudo() {
  local user="$1"
  local group

  case "$DISTRO_FAMILY" in
    debian)
      group="sudo"
      ;;
    fedora)
      group="wheel"
      ;;
  esac

  log "Adding '$user' to '$group' group"

  usermod -aG "$group" "$user"

  log "Configuring passwordless sudo"

  printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$user" \
    > "/etc/sudoers.d/$user"

  chmod 440 "/etc/sudoers.d/$user"

  visudo -cf "/etc/sudoers.d/$user" >/dev/null
}

create_primary_user() {
  if id "$PRIMARY_USER" &>/dev/null; then
    log "User '$PRIMARY_USER' already exists"
  else
    log "Creating primary user '$PRIMARY_USER'"

    useradd -m -s /bin/bash "$PRIMARY_USER"
  fi

  configure_sudo "$PRIMARY_USER"
}

configure_ssh() {
  local ssh_dir="/home/$PRIMARY_USER/.ssh"
  local auth_keys="$ssh_dir/authorized_keys"

  log "Configuring SSH authorized keys"

  install -d -m 700 -o "$PRIMARY_USER" -g "$PRIMARY_USER" "$ssh_dir"

  curl -fsSL "$SSH_AUTH_KEYS_URL" -o "$auth_keys"

  chown "$PRIMARY_USER:$PRIMARY_USER" "$auth_keys"
  chmod 600 "$auth_keys"

  # Restore SELinux contexts on Fedora.
  if [[ "$DISTRO_FAMILY" == "fedora" ]] &&
     command -v restorecon &>/dev/null; then
    restorecon -RF "$ssh_dir"
  fi
}

### CLOUD-INIT ################################################################

disable_cloud_init_user_management() {
  local config_dir="/etc/cloud/cloud.cfg.d"

  if ! command -v cloud-init &>/dev/null; then
    log "cloud-init not installed; skipping cloud-init configuration"
    return
  fi

  log "Disabling cloud-init user management"

  mkdir -p "$config_dir"

  cat > "$config_dir/99-disable-user-management.cfg" <<EOF
users: []
disable_root: true
preserve_hostname: true
EOF
}

get_default_cloud_user() {
  case "$DISTRO_FAMILY" in
    debian)
      echo "ubuntu"
      ;;
    fedora)
      echo "fedora"
      ;;
  esac
}

schedule_default_user_removal() {
  local default_user
  local removal_command

  default_user="$(get_default_cloud_user)"

  if ! id "$default_user" &>/dev/null; then
    log "Default cloud user '$default_user' not found; skipping removal"
    return
  fi

  case "$DISTRO_FAMILY" in
    debian)
      removal_command="/usr/sbin/deluser --remove-home $default_user"
      ;;
    fedora)
      removal_command="/usr/sbin/userdel --remove $default_user"
      ;;
  esac

  log "Scheduling removal of '$default_user' on next boot"

  cat > /etc/systemd/system/remove-default-user.service <<EOF
[Unit]
Description=Remove default cloud user
After=cloud-final.service multi-user.target

[Service]
Type=oneshot
ExecStart=$removal_command
ExecStartPost=/usr/bin/systemctl disable remove-default-user.service
ExecStartPost=/usr/bin/rm -f /etc/systemd/system/remove-default-user.service
ExecStartPost=/usr/bin/systemctl daemon-reload

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable remove-default-user.service

  DEFAULT_USER_REMOVAL_SCHEDULED=1
}

### USER ENVIRONMENT ##########################################################

install_dotfiles() {
  log "Installing user dotfiles"

  sudo -u "$PRIMARY_USER" -H bash -lc "
    set -euo pipefail

    wget -q -O \"\$HOME/.bashrc\" \"$LINUX_DOTFILES_URL/.bashrc\"
    wget -q -O \"\$HOME/.bash_aliases\" \"$LINUX_DOTFILES_URL/.bash_aliases\"
    wget -q -O \"\$HOME/.inputrc\" \"$LINUX_DOTFILES_URL/.inputrc\"

    wget -q -O \"\$HOME/.gitconfig\" \"$SHARED_GIT_URL/.gitconfig\"
    wget -q -O \"\$HOME/.gitignore_global\" \"$SHARED_GIT_URL/.gitignore_global\"

    mkdir -p \"\$HOME/.config/helix\"

    wget -q -O \"\$HOME/.config/helix/config.toml\" \"$SHARED_HELIX_URL/config.toml\"
    wget -q -O \"\$HOME/.config/helix/languages.toml\" \"$SHARED_HELIX_URL/languages.toml\"

    if [[ ! -d \"\$HOME/.nvm\" ]]; then
      curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/$NVM_VERSION/install.sh | bash
    fi

    set +u
    source \"\$HOME/.nvm/nvm.sh\"
    set -u

    nvm install $DEFAULT_NODE_VERSION

    npm install -g eslint prettier pnpm typescript
  "

  if [[ "$DISTRO_FAMILY" == "fedora" ]] &&
     command -v restorecon &>/dev/null; then
    restorecon -RF "/home/$PRIMARY_USER"
  fi
}

### MAIN ######################################################################

main() {
  configure_hostname

  update_package_metadata
  install_base_packages

  configure_locale

  if [[ "$MODE_VPS" -eq 1 ]]; then
    create_primary_user
    configure_ssh
    disable_cloud_init_user_management
    schedule_default_user_removal
  else
    # Desktop and WSL installations should already have the primary user.
    if ! id "$PRIMARY_USER" &>/dev/null; then
      die "User '$PRIMARY_USER' does not exist. Create it before running Tier 0."
    fi
  fi

  # Install user dotfiles and development environment in every mode.
  install_dotfiles

  log "Tier-0 complete ($DISTRO)"

  if [[ "$DEFAULT_USER_REMOVAL_SCHEDULED" -eq 1 ]]; then
    echo
    echo "Default user removal scheduled."
    echo "A reboot is required before Tier 1."

    read -r -p "Reboot now? [y/N] " ans
    [[ "$ans" =~ ^[yY]$ ]] && reboot
  fi
}

main "$@"

