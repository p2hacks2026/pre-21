plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.shikadoko"
    // flutter_local_notifications 23 / androidx.core 1.19 が 37 以上を要求
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications が要求
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.shikadoko"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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
}

// 通知音（#42）：assets/notify_se/ の音声ファイルを res/raw/ に同期する。
// flutter_local_notifications の RawResourceAndroidNotificationSound は res/raw の名前で音を指定するため。
// 選ぶのはファイル名順で最初の1つ。res/raw には "notify_se_" + 英小文字・数字・_ にした名前で置く。
// lib/services/notify_sound.dart の NotifySound.pick / rawResourceName と同じ規則にしておくこと。
// コピーしたファイルは .gitignore で除外している（元のファイルは assets/notify_se/ で管理する）。
val syncNotifySounds by tasks.registering {
    group = "shikadoko"
    description = "assets/notify_se/ の通知音を res/raw/ にコピーする"
    val srcDir = rootProject.file("../assets/notify_se")
    val rawDir = file("src/main/res/raw")
    val extensions = setOf("wav", "mp3", "ogg", "m4a")
    // 中身の比較だけなので毎回実行する（ファイルの削除にも追従させるため）
    outputs.upToDateWhen { false }
    doLast {
        val picked = srcDir.listFiles()
            ?.filter { it.isFile && !it.name.startsWith(".") && it.extension.lowercase() in extensions }
            ?.sortedBy { it.name }
            ?.firstOrNull()
        val target = picked?.let {
            val base = it.nameWithoutExtension.lowercase().replace(Regex("[^a-z0-9_]"), "_")
            File(rawDir, "notify_se_$base.${it.extension.lowercase()}")
        }
        rawDir.listFiles()
            ?.filter { it.name.startsWith("notify_se_") && it != target }
            ?.forEach {
                it.delete()
                logger.lifecycle("通知音: 古い ${it.name} を res/raw から消しました")
            }
        if (picked == null || target == null) {
            logger.lifecycle("通知音: assets/notify_se/ に音声ファイルがないため、端末の標準の通知音を使います")
            return@doLast
        }
        if (!target.exists() || !target.readBytes().contentEquals(picked.readBytes())) {
            rawDir.mkdirs()
            picked.copyTo(target, overwrite = true)
            logger.lifecycle("通知音: ${picked.name} を res/raw/${target.name} にコピーしました")
        }
    }
}

tasks.named("preBuild") { dependsOn(syncNotifySounds) }
