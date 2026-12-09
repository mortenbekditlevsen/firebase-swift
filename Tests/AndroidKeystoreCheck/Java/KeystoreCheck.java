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

import java.security.KeyStore;

/**
 * Runs AndroidKeystoreKeychain's checks (libKeystoreCheck.so) in a Java VM, with the Android
 * Keystore: app_process, as scripts/android-keystore-check.sh runs it, is a Java program without
 * an app around it, so the Keystore's provider is installed here, as an app's startup does.
 */
public class KeystoreCheck {
    static native String run(String phase, int sdk);

    public static void main(String[] args) throws Exception {
        installKeystoreProvider();
        System.load(args[0]);
        int sdk = android.os.Build.VERSION.SDK_INT;
        deleteKey();
        // In order: each phase checks what the one before left.
        String[] phases = {"discovery", "store", "threads", "keyGone", "keyCreatedConcurrently"};
        int failures = 0;
        for (String phase : phases) {
            if (phase.equals("keyGone") || phase.equals("keyCreatedConcurrently")) deleteKey();
            String result = run(phase, sdk);
            if (result.isEmpty()) {
                System.out.println("✓ " + phase);
            } else {
                System.out.println("✗ " + phase + ": " + result);
                failures++;
            }
        }
        deleteKey();
        System.out.println(failures == 0 ? "Android Keystore check passed (API " + sdk + ")"
                                         : "Android Keystore check failed");
        System.exit(failures == 0 ? 0 : 1);
    }

    private static void installKeystoreProvider() throws Exception {
        // Before Android 12, the Keystore asks the app's ActivityThread for the Application,
        // which app_process has neither of: an empty one stands in.
        if (android.os.Build.VERSION.SDK_INT < 31) {
            android.os.Looper.prepareMainLooper(); // for the ActivityThread's Handler
            Class<?> activityThreadClass = Class.forName("android.app.ActivityThread");
            java.lang.reflect.Constructor<?> constructor = activityThreadClass.getDeclaredConstructor();
            constructor.setAccessible(true);
            Object activityThread = constructor.newInstance();
            java.lang.reflect.Field current = activityThreadClass.getDeclaredField("sCurrentActivityThread");
            current.setAccessible(true);
            current.set(null, activityThread);
            java.lang.reflect.Field application = activityThreadClass.getDeclaredField("mInitialApplication");
            application.setAccessible(true);
            application.set(activityThread, new android.app.Application());
        }
        String[] names = {
            "android.security.keystore2.AndroidKeyStoreProvider", // Android 12 and later
            "android.security.keystore.AndroidKeyStoreProvider",
        };
        for (String name : names) {
            try {
                Class.forName(name).getMethod("install").invoke(null);
                return;
            } catch (ClassNotFoundException | NoSuchMethodException e) {
                // The other one.
            }
        }
        throw new IllegalStateException("No AndroidKeyStoreProvider");
    }

    private static void deleteKey() throws Exception {
        KeyStore keyStore = KeyStore.getInstance("AndroidKeyStore");
        keyStore.load(null);
        keyStore.deleteEntry("com.google.firebase.keychain");
    }
}
