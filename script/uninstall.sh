#!/usr/bin/env bash
# Removes Sapphire and everything it registers with macOS: the Finder, File Provider and
# Share extensions, the privileged helper, the microphone driver, the camera extension,
# its privacy permissions and its data. Also cleans up after Sapphire.app was deleted by hand.
# Usage: bash uninstall.sh
set -u

APP="/Applications/Sapphire.app"
ID="com.cshariq.sapphire"
HELPER="system/com.shariq.sapphireHelper"
DRIVER="/Library/Audio/Plug-Ins/HAL/SapphireAudioDriver.driver"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

echo "This removes Sapphire, its settings and its privacy permissions."
echo "Files kept only on the Sapphire file shelf are deleted too."
read -r -p "Continue? [y/N] " answer < /dev/tty
[[ "${answer:-}" == [yY] ]] || exit 0

echo "Quitting Sapphire..."
osascript -e "quit app id \"$ID\"" >/dev/null 2>&1
pkill -x Sapphire 2>/dev/null

echo "Removing the Finder and File Provider extensions..."
extensions_ignored=false
if [[ -d "$APP" ]]; then
  for appex in "$APP"/Contents/PlugIns/*.appex; do
    pluginkit -r "$appex"
  done
  "$LSREGISTER" -u "$APP"
else
  # Without the app they can't be unregistered by path, so switch them off instead.
  for ext in FinderSync FileProvider Share AndroidWidgets; do
    pluginkit -e ignore -i "$ID.$ext"
  done
  extensions_ignored=true
fi
# A File Provider domain left behind without its extension makes Finder hang on Desktop files.
killall fileproviderd 2>/dev/null
rm -rf "$HOME/Library/Application Support/FileProvider/$ID.FileProvider"

if [[ -d "$APP" ]]; then
  # Through Finder rather than rm, so macOS also removes the camera extension inside the app.
  echo "Moving Sapphire to the Trash (Finder may ask for your password)..."
  osascript -e "tell application \"Finder\" to delete POSIX file \"$APP\"" >/dev/null || echo "Couldn't move it. Drag $APP to the Trash yourself."
fi

if launchctl print "$HELPER" >/dev/null 2>&1 || [[ -e "$DRIVER" ]]; then
  echo "Removing the helper and the microphone driver (asks for your password)..."
  sudo launchctl bootout "$HELPER" 2>/dev/null
  if [[ -e "$DRIVER" ]]; then
    sudo rm -rf "$DRIVER" "/Library/Application Support/Sapphire/ContinuityMic.ring"
    sudo rmdir "/Library/Application Support/Sapphire" 2>/dev/null
    sudo launchctl kickstart -k system/com.apple.audio.coreaudiod
  fi
fi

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

echo "Refreshing Finder and Quick Look..."
"$LSREGISTER" -gc
qlmanage -r >/dev/null 2>&1
qlmanage -r cache >/dev/null 2>&1
killall Finder 2>/dev/null

echo "Sapphire is removed. Restart your Mac to finish removing the camera extension."
if $extensions_ignored; then
  echo "If you install Sapphire again, turn its Finder extension back on in"
  echo "System Settings > General > Login Items & Extensions."
fi
