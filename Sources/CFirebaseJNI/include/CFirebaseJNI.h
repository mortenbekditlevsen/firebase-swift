// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

#ifndef CFIREBASEJNI_H
#define CFIREBASEJNI_H

// The NDK's JNI declarations, and its system properties (for the API level), for FirebaseCore's
// AndroidKeystoreKeychain. Empty elsewhere.
#if defined(__ANDROID__)
#include <jni.h>
#include <sys/system_properties.h>
#endif

#endif
