import java.util.Base64
import java.util.Properties

// Parse --dart-define values forwarded by the Flutter Gradle plugin.
// Each entry is base64-encoded "KEY=VALUE"; joined as a comma-separated string.
fun parseDartDefines(project: Project): Map<String, String> {
    val raw = project.findProperty("dart-defines") as? String ?: return emptyMap()
    val result = mutableMapOf<String, String>()
    for (encoded in raw.split(",")) {
        try {
            val decoded = String(Base64.getDecoder().decode(encoded.trim()))
            val idx = decoded.indexOf('=')
            if (idx >= 0) result[decoded.substring(0, idx)] = decoded.substring(idx + 1)
        } catch (_: Exception) { /* skip malformed entry */ }
    }
    return result
}

val dartDefines = parseDartDefines(project)

plugins {
    id("com.android.application")
    // Firebase Analytics (LEAP-152). google-services.json is per flavor
    // (src/prod/ → leapwell-prod, src/training/ → leapwell-training).
    id("com.google.gms.google-services")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// google-services.json is NOT committed (public repo): release CI writes it
// from the GitHub environment secret, developers copy it from the team vault.
// WARN makes a variant whose flavor has no file still build (analytics off:
// the Dart side no-ops when Firebase can't initialise), per variant, so a
// developer with only the prod file can still build training.
googleServices {
    missingGoogleServicesStrategy =
        com.google.gms.googleservices.GoogleServicesPlugin.MissingGoogleServicesStrategy.WARN
}

val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(keystorePropertiesFile.inputStream())
}

android {
    namespace = "com.medtroniclabs.uhis_next"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        buildConfig = true
        resValues = true
    }

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        multiDexEnabled = true
        // Expose API_BASE_URL from --dart-define so native Kotlin can build
        // service-specific URLs (e.g. coaching backend) without hardcoding a host.
        // Falls back to the API_BASE_URL environment variable; no built-in default.
        buildConfigField(
            "String", "API_BASE_URL",
            "\"${dartDefines["API_BASE_URL"] ?: dartDefines["BASE_URL"] ?: System.getenv("API_BASE_URL").orEmpty()}\""
        )
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.medtroniclabs.uhis_next"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // 24+ required: MediaPipe tasks-genai (bundled in micro-coaching-sdk.aar) needs API 24.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // Real field devices are essentially never x86_64/x86 — only emulators and
        // Chromebooks are. Applies to every build type (AGP has no per-build-type ABI
        // filter), so debug/profile builds on an x86_64 emulator will no longer install.
        ndk {
            abiFilters += setOf("arm64-v8a", "armeabi-v7a")
        }
    }

    // Lets a "training" build install alongside the real production app on the
    // same device (distinct applicationId), branded "LW Training" with an
    // orange-badged icon — see lib/core/config/app_config.dart's
    // `isTrainingBuild` for the matching Dart-side flag (--dart-define=APP_FLAVOR=training).
    flavorDimensions += "env"
    productFlavors {
        create("prod") {
            dimension = "env"
            resValue("string", "app_name", "LEAPWELL")
            // applicationId unchanged: com.medtroniclabs.uhis_next
        }
        create("training") {
            dimension = "env"
            applicationIdSuffix = ".training"
            resValue("string", "app_name", "LW Training")
        }
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Falls back to the debug key only when android/key.properties is absent (e.g. a
            // fresh clone without the upload keystore) so `flutter run --release` still works.
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    // Ship every language in the Play install. The language is chosen inside
    // the app, not by the phone's system language, but Play only installs the
    // language packs matching the system language. On a phone set to English
    // the Bangla strings (e.g. the micro-coaching SDK's labels) were missing.
    bundle {
        language {
            enableSplit = false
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("androidx.core:core-splashscreen:1.0.1")
    // enableEdgeToEdge() — explicit opt-in the Play Console SDK 35 static
    // check looks for; don't rely on the version pulled in transitively via
    // FlutterFragmentActivity -> FragmentActivity.
    implementation("androidx.activity:activity-ktx:1.9.3")

    // ── Micro-coaching SDK (prebuilt AAR) ─────────────────────────────────────
    implementation(files("libs/micro-coaching-sdk.aar"))
    // OpenTelemetry API stub — SDK AAR's TelemetryManager links against this at
    // runtime; the API jar satisfies class resolution without wiring any exporter.
    implementation("io.opentelemetry:opentelemetry-api:1.48.0")
    // Transitive runtime deps (AAR does not bundle them)
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("com.google.android.material:material:1.12.0")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.8.7")
    implementation("androidx.startup:startup-runtime:1.2.0")
    implementation("org.jetbrains:markdown:0.7.3")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("androidx.media3:media3-exoplayer:1.4.1")
    implementation("androidx.media3:media3-ui:1.4.1")
    // android-pdf-viewer removed with micro-coaching-sdk 0.5.2-SNAPSHOT: the SDK's
    // PdfPagerScreen now renders via the platform android.graphics.pdf.PdfRenderer,
    // so nothing references com.github.barteksc.pdfviewer any more. Its six prebuilt
    // .so files were 4 KB-aligned and failed Play's 16 KB page-size requirement.
    implementation(platform("androidx.compose:compose-bom:2025.08.00"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.navigation:navigation-compose:2.8.9")
    implementation("androidx.room:room-runtime:2.7.0")
    implementation("androidx.room:room-ktx:2.7.0")
    implementation("androidx.work:work-runtime-ktx:2.10.1")

    // LiteRT-LM — the SDK's on-device inference engine (AAR does not bundle it). Same
    // version and kotlin-reflect exclusion as the SDK's own build.
    implementation("com.google.ai.edge.litertlm:litertlm-android:0.16.1") {
        exclude(group = "org.jetbrains.kotlin", module = "kotlin-reflect")
    }
    implementation("com.google.mediapipe:tasks-genai:0.10.24")
    implementation("com.google.mlkit:translate:17.0.3")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.squareup.okhttp3:logging-interceptor:4.12.0")
    implementation("com.squareup.retrofit2:retrofit:2.11.0")
    implementation("com.squareup.retrofit2:converter-kotlinx-serialization:2.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.8.1")
    implementation("org.apache.commons:commons-compress:1.27.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
}
