import java.util.Base64
import javax.inject.Inject
import org.gradle.process.ExecOperations

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}


abstract class ClipSailStoreEntry : DefaultTask() {
    @get:Input abstract val entryPoint: Property<String>
    @get:Internal abstract val appRoot: DirectoryProperty
    @TaskAction fun check() {
        val root = appRoot.get().asFile.canonicalFile
        val target = root.resolve(entryPoint.get()).canonicalFile
        require(target.isFile && target == root.resolve("lib/main.dart").canonicalFile) {
            "Store Release must use lib/main.dart; explicit lab releases require -PclipsailLabRelease=true."
        }
    }
}

abstract class ClipSailStoreAssets @Inject constructor(private val processes: ExecOperations) : DefaultTask() {
    @get:InputDirectory @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val inputDirectory: DirectoryProperty
    @get:OutputDirectory abstract val outputDirectory: DirectoryProperty
    @get:InputFile abstract val filterScript: RegularFileProperty
    @get:InputFile abstract val dartExecutable: RegularFileProperty
    @get:InputFile abstract val dependencyLock: RegularFileProperty
    @get:Internal abstract val appRoot: DirectoryProperty

    @TaskAction fun prepare() {
        val output = outputDirectory.get().asFile
        output.deleteRecursively()
        inputDirectory.get().asFile.copyRecursively(output, overwrite = true)
        processes.exec {
            workingDir(appRoot.get().asFile)
            commandLine(dartExecutable.get().asFile, "run", filterScript.get().asFile, output.resolve("flutter_assets"))
        }
    }
}

// Public verification key read from this app's Play Console licensing panel.
// This is public material shipped in the binary, not a service credential.
// An explicit empty property keeps isolated negative-test builds unconfigured.
val clipsailPlayBillingPublicKey = providers.gradleProperty("clipsailPlayBillingPublicKey")
    .orElse(providers.fileContents(layout.projectDirectory.file("play-billing-public-key.txt")).asText.map { it.trim() }).get()
val clipsailPlayBillingKeyLiteral = "\"" + clipsailPlayBillingPublicKey
    .replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "\\r") + "\""

val clipsailDartDefines = providers.gradleProperty("dart-defines").orElse("").get()
    .split(',').filter(String::isNotBlank)
    .map { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }
val clipsailCommunityBuild = "CLIPSAIL_COMMUNITY_BUILD=true" in clipsailDartDefines

val clipsailLabRelease = providers.gradleProperty("clipsailLabRelease").orNull == "true"
val clipsailTarget = providers.gradleProperty("target").orNull ?: "lib/main.dart"
// Resolve aliases before selecting product support. A lab-like filename that
// points at the product entry must retain the product's qualified minimum.
val clipsailAppRoot = rootProject.layout.projectDirectory.dir("..").asFile.canonicalFile
val clipsailProductEntry = clipsailAppRoot.resolve(clipsailTarget).canonicalFile ==
    clipsailAppRoot.resolve("lib/main.dart").canonicalFile
val clipsailLabTarget = clipsailTarget.substringAfterLast('/').let {
    it == "lab_main.dart" || it.startsWith("phase0_")
}
if (clipsailLabRelease) {
    require(clipsailLabTarget) { "Lab release identity is restricted to explicit lab/harness entry points." }
}
val clipsailProductDebug = providers.gradleProperty("clipsailProductDebug").orNull == "true"
if (clipsailProductDebug) {
    val root = rootProject.layout.projectDirectory.dir("..").asFile.canonicalFile
    require(!clipsailLabRelease && root.resolve(clipsailTarget).canonicalFile == root.resolve("lib/main.dart").canonicalFile) {
        "Product Debug review requires lib/main.dart and excludes lab Release."
    }
}
val performanceLab = providers.gradleProperty("vcPerformanceLab").orNull == "true"
if (performanceLab) {
    val root = rootProject.layout.projectDirectory.dir("..").asFile.canonicalFile
    val target = root.resolve(clipsailTarget).canonicalFile
    require(clipsailLabRelease && target.isFile && target == root.resolve("lib/phase0_performance_harness.dart").canonicalFile) {
        "Performance metrics require explicit lab release identity and lib/phase0_performance_harness.dart."
    }
}

// Separate absent-owned billing test installation only; ordinary Debug remains dev identity.
val clipsailBillingDebug = providers.gradleProperty("clipsailBillingDebug").orNull == "true"
if (clipsailBillingDebug) {
    require(clipsailTarget == "lib/main.dart" && clipsailProductEntry &&
        !clipsailProductDebug && !clipsailLabRelease && !performanceLab) {
        "Billing Debug requires lib/main.dart and excludes product review, lab and performance modes."
    }
}

if (clipsailCommunityBuild) {
    require(clipsailProductEntry && !clipsailLabRelease && !clipsailProductDebug &&
        !clipsailBillingDebug && !performanceLab && "CLIPSAIL_BILLING_ENABLED=true" !in clipsailDartDefines) {
        "Community builds require lib/main.dart and exclude store billing and lab modes."
    }
}
val clipsailAppName = if (clipsailCommunityBuild) "ClipSail Community" else "ClipSail Dev"

android {
    namespace = "com.example.video_converter"
    compileSdk = 36
    ndkVersion = "29.0.14206865"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.clipsail.converter"
        testApplicationId = "com.example.video_converter.test"
        // Keep historical lab coverage available without promising API 29 in
        // the product. Native libraries retain their compatible API 29 floor.
        minSdk = if (clipsailProductEntry) 33 else 29
        targetSdk = 36
        ndk {
            abiFilters.clear()
            abiFilters += listOf("arm64-v8a")
        }
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        buildConfigField("String", "CLIPSAIL_PLAY_BILLING_PUBLIC_KEY", clipsailPlayBillingKeyLiteral)
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        buildConfigField("boolean", "CLIPSAIL_COMMUNITY_BUILD", clipsailCommunityBuild.toString())
        resValue("string", "app_name", clipsailAppName)
    }

    buildFeatures { resValues = true; buildConfig = true }

    buildTypes {
        debug {
            resValue("string", "app_name", clipsailAppName)
        }
        release {
            val label = when {
                clipsailCommunityBuild -> clipsailAppName
                clipsailLabRelease -> "ClipSail Lab"
                else -> "ClipSail"
            }
            resValue("string", "app_name", label)
            // Store review artifacts are unsigned until owner-controlled signing
            // is configured. Only explicitly opted-in lab releases use debug keys.
            if (clipsailLabRelease || clipsailCommunityBuild) signingConfig = signingConfigs.getByName("debug")
        }
    }
    // Shared observer sources belong ONLY to the instrumentation APK. Read
    // them directly so the compiled helper cannot drift from a copied version.
    sourceSets.getByName("androidTest").java.srcDir("../../tooling/native_ui")
    sourceSets.getByName("main").java.srcDir(
        if (performanceLab) "src/performanceLab/kotlin" else "src/noPerformanceLab/kotlin"
    )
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
    implementation("com.android.billingclient:billing:9.1.0")
    implementation("com.google.android.play:review:2.0.2")
    // Same locally built artifact used by the Flutter binding. The OS timeout
    // path must cancel native FFmpeg even if Dart is being suspended.
    implementation("com.arthenica:ffmpeg-kit-next:9.0.0")
    implementation("androidx.core:core:1.13.1")
    // Flutter's debug-only integration_test plugin brings runner 1.3.0 into
    // debugRuntimeClasspath. Align it with the instrumentation runner because
    // AGP consistently resolves the app and test runtime classpaths.
    debugImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.4.0")
}

androidComponents {
    beforeVariants(selector().all()) { variant ->
        if (clipsailBillingDebug && variant.buildType != "debug") variant.enable = false
    }
    onVariants { variant ->
        if (clipsailCommunityBuild) variant.applicationId.set("app.clipsail.community")
        if (!clipsailCommunityBuild && (variant.buildType != "release" || clipsailLabRelease)) {
            variant.applicationId.set(when {
                variant.buildType == "debug" && clipsailBillingDebug -> "app.clipsail.converter"
                variant.buildType == "debug" && clipsailProductDebug -> "app.clipsail.review"
                else -> "com.example.video_converter"
            })
        }
        if (variant.buildType == "release" && !clipsailLabRelease) {
            val entryCheck = tasks.register<ClipSailStoreEntry>("checkClipSailStoreEntry") {
                entryPoint.set(clipsailTarget)
                appRoot.set(rootProject.layout.projectDirectory.dir(".."))
            }
            tasks.matching { it.name == "preReleaseBuild" }.configureEach { dependsOn(entryCheck) }
            val storeAssets = tasks.register<ClipSailStoreAssets>("prepare${variant.name.replaceFirstChar { it.uppercase() }}StoreAssets") {
                val root = rootProject.layout.projectDirectory.dir("..")
                appRoot.set(root)
                filterScript.set(root.file("scripts/prepare_release_assets.dart"))
                dartExecutable.set(root.file(".toolchains/flutter/bin/dart"))
                dependencyLock.set(root.file("pubspec.lock"))
                // Flutter's pinned plugin copies into merged assets separately
                // from AGP's merger, so its write must precede this transform.
                dependsOn("copyFlutterAssets${variant.name.replaceFirstChar { it.uppercase() }}")
            }
            variant.artifacts.use(storeAssets)
                .wiredWithDirectories(ClipSailStoreAssets::inputDirectory, ClipSailStoreAssets::outputDirectory)
                .toTransform(com.android.build.api.artifact.SingleArtifact.ASSETS)
        }
    }
}
