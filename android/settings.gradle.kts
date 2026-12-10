pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        // Keep local mirror priority; overseas CI can use official sources only.
        val useMirrors = providers.environmentVariable("FQAPP_USE_MAVEN_MIRRORS")
            .orNull?.equals("false", ignoreCase = true) != true
        if (useMirrors) {
            maven { url = uri("https://maven.aliyun.com/repository/google") }
            maven { url = uri("https://maven.aliyun.com/repository/central") }
            maven { url = uri("https://maven.aliyun.com/repository/gradle-plugin") }
            maven { url = uri("https://maven.aliyun.com/repository/public") }
        }
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.3" apply false
}

include(":app")

// Keep the locked plugin runtime sources, but migrate their Android build DSL.
// Adapter projects use the original package's source sets, including Kotlin.
// Neither the shared cache nor Flutter's generated plugin metadata is modified.
// Separate project directories also work when Pub and the app are on different drives.
val pluginSources = mutableMapOf<String, File>()
for ((name, version) in mapOf("package_info_plus" to "9.0.1", "wakelock_plus" to "1.5.2")) {
    val descriptor = project(":$name")
    val manifest = descriptor.projectDir.parentFile.resolve("pubspec.yaml").readText()
    check(Regex("(?m)^version: ${Regex.escape(version)}\\s*$").containsMatchIn(manifest)) {
        "Review the AGP 9 build adapter for $name after upgrading its locked version ($version)."
    }
    pluginSources[name] = descriptor.projectDir
    descriptor.projectDir = file("plugin_builds/$name")
}
gradle.beforeProject {
    pluginSources[name]?.let { source ->
        extensions.extraProperties["fqappPluginSource"] = source
    }
}
