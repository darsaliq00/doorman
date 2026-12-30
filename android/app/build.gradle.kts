import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Release signing from keystore.properties (kept out of git). Falls back to the
// debug key when it's missing, so local/dev builds still work.
val keystoreProps = Properties().apply {
    val f = rootProject.file("keystore.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
val hasReleaseKey = keystoreProps.getProperty("storeFile") != null

android {
    namespace = "com.msinfotech.doorman"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.msinfotech.doorman"
        minSdk = 26
        targetSdk = 35
        versionCode = 72
        versionName = "4.11.0"
        ndk { abiFilters += "arm64-v8a" }
    }

    // One code base, a build per store. github: updates itself and carries the
    // router package. fdroid: updated by F-Droid, downloads the router package
    // from the matching GitHub release when setting up a router.
    flavorDimensions += "store"
    productFlavors {
        create("github") {
            dimension = "store"
            buildConfigField("boolean", "SELF_UPDATE", "true")
        }
        create("fdroid") {
            dimension = "store"
            buildConfigField("boolean", "SELF_UPDATE", "false")
        }
    }
    sourceSets["main"].assets.srcDir(layout.buildDirectory.dir("meshscript"))
    sourceSets["github"].assets.srcDir(layout.buildDirectory.dir("routerpkg"))

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // Shrink, obfuscate and strip unused code and resources: smaller APK
            // and a much harder decompile.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = if (hasReleaseKey) signingConfigs.getByName("release")
                            else signingConfigs.getByName("debug")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { viewBinding = false; buildConfig = true }
}

dependencies {
    implementation(files("libs/tsbridge.aar"))
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("com.google.android.material:material:1.12.0")
    implementation("androidx.recyclerview:recyclerview:1.3.2")
    implementation("androidx.swiperefreshlayout:swiperefreshlayout:1.1.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    // SSH to the router for setting up Doorman on it.
    implementation("com.github.mwiede:jsch:0.2.20")
    // Google Play Billing for the one-time Pro unlock.
}

// The GitHub build carries the router packages of the same version (built by
// the OpenWrt SDK into ../../dist/packages); without them the app downloads
// them from the GitHub release.
val copyRouterPackages by tasks.registering(Sync::class) {
    val v = android.defaultConfig.versionName
    from(rootProject.file("../dist/packages")) {
        include("doorman-$v-r1.apk", "doorman_$v-r1_all.ipk")
    }
    into(layout.buildDirectory.dir("routerpkg/router"))
}
// The mesh script runs on the second router too: the app copies it there.
val copyMeshScript by tasks.registering(Sync::class) {
    from(rootProject.file("../router/doorman/mesh.sh"))
    into(layout.buildDirectory.dir("meshscript"))
}
tasks.named("preBuild") { dependsOn(copyMeshScript) }
tasks.matching { it.name.startsWith("pre") && it.name.contains("Github") && it.name.endsWith("Build") }
    .configureEach { dependsOn(copyRouterPackages) }
