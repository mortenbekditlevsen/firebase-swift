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

# Runs a command on Linux with a Secret Service, as on a desktop: a D-Bus
# session with GNOME Keyring, its login keyring unlocked. For the libsecret
# tests (LibsecretKeychainTests). Needs dbus, gnome-keyring and libsecret-1-0:
#
#   apt-get install -y --no-install-recommends dbus gnome-keyring libsecret-1-0
#   scripts/with-secret-service.sh swift test --filter LibsecretKeychainTests

set -euo pipefail

if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
  exec dbus-run-session -- "$0" "$@"
fi

# A throwaway login keyring: --unlock creates it with the password it reads,
# and it becomes the default collection.
export XDG_DATA_HOME="${XDG_DATA_HOME:-$(mktemp -d)}"
printf 'firebase-tests' | gnome-keyring-daemon --unlock --components=secrets >/dev/null
exec "$@"
