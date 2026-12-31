import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

fun signingValue(propertyKey: String, envKey: String): String? {
    val fromProperties = keystoreProperties.getProperty(propertyKey)?.trim()
    if (!fromProperties.isNullOrEmpty()) {
        return fromProperties
    }
    val fromEnv = System.getenv(envKey)?.trim()
    if (!fromEnv.isNullOrEmpty()) {
        return fromEnv
    }
    return null
}

val releaseStoreFilePath = signingValue("storeFile", "ANDROID_KEYSTORE_PATH")
val releaseStorePassword = signingValue("storePassword", "ANDROID_KEYSTORE_PASSWORD")
val releaseKeyAlias = signingValue("keyAlias", "ANDROID_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "ANDROID_KEY_PASSWORD")
val hasReleaseSigning =
    !releaseStoreFilePath.isNullOrEmpty() &&
        !releaseStorePassword.isNullOrEmpty() &&
        !releaseKeyAlias.isNullOrEmpty() &&
        !releaseKeyPassword.isNullOrEmpty()

android {
    namespace = "com.inkpage.reader"
    compileSdk = 37
    ndkVersion = "28.2.13676358"
    externalNativeBuild.cmake {
        path = file("src/main/cpp/CMakeLists.txt")
        version = "3.22.1"
    }

    testOptions {
        unitTests.all {
            // Robolectric needs JDK 21 file descriptors for Android 16 and later.
            it.jvmArgs("--add-exports=java.base/jdk.internal.access=ALL-UNNAMED")
            it.javaLauncher.set(javaToolchains.launcherFor {
                languageVersion.set(JavaLanguageVersion.of(21))
            })
            providers.gradleProperty("localAndroidSdks").orNull?.let { directory ->
                it.systemProperty("robolectric.dependency.dir", directory)
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.inkpage.reader"
        minSdk = 24
        targetSdk = 37
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (hasReleaseSigning) {
                storeFile = file(releaseStoreFilePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        debug {
            // The phone may already contain the signed release package. Keep
            // local debug builds installable without replacing its data or
            // requiring the release keystore.
            applicationIdSuffix = ".debug"
        }
        maybeCreate("profile").apply {
            // Keep profile validation in the same isolated package as debug.
            // Flutter's default profile variant otherwise uses the release
            // applicationId, which can make `flutter drive --profile` remove
            // or replace a user's release app before the test starts.
            applicationIdSuffix = ".debug"
            matchingFallbacks += listOf("debug")
        }
        release {
            signingConfig =
                if (hasReleaseSigning) {
                    signingConfigs.getByName("release")
                } else {
                    logger.warn(
                        "Release signing is falling back to the debug keystore. " +
                            "Configure android/key.properties or ANDROID_KEYSTORE_* env vars " +
                            "to keep APK signatures stable across releases."
                    )
                    signingConfigs.getByName("debug")
                }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.17")

    // 安裝後讓系統照 src/main/baseline-prof.txt 預先編譯開 App 與觸控的程式；
    // 不經 Google Play 安裝（直接裝 APK）時由它寫入。
    implementation("androidx.profileinstaller:profileinstaller:1.4.1")
}
