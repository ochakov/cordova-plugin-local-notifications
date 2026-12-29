#!/bin/zsh
# Builds the app for the in-app tests: a throwaway copy of a Cordova app, with this version of the plugin and the
# test plugin in it. The project itself is only read. Firebase Analytics and Crashlytics stay off in the copy,
# so that no test shows up in the real reports.
#   zsh tests/in-app/make-app.sh <project> <directory> android          debug build
#   zsh tests/in-app/make-app.sh <project> <directory> android-release  R8 build, signed with the debug key
#   zsh tests/in-app/make-app.sh <project> <directory> ios              simulator build
# Prints the path of the app. The copy is <directory>/app, the logs are in <directory>/build: next to the copy, because
# hooks of a project may search it for Xcode projects. Run it again after a change of the plugin.
set -e
[[ $# == 3 && -f $1/config.xml && $3 == (android|android-release|ios) ]] || { sed -n '2,10p' $0; exit 2 }
project=${1:A} target=$3 plugin=${0:A:h:h:h}
mkdir -p $2/app $2/build
app=${2:A}/app logs=${2:A}/build
export LANG=en_US.UTF-8 ANDROID_HOME=${ANDROID_HOME:-$HOME/Library/Android/sdk} JAVA_HOME=${JAVA_HOME:-$(/usr/libexec/java_home -v 17)}

run() {    # log file, command; shows the end of the log if the command fails
    local log=$logs/$1.log; shift
    print "$(date +%T) $*[1,3]" >&2
    "$@" > $log 2>&1 || { grep -E 'error:|Error:|FAILURE|went wrong|FAILED' -A3 $log | head -30 >&2; print "failed, see $log" >&2; exit 1 }
}

# Without build results, store builds and signing material
[[ -d $app/platforms ]] || run copy rsync -a \
    --exclude '/platforms/ios/build' --exclude '/platforms/ios/App.xcarchive' \
    --exclude '/platforms/android/app/build' --exclude '/platforms/android/build' \
    --exclude '/platforms/android/CordovaLib/build' --exclude '/platforms/android/.gradle' \
    --exclude '*.apk' --exclude '*.aab' --exclude '*.ipa' --exclude '*.idsig' --exclude '*-mapping.txt' \
    --exclude '*.keystore' --exclude '/sign*' --exclude '/pepk.jar' --exclude '/.idea' --exclude '/.gradle' $project/ $app/
cd $app

for id in cordova-plugin-local-notification-tests cordova-plugin-local-notification-push cordova-plugin-local-notification; do
    [[ -d plugins/$id ]] && run remove cordova plugin remove $id --nosave
done
run add cordova plugin add $plugin --nosave
[[ -d plugins/cordova-plugin-firebasex-messaging ]] && run add-push cordova plugin add $plugin/push --nosave
run add-tests cordova plugin add $plugin/tests/in-app --nosave
# With the platform: a bare "cordova prepare" does not run the hooks inside <platform name="ios">
run prepare cordova prepare ${target%-release}

if [[ $target == android* ]]; then
    # prepare writes these entries again, so this comes last
    python3 - platforms/android/app/src/main/AndroidManifest.xml <<'PY'
import re, sys
path = sys.argv[1]
manifest = open(path).read()
for name in 'firebase_analytics_collection_enabled', 'firebase_crashlytics_collection_enabled':
    manifest = re.sub(r'\s*<meta-data[^>]*android:name="%s"[^>]*/>' % name, '', manifest)
    manifest = manifest.replace('</application>', '    <meta-data android:name="%s" android:value="false" />\n    </application>' % name, 1)
# Lets run-android.js send messages: normally only Google Play services may do that
receiver = '    <receiver android:name="com.google.firebase.iid.FirebaseInstanceIdReceiver" android:exported="true" tools:remove="android:permission" />\n'
if 'localnotifications.push' in manifest and receiver not in manifest:
    manifest = manifest.replace('</application>', receiver + '    </application>', 1)
open(path, 'w').write(manifest)
PY
    cd platforms/android
    out=$app/platforms/android/app/build/outputs/apk
    if [[ $target == android ]]; then
        run build tools/gradlew cdvBuildDebug --console=plain
        print $out/debug/app-debug.apk
    else
        run build tools/gradlew cdvBuildRelease -x :app:uploadCrashlyticsMappingFileRelease --console=plain
        tools=($ANDROID_HOME/build-tools/*(nOn))
        run align $tools[1]/zipalign -P 16 -f 4 $out/release/*-unsigned.apk $out/release/test.apk
        run sign $tools[1]/apksigner sign --ks ~/.android/debug.keystore --ks-pass pass:android $out/release/test.apk
        print $out/release/test.apk
    fi
else
    for key in FirebaseCrashlyticsCollectionEnabled FIREBASE_ANALYTICS_COLLECTION_ENABLED; do
        plutil -replace $key -bool NO platforms/ios/App/App-Info.plist
    done
    # Take the Swift packages from the DerivedData folder of the project, otherwise Xcode loads them again
    packages=$logs/SourcePackages resolve=()
    derived=$(defaults read com.apple.dt.Xcode IDECustomDerivedDataLocation 2>/dev/null || print ~/Library/Developer/Xcode/DerivedData)
    for dir in $derived/App-*(N); do
        [[ "$(plutil -extract WorkspacePath raw $dir/info.plist 2>/dev/null)" == $project/platforms/ios/App.xcworkspace ]] || continue
        if [[ ! -d $packages ]]; then
            run packages rsync -a $dir/SourcePackages/ $packages/
            sed -i '' -e "s#$dir/SourcePackages#$packages#g" -e "s#$project/#$app/#g" $packages/workspace-state.json
        fi
        resolve=(-disableAutomaticPackageResolution)
    done
    cd platforms/ios
    run build xcodebuild -workspace App.xcworkspace -scheme App -configuration Debug -sdk iphonesimulator \
        -destination 'generic/platform=iOS Simulator' ARCHS=arm64 -derivedDataPath $logs/DerivedData \
        -clonedSourcePackagesDirPath $packages $resolve -skipPackagePluginValidation COMPILER_INDEX_STORE_ENABLE=NO build
    print $app/platforms/ios/build/Debug-iphonesimulator/*.app
fi
