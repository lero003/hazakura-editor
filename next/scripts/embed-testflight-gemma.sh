#!/usr/bin/env bash
# Invoked by build-testflight.sh for the explicitly configured Store assembly.
set -euo pipefail
umask 022
contents=$1; host_entitlements=$2; work=$3; pack_version=$4; version=$5; build=$6; team=$7
project="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
identity="${HAZAKURA_NEXT_APP_SIGNING_CERT_SHA1:-$APPLE_SIGNING_IDENTITY}"
profile="${HAZAKURA_BACKGROUND_DOWNLOADER_PROFILE:?Supply the registered downloader profile}"
group=group.dev.hazakura.editor
service_id=dev.hazakura.editor.core-ai.service
worker_id=dev.hazakura.editor.core-ai.worker
extension_id=dev.hazakura.editor.background-downloader
service="$contents/XPCServices/$service_id.xpc"
downloader="$contents/Extensions/HazakuraNextBackgroundDownloader.appex"
service_source="$(bash "$project/scripts/build-core-ai-runtime.sh" --build-release-xpc-service)"
install -m 644 "$(dirname "$service_source")/CoreAI-Notices.txt" "$contents/Resources/CoreAI-Notices.txt"
downloader_source="$(bash "$project/scripts/build-core-ai-managed-downloader.sh" "$pack_version" "$version" "$build")"
install -d -m 755 "$service/Contents/MacOS" "$downloader/Contents/MacOS"
install -m 755 "$service_source/Contents/MacOS/"{HazakuraNextCoreAIWorker,HazakuraNextCoreAIService} "$service/Contents/MacOS/"
install -d -m 755 "$service/Contents/Resources"
install -m 644 "$project/Resources/CoreAIService-PrivacyInfo.xcprivacy" "$service/Contents/Resources/PrivacyInfo.xcprivacy"
install -m 644 "$service_source/Contents/Info.plist" "$service/Contents/"
install -m 755 "$downloader_source/Contents/MacOS/HazakuraNextBackgroundDownloader" "$downloader/Contents/MacOS/"
install -m 644 "$downloader_source/Contents/Info.plist" "$downloader/Contents/"
install -m 644 "$profile" "$downloader/Contents/embedded.provisionprofile"
ext_entitlements="$work/extension.entitlements"
install -m 600 "$project/../src-native/background-downloader/BackgroundDownloader/BackgroundDownloader.entitlements" "$ext_entitlements"
plutil -insert 'com\.apple\.application-identifier' -string "$team.$extension_id" "$ext_entitlements"
plutil -insert 'com\.apple\.developer\.team-identifier' -string "$team" "$ext_entitlements"
plutil -insert 'com\.apple\.security\.application-groups' -json '["group.dev.hazakura.editor"]' "$host_entitlements"
plutil -replace CFBundleIdentifier -string "$extension_id" "$downloader/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$service_id" "$service/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "$version" "$service/Contents/Info.plist"
plutil -insert CFBundleVersion -string "$build" "$service/Contents/Info.plist"
for plist in "$service/Contents/Info.plist" "$contents/Info.plist"; do
    plutil -insert HazakuraCoreAIManagedPackVersion -integer "$pack_version" "$plist"
done
plutil -insert BAAppGroupID -string "$group" "$contents/Info.plist"
plutil -insert BAHasManagedAssetPacks -bool true "$contents/Info.plist"
plutil -insert BAUsesAppleHosting -bool true "$contents/Info.plist"
bash "$project/scripts/check-testflight-payload-modes.sh" --prepare-app "$downloader"
codesign --force --timestamp --sign "$identity" --identifier "$worker_id" --entitlements "$project/Resources/CoreAIWorker.entitlements" "$service/Contents/MacOS/HazakuraNextCoreAIWorker"
codesign --force --timestamp --sign "$identity" --identifier "$service_id" --entitlements "$project/Resources/CoreAIProbe.entitlements" "$service"
codesign --force --timestamp --sign "$identity" --identifier "$extension_id" --entitlements "$ext_entitlements" "$downloader"
codesign --verify --strict --deep "$service"
codesign --verify --strict "$downloader"
