#!/bin/zsh
# ./build.sh          builds dist/Rullino.app for Apple silicon and Intel
# ./build.sh install  also copies it to Applications and opens it
# ./build.sh dmg      also packs dist/Rullino-for-Kodak-Charmera.dmg for distribution
set -e
cd "${0:A:h}"
flags=(-c release --arch arm64 --arch x86_64)
swift build $flags --product Rullino
app=dist/Rullino.app
rm -rf dist && mkdir -p $app/Contents/{MacOS,Resources}
cp "$(swift build $flags --show-bin-path)/Rullino" $app/Contents/MacOS/
strip -S -x $app/Contents/MacOS/Rullino
cp Resources/Info.plist $app/Contents/
cp -R Resources/*.lproj $app/Contents/Resources/
swift Resources/icon.swift dist/AppIcon.iconset
iconutil -c icns dist/AppIcon.iconset -o $app/Contents/Resources/AppIcon.icns
rm -r dist/AppIcon.iconset
codesign --force --sign - $app
case $1 in
install)
  osascript -e 'quit app id "app.rullino.mac"' 2>/dev/null || true
  for _ in {1..20}; do pgrep -qf /Applications/Rullino.app || break; sleep 0.5; done
  rm -rf /Applications/Rullino.app
  ditto $app /Applications/Rullino.app
  open /Applications/Rullino.app ;;
dmg)
  mkdir dist/dmg
  ditto $app dist/dmg/Rullino.app
  ln -s /Applications dist/dmg/Applications
  hdiutil create -quiet -volname "Rullino for Kodak Charmera" -srcfolder dist/dmg -format UDZO dist/Rullino-for-Kodak-Charmera.dmg
  rm -r dist/dmg ;;
esac
echo "Done: dist"
