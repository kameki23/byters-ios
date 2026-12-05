#!/bin/zsh
# 使い方: zsh ~/byters-build/sign_upload.sh <EASのビルドID>
# EAS(Xcode 27)で作った署名なしアーカイブを取ってきて、このMacで署名→App Store Connectへアップロード
set -e
ID=$1; D=~/byters-build/$ID; mkdir -p $D; cd $D
export PATH="$HOME/.nvm/versions/node/v22.22.0/bin:$PATH" EAS_NO_VERSION_CHECK=1
U=$(cd ~/Desktop/Byters-ios && npx -y eas-cli@27.11.0 build:view $ID --json 2>/dev/null | python3 -c "import json,sys;a=json.load(sys.stdin)['artifacts'];print(a.get('buildArtifactsUrl') or a.get('buildUrl'))")
curl -sSL -o arc.zip "$U"
rm -rf Byters.xcarchive x; mkdir x; ditto -x -k arc.zip x
A=$(find x -name "Byters.xcarchive" -maxdepth 4 | head -1); mv "$A" Byters.xcarchive
APP=Byters.xcarchive/Products/Applications/Byters.app
/usr/libexec/PlistBuddy -c "Print" $APP/Info.plist | grep -E "DTXcode |DTSDKName|CFBundleVersion"
# 権限(プッシュ・Appleでサインイン)を埋め込むため、仮の署名を付ける（書き出しで本番の署名に置き換わる）
find $APP/Frameworks -maxdepth 1 \( -name "*.framework" -o -name "*.dylib" \) -exec codesign -f -s - {} \; 2>/dev/null || true
codesign -f -s - --entitlements ~/Desktop/Byters-ios/Byters/Byters.entitlements $APP
K=(-allowProvisioningUpdates -authenticationKeyPath ~/Desktop/iosアプリキー/AuthKey_4FB8ACHPH9.p8 -authenticationKeyID 4FB8ACHPH9 -authenticationKeyIssuerID 271fc778-0dc1-47ae-b72b-c9695af03029)
rm -rf ipa; xcodebuild -exportArchive -archivePath Byters.xcarchive -exportPath ipa -exportOptionsPlist ~/Desktop/Byters-ios/ExportOptions-IPA.plist $K 2>&1 | tail -5
IPA=$(ls ipa/*.ipa); rm -rf chk; mkdir chk; ditto -x -k $IPA chk
codesign -d --entitlements - chk/Payload/Byters.app 2>&1 | grep -E "aps-environment|applesignin|team-identifier|get-task" -A1 | head
codesign -dv chk/Payload/Byters.app 2>&1 | grep -E "Authority=Apple Distribution|TeamIdentifier"
[ "$2" = "upload" ] && xcrun altool --upload-app -f $IPA -t ios --apiKey 4FB8ACHPH9 --apiIssuer 271fc778-0dc1-47ae-b72b-c9695af03029 2>&1 | grep -E "UPLOAD SUCCEEDED|ERROR|error" | head -5
echo DONE
