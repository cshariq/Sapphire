#!/usr/bin/env bash
set -u

APP="/Applications/Sapphire.app"
ID="com.cshariq.sapphire"
HELPER="system/com.shariq.sapphireHelper"
DRIVER="/Library/Audio/Plug-Ins/HAL/SapphireAudioDriver.driver"
SUDO_MODULE_DIR="/Library/Sapphire"
SUDO_CONFIG="/etc/pam.d/sudo_local"
LATEST_PKG="https://github.com/cshariq/Sapphire/releases/latest/download/Sapphire.pkg"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

assume_yes=false
reinstall=false
for argument in "$@"; do
  case "$argument" in
    --yes|-y) assume_yes=true ;;
    --reinstall) reinstall=true ;;
    *) echo "Usage: bash uninstall.sh [--yes] [--reinstall]"; exit 2 ;;
  esac
done

if ! $assume_yes; then
  if $reinstall; then
    echo "This replaces Sapphire with a fresh copy of the latest version. Your settings are kept."
  else
    echo "This removes Sapphire, its settings and its privacy permissions."
    echo "Files kept only on the Sapphire file shelf are deleted too."
  fi
  read -r -p "Continue? [y/N] " answer < /dev/tty
  [[ "${answer:-}" == [yY] ]] || exit 0
fi

echo "Quitting Sapphire..."
osascript -e "quit app id \"$ID\"" >/dev/null 2>&1
pkill -x Sapphire 2>/dev/null

echo "Removing the Finder and File Provider extensions..."
extensions_ignored=false
if [[ -d "$APP" ]]; then
  for appex in "$APP"/Contents/PlugIns/*.appex; do
    [[ -e "$appex" ]] && pluginkit -r "$appex"
  done
  "$LSREGISTER" -u "$APP"
else
  for ext in FinderSync FileProvider Share AndroidWidgets; do
    pluginkit -e ignore -i "$ID.$ext"
  done
  extensions_ignored=true
fi
killall fileproviderd 2>/dev/null
rm -rf "$HOME/Library/Application Support/FileProvider/$ID.FileProvider"

if [[ -d "$APP" ]]; then
  echo "Moving Sapphire to the Trash (Finder may ask for your password)..."
  osascript -e "tell application \"Finder\" to delete POSIX file \"$APP\"" >/dev/null || echo "Couldn't move it. Drag $APP to the Trash yourself."
fi

sudo_module_listed=false
grep -qs pam_sapphire_faceid "$SUDO_CONFIG" && sudo_module_listed=true

if launchctl print "$HELPER" >/dev/null 2>&1 || [[ -e "$DRIVER" ]] || [[ -e "$SUDO_MODULE_DIR" ]] || $sudo_module_listed; then
  echo "Removing the helper, the microphone driver and the sudo module (asks for your password)..."
  sudo launchctl bootout "$HELPER" 2>/dev/null
  if [[ -e "$DRIVER" ]]; then
    sudo rm -rf "$DRIVER" "/Library/Application Support/Sapphire/ContinuityMic.ring"
    sudo rmdir "/Library/Application Support/Sapphire" 2>/dev/null
    sudo launchctl kickstart -k system/com.apple.audio.coreaudiod
  fi
  if $sudo_module_listed; then
    updated="$(mktemp)"
    grep -v pam_sapphire_faceid "$SUDO_CONFIG" > "$updated"
    if sudo install -m 444 -o root -g wheel "$updated" "$SUDO_CONFIG"; then
      sudo_module_listed=false
    else
      echo "Couldn't update $SUDO_CONFIG. Give Terminal Full Disk Access, or delete the pam_sapphire_faceid line yourself."
      echo "Sapphire's sudo module stays in $SUDO_MODULE_DIR until that line is gone, so sudo keeps working."
    fi
    rm -f "$updated"
  fi
  if ! $sudo_module_listed && [[ -e "$SUDO_MODULE_DIR" ]]; then
    sudo rm -rf "$SUDO_MODULE_DIR"
  fi
fi

if ! $reinstall; then
  echo "Removing settings and data..."
  defaults delete "$ID" 2>/dev/null
  defaults delete "group.$ID.firebase" 2>/dev/null
  tccutil reset All "$ID" >/dev/null 2>&1
  rm -rf "$HOME/Library/Application Support/$ID" \
    "$HOME/Library/Application Support/Sapphire" \
    "$HOME/Library/Application Support/com.shariq.Sapphire.FileShelf" \
    "$HOME/Library/Caches/$ID" \
    "$HOME/Library/Caches/com.sapphire.faceid" \
    "$HOME/Library/HTTPStorages/$ID" \
    "$HOME/Library/HTTPStorages/$ID.binarycookies" \
    "$HOME/Library/WebKit/$ID" \
    "$HOME/Library/Logs/Sapphire" \
    "$HOME/Library/Group Containers/group.$ID" \
    "$HOME/Library/Containers/$ID".* \
    "$HOME/Library/Application Scripts/$ID".* \
    "$HOME/Library/Application Scripts/group.$ID"
fi

echo "Refreshing Finder and Quick Look..."
"$LSREGISTER" -gc
qlmanage -r >/dev/null 2>&1
qlmanage -r cache >/dev/null 2>&1
killall Finder 2>/dev/null

if $reinstall; then
  echo "Downloading the latest Sapphire..."
  package="$(mktemp -d)/Sapphire.pkg"
  if curl -fL --progress-bar -o "$package" "$LATEST_PKG"; then
    open "$package"
    echo "Follow the installer to finish reinstalling Sapphire."
  else
    echo "Couldn't download it. Get the latest version from https://github.com/cshariq/Sapphire/releases/latest"
  fi
else
  echo "Sapphire is removed. Restart your Mac to finish removing the camera extension."
fi
if $extensions_ignored; then
  echo "If you install Sapphire again, turn its Finder extension back on in"
  echo "System Settings > General > Login Items & Extensions."
fi
