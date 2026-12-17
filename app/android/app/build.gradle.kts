import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing never lives in this file. It is read from an untracked
// key.properties, or from ANDROID_KEYSTORE_* in the environment. Neither
// source is printed: a password in the Gradle log is a password in CI.
val ignoreKeyProperties = findProperty("ignoreKeyProperties") == "true"
val requireReleaseSigning =
    System.getenv("REQUIRE_RELEASE_SIGNING") == "true" ||
        findProperty("requireReleaseSigning") == "true"

data class ReleaseSigning(
    val storeFile: File,
    val storePassword: String,
    val keyAlias: String,
    val keyPassword: String,
)

fun resolveStoreFile(path: String): File {
    val direct = File(path)
    if (direct.isAbsolute) return direct
    val fromModule = file(path)
    if (fromModule.exists()) return fromModule
    return rootProject.file(path)
}

fun signingFromProperties(propsFile: File): ReleaseSigning {
    val props = Properties()
    propsFile.inputStream().use { props.load(it) }
    val storePath = props.getProperty("storeFile")?.trim().orEmpty()
    val storePassword = props.getProperty("storePassword")?.trim().orEmpty()
    val keyAlias = props.getProperty("keyAlias")?.trim().orEmpty()
    val keyPassword = props.getProperty("keyPassword")?.trim().orEmpty()
    if (storePath.isEmpty() || storePassword.isEmpty() || keyAlias.isEmpty() || keyPassword.isEmpty()) {
        throw GradleException(
            "Release signing key.properties is incomplete: storeFile, storePassword, keyAlias, and keyPassword are required.",
        )
    }
    val storeFile = resolveStoreFile(storePath)
    if (!storeFile.exists()) {
        throw GradleException("Release signing keystore was not found.")
    }
    return ReleaseSigning(storeFile, storePassword, keyAlias, keyPassword)
}

fun signingFromEnv(): ReleaseSigning? {
    val path = System.getenv("ANDROID_KEYSTORE_PATH")?.takeIf { it.isNotEmpty() }
    val storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")?.takeIf { it.isNotEmpty() }
    val keyAlias = System.getenv("ANDROID_KEY_ALIAS")?.takeIf { it.isNotEmpty() }
    val keyPassword = System.getenv("ANDROID_KEY_PASSWORD")?.takeIf { it.isNotEmpty() }
    if (path == null && storePassword == null && keyAlias == null && keyPassword == null) {
        return null
    }
    if (path == null || storePassword == null || keyAlias == null || keyPassword == null) {
        throw GradleException(
            "Release signing environment variables are incomplete: ANDROID_KEYSTORE_PATH, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS, and ANDROID_KEY_PASSWORD are all required.",
        )
    }
    val storeFile = resolveStoreFile(path)
    if (!storeFile.exists()) {
        throw GradleException("Release signing keystore was not found.")
    }
    return ReleaseSigning(storeFile, storePassword, keyAlias, keyPassword)
}

val keyPropertiesFile = rootProject.file("key.properties")
val releaseSigning: ReleaseSigning? = when {
    !ignoreKeyProperties && keyPropertiesFile.exists() -> signingFromProperties(keyPropertiesFile)
    else -> signingFromEnv()
}

if (requireReleaseSigning && releaseSigning == null) {
    throw GradleException(
        "Release signing required: provide app/android/key.properties or ANDROID_KEYSTORE_* env vars.",
    )
}

// Default release stays org.pocketscribe.app. -PpsTestBuild=true installs beside it.
val isTestBuild = (project.findProperty("psTestBuild") as String?)?.toBoolean() == true

android {
    namespace = "org.pocketscribe.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = if (isTestBuild) "org.pocketscribe.app.test" else "org.pocketscribe.app"
        manifestPlaceholders["appLabel"] = if (isTestBuild) "AI PocketScribe (Test)" else "AI PocketScribe"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val configuredSigning = releaseSigning
    signingConfigs {
        if (configuredSigning != null) {
            val signing = configuredSigning
            create("release") {
                storeFile = signing.storeFile
                storePassword = signing.storePassword
                keyAlias = signing.keyAlias
                keyPassword = signing.keyPassword
            }
        }
    }

    buildTypes {
        release {
            // key.properties or ANDROID_KEYSTORE_* when either is complete.
            // Debug keys otherwise, so a local release build still installs.
            // REQUIRE_RELEASE_SIGNING refuses that fallback.
            signingConfig = if (configuredSigning != null) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }

    if (isTestBuild) {
        // Build-type source sets override main without duplicate-resource errors.
        listOf("debug", "profile", "release").forEach { buildTypeName ->
            sourceSets.getByName(buildTypeName).res.srcDir("src/testBuild/res")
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
