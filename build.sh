#!/bin/zsh
# Builds the command line tool and StorageLens.app with swiftc (no Xcode needed).
set -e
cd "${0:A:h}"
B=.build
mkdir -p $B
FLAGS=(-O -swift-version 5 -target arm64-apple-macosx14.0)

swiftc $FLAGS -parse-as-library -wmo -emit-library -static -module-name StorageCore \
  -emit-module -emit-module-path $B/StorageCore.swiftmodule -o $B/libStorageCore.a Sources/StorageCore/*.swift Sources/StorageCore/Insights/*.swift
swiftc $FLAGS -I $B -L $B -lStorageCore -o $B/storagelens Sources/storagelens/*.swift

app_sources=(Sources/StorageLensApp/*.swift(N))
(( $#app_sources )) || exit 0
APP=StorageLens.app/Contents
mkdir -p $APP/MacOS
swiftc $FLAGS -parse-as-library -I $B -L $B -lStorageCore -o $APP/MacOS/StorageLens Sources/StorageLensApp/*.swift
cp Info.plist $APP/Info.plist
# Lets the app check for updates: which commit it was built from, and where the source is.
if commit=$(git rev-parse HEAD 2>/dev/null); then
  /usr/libexec/PlistBuddy -c "Add :StorageLensCommit string $commit" -c "Add :StorageLensSource string $PWD" $APP/Info.plist
fi
# A fixed certificate keeps macOS permissions across rebuilds; an ad-hoc signature does not.
IDENTITY="StorageLens Signing"
if security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
  codesign --force -s "$IDENTITY" StorageLens.app
else
  codesign --force -s - StorageLens.app
  echo "Note: signed ad-hoc, so macOS forgets permissions after each rebuild (see README)."
fi
echo "Built $PWD/StorageLens.app"

# Keep an installed copy in Applications current, but never swap it out while it is open.
INSTALLED=/Applications/StorageLens.app
if [[ -z $NO_INSTALL && -d $INSTALLED && $(defaults read $INSTALLED/Contents/Info CFBundleIdentifier 2>/dev/null) == local.storagelens ]]; then
  if pgrep -x StorageLens >/dev/null; then
    echo "Not updated: $INSTALLED (quit StorageLens, then run ./build.sh again)."
  else
    rm -rf $INSTALLED
    ditto StorageLens.app $INSTALLED
    echo "Updated $INSTALLED"
  fi
fi
