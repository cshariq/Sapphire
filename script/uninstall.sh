#!/usr/bin/env bash
set -u

APP="/Applications/Sapphire.app"
ID="com.cshariq.sapphire"
TEAM="KVQFWJ7C7S"
HELPER="system/com.shariq.sapphireHelper"
DRIVER="/Library/Audio/Plug-Ins/HAL/SapphireAudioDriver.driver"
SUDO_MODULE_DIR="/Library/Sapphire"
SUDO_CONFIG="/etc/pam.d/sudo_local"
LATEST_PKG="https://github.com/cshariq/Sapphire/releases/latest/download/Sapphire.pkg"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
EXTENSIONS="FinderSync FileProvider Share AndroidWidgets"
DRIVE_RECORDS="$HOME/Library/Application Support/FileProvider"

# Sapphire puts its fans, charge limit, drive and helper back itself while it quits, so give it time.
# With --app-is-quitting it was closed from Settings and is already on its way out.
quit_sapphire() {
  local waited=0
  $app_is_quitting || osascript -e "quit app id \"$ID\"" >/dev/null 2>&1
  while pgrep -u "$UID" -x Sapphire >/dev/null; do
    if (( waited == 40 )) && $app_is_quitting; then
      osascript -e "quit app id \"$ID\"" >/dev/null 2>&1
    elif (( waited >= 60 )); then
      pkill -u "$UID" -x Sapphire
      sleep 2
      pkill -9 -u "$UID" -x Sapphire
      return
    fi
    sleep 1
    waited=$((waited + 1))
  done
}

# macOS only lets the app itself take its phone drive out of Finder. If the app goes first, the drive's
# folder can't be opened or deleted any more, and Finder hangs on it. Older versions don't know the
# option and would just open, so check for it first.
remove_drives_with_app() {
  local process waited=0
  grep -qs -- "--remove-drives" "$APP/Contents/Resources/uninstall.sh" || return
  "$APP/Contents/MacOS/Sapphire" --remove-drives </dev/null >/dev/null 2>&1 &
  process=$!
  while kill -0 "$process" 2>/dev/null; do
    if (( waited >= 20 )); then
      kill -9 "$process" 2>/dev/null
      break
    fi
    sleep 1
    waited=$((waited + 1))
  done
  wait "$process" 2>/dev/null
}

# Every copy macOS knows, including ones in the Trash, in Downloads or already deleted.
registered_extensions() {
  local name
  for name in $EXTENSIONS; do
    pluginkit -mADvv -i "$ID.$name" 2>/dev/null
  done | sed -n 's/^[[:space:]]*Path = //p' | sort -u
}

unregister_extensions() {
  local appex
  {
    registered_extensions
    for appex in "$APP"/Contents/PlugIns/*.appex; do
      [[ -e "$appex" ]] && echo "$appex"
    done
  } | sort -u | while IFS= read -r appex; do
    pluginkit -r "$appex" >/dev/null 2>&1
    "$LSREGISTER" -u "${appex%/Contents/PlugIns/*}" >/dev/null 2>&1
  done
}

# Each phone's drive has its own database folder with a random name. macOS tags it with the drive it
# belongs to, which tells it apart from iCloud Drive's and other apps' folders next to it.
is_sapphire_drive() {
  [[ "$(xattr -p com.apple.file-provider-domain-id "$1" 2>/dev/null)" == "$ID.FileProvider/"* ]]
}

remove_drive_records() {
  local folder found=false
  [[ -d "$DRIVE_RECORDS/$ID.FileProvider" ]] && found=true
  for folder in "$DRIVE_RECORDS"/*; do
    [[ -d "$folder" ]] && is_sapphire_drive "$folder" && found=true
  done
  $found || return
  killall fileproviderd 2>/dev/null
  for folder in "$DRIVE_RECORDS"/*; do
    [[ -d "$folder" ]] && is_sapphire_drive "$folder" && rm -rf "$folder"
  done
  rm -rf "$DRIVE_RECORDS/$ID.FileProvider"
  killall fileproviderd 2>/dev/null
}

download_latest() {
  package="$(mktemp -d)/Sapphire.pkg"
  curl -fL --progress-bar -o "$package" "$LATEST_PKG" || return 1
  local signature
  signature="$(pkgutil --check-signature "$package" 2>/dev/null)" || return 1
  [[ "$signature" == *"1. Developer ID Installer: "*"($TEAM)"* ]]
}

move_app_to_trash() {
  [[ -d "$APP" ]] || return
  echo "Moving Sapphire to the Trash (Finder may ask for your password)..."
  osascript -e "tell application \"Finder\" to delete POSIX file \"$APP\"" >/dev/null 2>&1
  if [[ -d "$APP" ]] && ! $reinstall; then
    echo "Finder couldn't move it, so it is deleted instead (asks for your password)..."
    sudo rm -rf "$APP"
  fi
}

remove_system_parts() {
  local sudo_module_listed=false updated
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
}

remove_data() {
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
    "$HOME/Library/Group Containers/$TEAM.com.shariq.sapphire" \
    "$HOME/Library/Containers/$ID".* \
    "$HOME/Library/Application Scripts/$ID".* \
    "$HOME/Library/Application Scripts/group.$ID" \
    "$HOME/Library/Application Scripts/$TEAM.com.shariq.sapphire"
}

# Says what is left, so nobody is told Sapphire is gone while a part of it can still load in Finder.
report_leftovers() {
  local name folder appex copies
  known_extensions="$known_extensions
$(registered_extensions)"
  if [[ -d "$APP" ]] && ! $reinstall; then
    echo "Sapphire is still in $APP. Drag it to the Trash yourself."
  fi
  copies="$(echo "$known_extensions" | while IFS= read -r appex; do
    [[ -d "$appex" ]] && [[ "$appex" != "$HOME/.Trash/"* ]] && echo "${appex%/Contents/PlugIns/*}"
  done | grep -vxF "$APP" | sort -u)"
  if [[ -n "$copies" ]]; then
    echo "There are other copies of Sapphire on this Mac. Delete them too, or they can bring its extensions back:"
    echo "$copies" | sed 's/^/  /'
  else
    for name in $EXTENSIONS; do
      if ! $reinstall && pluginkit -m -i "$ID.$name" 2>/dev/null | grep -q "$ID"; then
        pluginkit -e ignore -i "$ID.$name"
        echo "Turned off the leftover $name extension. If you install Sapphire again, turn it back on in"
        echo "System Settings > General > Login Items & Extensions."
      fi
    done
  fi
  $reinstall && return
  for folder in "$HOME/Library/CloudStorage"/*; do
    if [[ -d "$folder" ]] && is_sapphire_drive "$folder"; then
      echo "Your phone's drive is still in Finder, and it can make Finder hang: $folder"
      echo "macOS only lets Sapphire remove it. Install the latest Sapphire from"
      echo "https://github.com/cshariq/Sapphire/releases/latest, then choose Uninstall in Settings > About."
    fi
  done
}

main() {
  local assume_yes=false argument answer
  reinstall=false
  app_is_quitting=false
  package=""
  known_extensions="$(registered_extensions)"
  for argument in "$@"; do
    case "$argument" in
      --yes|-y) assume_yes=true ;;
      --reinstall) reinstall=true ;;
      --app-is-quitting) app_is_quitting=true ;;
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
  quit_sapphire

  if $reinstall; then
    echo "Downloading the latest Sapphire..."
    if ! download_latest; then
      rm -f "$package"
      echo "Couldn't download it, so nothing was removed. Check your internet connection and try again,"
      echo "or get the latest version from https://github.com/cshariq/Sapphire/releases/latest"
      [[ -d "$APP" ]] && open "$APP"
      exit 1
    fi
  fi

  echo "Removing the Finder and File Provider extensions..."
  remove_drives_with_app
  unregister_extensions
  move_app_to_trash
  # Again now that the app is gone: while it is installed, macOS can add its extensions straight back.
  unregister_extensions
  remove_drive_records
  remove_system_parts
  $reinstall || remove_data

  echo "Refreshing Finder and Quick Look..."
  "$LSREGISTER" -gc >/dev/null 2>&1
  qlmanage -r >/dev/null 2>&1
  qlmanage -r cache >/dev/null 2>&1
  killall Finder 2>/dev/null

  report_leftovers
  if $reinstall; then
    open "$package"
    echo "Follow the installer to finish reinstalling Sapphire."
  elif [[ ! -d "$APP" ]]; then
    echo "Sapphire is removed. Restart your Mac to finish removing the camera extension."
  fi
}

main "$@"
