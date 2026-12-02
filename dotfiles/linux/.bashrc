
# --- update() function ---
update() {
  local distro
  distro=$(. /etc/os-release && echo "$ID")

  case "$distro" in
    ubuntu|debian)
      sudo apt update -qq

      local upgrades
      upgrades=$(apt list --upgradable 2>/dev/null | grep -vc Listing || true)

      if (( upgrades > 0 )); then
        echo "📦 $upgrades package(s) can be upgraded, upgrading..."
        sudo apt -y full-upgrade &&
          sudo apt -y autoremove
      else
        echo "📦 System already up to date"
      fi
      ;;

    fedora)
      echo "📦 Checking for Fedora updates..."
      sudo dnf upgrade --refresh -y &&
        sudo dnf autoremove -y
      ;;

    *)
      echo "Unsupported distribution: $distro"
      return 1
      ;;
  esac

  # Safely empty user trash
  rm -rf "$HOME/.local/share/Trash/files/"* \
         "$HOME/.local/share/Trash/info/"*

  # Firmware updates (non-WSL, non-virtualized)
  if command -v fwupdmgr >/dev/null 2>&1 && \
     ! grep -qi microsoft /proc/version && \
     [ "$(systemd-detect-virt 2>/dev/null)" = "none" ]; then

    sudo fwupdmgr refresh >/dev/null 2>&1

    if sudo fwupdmgr get-updates --no-unreported-check 2>/dev/null |
       grep -q "Upgrade available"; then
      echo "🔧 Firmware updates found, applying..."
      sudo fwupdmgr update
    fi
  fi
}
