plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release builds are signed with the key from these variables. Android only
// installs an update over an app signed with the same key.
val keystorePath: String? = System.getenv("ANDROID_KEYSTORE_PATH")
val debugSigned = System.getenv("DEBUG_SIGNED") == "1"

android {
    namespace = "io.github.bergercookie.share_gphotos_immich"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.bergercookie.share_gphotos_immich"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePath != null) {
            create("release") {
                storeFile = file(keystorePath)
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                when {
                    keystorePath != null -> signingConfigs.getByName("release")
                    debugSigned -> signingConfigs.getByName("debug")
                    else -> null
                }
        }
    }

    // Google Play adds this encrypted block for its own use; reproducible
    // builds outside Play are better off without it.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }
}

// An unsigned or wrongly signed release must never slip through.
gradle.taskGraph.whenReady {
    val release = allTasks.any { it.project == project && it.name == "packageRelease" }
    if (release && keystorePath == null && !debugSigned) {
        throw GradleException(
            "No release key. Set ANDROID_KEYSTORE_PATH, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS and " +
                "ANDROID_KEY_PASSWORD, or use `just app::apk-debug-signed` for a build that cannot be updated later.",
        )
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.activity:activity-ktx:1.11.0")
    implementation("androidx.core:core-ktx:1.20.0")
    implementation("com.google.android.gms:play-services-auth:22.0.0")
}

flutter {
    source = "../.."
}
