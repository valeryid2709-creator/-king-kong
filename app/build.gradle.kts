plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.rickandprime"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.rickandprime"
        minSdk = 23
        targetSdk = 35
        versionCode = 4
        versionName = "0.5.1"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}
