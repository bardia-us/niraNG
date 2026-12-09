import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // Apply Flutter after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

fun String.asBuildConfigString(): String =
    "\"" + replace("\\", "\\\\").replace("\"", "\\\"") + "\""

val localProperties = Properties().apply {
    val file = rootProject.file("local.properties")
    if (file.exists()) FileInputStream(file).use(::load)
}

fun privateBuildInput(name: String): String = providers
    .gradleProperty(name)
    .orElse(providers.environmentVariable(name))
    .orElse(localProperties.getProperty(name, ""))
    .get()

val telegramChannelUrl = privateBuildInput("NIRANG_TELEGRAM_URL")
val telegramContact = privateBuildInput("NIRANG_TELEGRAM_CONTACT")
val apiSpkiPins = privateBuildInput("NIRANG_API_SPKI_PINS").ifBlank {
    "sha256/Z8Ka2UpwypbfyfVFuSq2isahaWuwvepB3/4oxi5achg=,sha256/nWN7PSep5XDQdge5zK24CnCRXHr3KvzhKEGxsdqCX9E="
}
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) FileInputStream(file).use(::load)
}

android {
    namespace = "dev.nirang.client"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.nirang.client"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Migrate past historical split codes: 1000/2000/4000 + base.
        // Disable extra ABI offsets in gradle.properties so universal and
        // split APKs can update each other without a version-code downgrade.
        versionCode = 4000 + flutter.versionCode
        versionName = flutter.versionName
        // Remote policy and migrations use the publisher-controlled base,
        // not the installation code (4000 + base, identical for all ABIs).
        buildConfigField("int", "BASE_VERSION_CODE", flutter.versionCode.toString())
        buildConfigField("String", "TELEGRAM_URL", telegramChannelUrl.asBuildConfigString())
        buildConfigField("String", "TELEGRAM_CONTACT", telegramContact.asBuildConfigString())
        buildConfigField("String", "API_SPKI_PINS", apiSpkiPins.asBuildConfigString())
    }

    buildFeatures {
        buildConfig = true
    }

    sourceSets {
        getByName("test").resources.directories.add("src/main/assets")
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
            keepDebugSymbols += setOf("**/libaether_nira.so", "**/libpsiphon_nira.so")
        }
    }

    signingConfigs {
        if (keystoreProperties.isNotEmpty()) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            proguardFiles("proguard-rules.pro")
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
    implementation(files("libs/libv2ray.aar"))
    implementation(files("libs/libbox.aar"))
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("androidx.work:work-runtime-ktx:2.10.5")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20250517")
}

tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach {
    systemProperty("nirang.libv2ray.aar", file("libs/libv2ray.aar").absolutePath)
}
