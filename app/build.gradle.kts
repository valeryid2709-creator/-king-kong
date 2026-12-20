plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.rickandprime"
    compileSdk = 35

    defaultConfig {
        // Unique ID for this release: install alongside the previous APK.
        // 0.4.0 includes the refined street, door interaction and character animation.
        applicationId = "com.rickandprime.lastwitness.v04"
        minSdk = 23
        targetSdk = 35
        versionCode = 4
        versionName = "0.4.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}
