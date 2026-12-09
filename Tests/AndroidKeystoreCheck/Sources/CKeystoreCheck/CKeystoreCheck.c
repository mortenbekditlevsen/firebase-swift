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

#include "CKeystoreCheck.h"

#include <jni.h>
#include <stdlib.h>

/// `static native String run(String phase, int sdk)` in KeystoreCheck.java.
JNIEXPORT jstring JNICALL Java_KeystoreCheck_run(JNIEnv *env, jclass type, jstring phase,
                                                 jint sdk) {
  JavaVM *vm = NULL;
  if ((*env)->GetJavaVM(env, &vm) != JNI_OK) {
    return (*env)->NewStringUTF(env, "GetJavaVM failed");
  }
  const char *name = (*env)->GetStringUTFChars(env, phase, NULL);
  char *failures = keystore_check_run(vm, name, sdk);
  (*env)->ReleaseStringUTFChars(env, phase, name);
  jstring result = (*env)->NewStringUTF(env, failures);
  free(failures);
  return result;
}
