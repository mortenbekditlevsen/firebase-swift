#!/usr/bin/env bash
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Checks AndroidKeystoreKeychain with the Android Keystore, on the device or
# emulator adb is connected to. The unit tests run from a shell, without a Java
# VM, so they can't: this builds Tests/AndroidKeystoreCheck as a library, and
# runs it in a Java program with app_process, which has one.
#
#   scripts/android-keystore-check.sh [triple]   (default: the device's ABI, API 28)
#
# Needs the Swift SDK for Android, and an Android SDK (ANDROID_HOME) with a
# platform and build-tools, for javac and d8. SWIFT picks the swift to build
# with, and SWIFT_SDK the Swift SDK if more than one is installed.

set -euo pipefail
cd "$(dirname "$0")/../Tests/AndroidKeystoreCheck"

ANDROID_HOME=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}
adb=${ADB:-$(command -v adb || echo "$ANDROID_HOME/platform-tools/adb")}
swift=${SWIFT:-swift}

if [ $# -gt 0 ]; then
  triple=$1
else
  case "$("$adb" shell getprop ro.product.cpu.abi | tr -d '\r')" in
    arm64-v8a) triple=aarch64-unknown-linux-android28 ;;
    x86_64) triple=x86_64-unknown-linux-android28 ;;
    *) echo "Unsupported ABI; pass a triple" >&2; exit 1 ;;
  esac
fi
arch=${triple%%-*}
sdk=${SWIFT_SDK:-$("$swift" sdk list | grep -i android | head -1)}

"$swift" build --swift-sdk "$triple" --product KeystoreCheck
library=.build/$triple/debug/libKeystoreCheck.so

# The Swift runtime, and the NDK's C++ library, which the library loads.
configuration=$("$swift" sdk configure --show-configuration "$sdk" "$triple")
resources=$(echo "$configuration" | sed -n 's/^swiftResourcesPath: //p')/android
sysroot=$(echo "$configuration" | sed -n 's/^sdkRootPath: //p')
cxx=$sysroot/usr/lib/$arch-linux-android/libc++_shared.so

# The Java program, compiled against the newest platform and dexed.
platform=$(ls -d "$ANDROID_HOME"/platforms/android-* | sort -V | tail -1)
build_tools=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
java_out=.build/java
mkdir -p "$java_out"
javac --release 11 -cp "$platform/android.jar" -d "$java_out" Java/KeystoreCheck.java
"$build_tools/d8" --min-api 28 --lib "$platform/android.jar" --output "$java_out" \
  "$java_out"/KeystoreCheck.class

remote=/data/local/tmp/keystore-check
"$adb" shell "rm -rf $remote && mkdir -p $remote"
"$adb" push -q "$library" "$resources"/*.so "$cxx" "$java_out/classes.dex" "$remote/"
"$adb" shell "cd $remote && LD_LIBRARY_PATH=$remote:/system/lib64:/system/lib CLASSPATH=$remote/classes.dex \
  app_process /system/bin KeystoreCheck $remote/libKeystoreCheck.so; status=\$?; \
  rm -rf $remote /data/local/tmp/keystore-check-items; exit \$status"
