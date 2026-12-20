plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.rickandprime"
    compileSdk = 35

    defaultConfig {
        // Keep the established LAST WITNESS 0.3 package ID so Android updates it in place.
        // 0.4.0 includes the refined street, door interaction and character animation.
        applicationId = "com.rickandprime.lastwitness.v03"
        minSdk = 23
        targetSdk = 35
        versionCode = 5
        versionName = "0.5.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}
