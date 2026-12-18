import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "io.github.alhan.hermes_gateway"
    // 0.8.0 — flutter_local_notifications 23.x + androidx.core 1.19 API 37
    // istiyor (flutter.compileSdkVersion=36 yetersiz; AAR metadata denetimi).
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // 0.8.0 — fln core library desugaring gerektiriyor.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "io.github.alhan.hermes_gateway"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (rootProject.file("key.properties").exists()) {
            create("release") {
                val props = Properties()
                rootProject.file("key.properties").inputStream().use { props.load(it) }
                storeFile = rootProject.file(props.getProperty("storeFile"))
                storePassword = props.getProperty("storePassword")
                keyAlias = props.getProperty("keyAlias")
                keyPassword = props.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            val allowDebugSigning =
                (project.findProperty("allowDebugSigning") as String?)?.toBoolean() ?: false
            val releaseRequested =
                gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
            signingConfig = when {
                rootProject.file("key.properties").exists() ->
                    signingConfigs.getByName("release")
                allowDebugSigning -> signingConfigs.getByName("debug")
                releaseRequested -> throw GradleException(
                    "Release build needs key.properties or -PallowDebugSigning=true"
                )
                else -> signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // 0.8.0 — fln desugaring bağımlılığı (sürüm plugin'inkle aynı).
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("androidx.appcompat:appcompat:1.7.1")
}

flutter {
    source = "../.."
}
