import java.util.Base64

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// 签名密钥只从环境变量读取，绝不进仓库。CI 约定变量名
// （GitHub Secrets / Codemagic 加密变量同名注入）：
//   ANDROID_KEYSTORE_B64       新签名 keystore（PKCS12）文件的 base64
//   ANDROID_KEYSTORE_PASSWORD  keystore 口令
//   ANDROID_KEY_ALIAS          密钥别名（缺省 midiplayer）
//   ANDROID_KEY_PASSWORD       密钥口令（缺省同 keystore 口令）
// 旧名 KEYSTORE_B64 / KEYSTORE_PASSWORD / KEY_ALIAS /
// KEY_PASSWORD 仅作回退读取，新配置一律用上面的 ANDROID_* 名。
// 说实话：无密钥时构建不崩，但 release 产出的是未签名包
// （app-release-unsigned.apk），不能直接安装、也不能覆盖
// 已装版本，必须补齐 Secrets 重新构建出签名包再分发；
// 有密钥时 release/debug 都用这把新钥签名，与旧签名断
// 覆盖（装新版前先在旧版导出同步包，再卸载重装）。
fun signingEnv(primary: String, legacy: String): String? =
    System.getenv(primary)?.takeIf { it.isNotBlank() }
        ?: System.getenv(legacy)?.takeIf { it.isNotBlank() }

val keystoreB64 = signingEnv("ANDROID_KEYSTORE_B64", "KEYSTORE_B64")
    ?.replace(Regex("\\s"), "")
val keystorePassword =
    signingEnv("ANDROID_KEYSTORE_PASSWORD", "KEYSTORE_PASSWORD")
val keyAliasEnv =
    signingEnv("ANDROID_KEY_ALIAS", "KEY_ALIAS") ?: "midiplayer"
val keyPasswordEnv =
    signingEnv("ANDROID_KEY_PASSWORD", "KEY_PASSWORD")
        ?: keystorePassword
val releaseKeystoreFile =
    layout.buildDirectory.file("signing/release.p12").get().asFile
val hasReleaseSigning =
    !keystoreB64.isNullOrEmpty() && !keystorePassword.isNullOrEmpty()
if (hasReleaseSigning) {
    releaseKeystoreFile.parentFile.mkdirs()
    releaseKeystoreFile.writeBytes(
        Base64.getDecoder().decode(keystoreB64),
    )
} else {
    println(
        "警告：未注入 ANDROID_KEYSTORE_B64/" +
            "ANDROID_KEYSTORE_PASSWORD，本次 release 为未签名包" +
            "（不能直接安装），补齐 Secrets 后重新构建。",
    )
}
android {
    namespace = "ci.kz.kotiya.midiplayer"
    compileSdk {
        version = release(37) {
            minorApiLevel = 2
        }
    }

    defaultConfig {
        applicationId = "ci.kz.kotiya.midiplayer"
        minSdk = 26
        targetSdk = 37
        versionCode = 103
        versionName = "27.8.39"

        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64")
        }
        externalNativeBuild {
            cmake {
                cppFlags += "-O2"
            }
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = releaseKeystoreFile
                storeType = "PKCS12"
                storePassword = keystorePassword
                keyAlias = keyAliasEnv
                keyPassword = keyPasswordEnv
            }
        }
    }

    buildTypes {
        debug {
            // 有新钥时 debug 与 release 同钥，方便覆盖互装；
            // 无钥时保持 Android 默认 debug 签名。
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
        release {
            isMinifyEnabled = false
            isDebuggable = false
            // 无密钥时不设签名：产出未签名 release 包，
            // 构建不崩（见文件头警告），补 Secrets 再出签名包。
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    androidResources {
        // sf2 不压缩，首次启动直接从 assets 拷出给 TinySoundFont 读
        noCompress += "sf2"
    }

    packaging {
        jniLibs {
            useLegacyPackaging = false
        }
    }
}

dependencies {
    val bom = platform("androidx.compose:compose-bom:2026.02.00")
    implementation(bom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    // @Preview 只在 Ui2Previews 布局验证用：正式包不带
    // tooling-preview 库，debug 渲染预览时才进包
    compileOnly(bom)
    compileOnly("androidx.compose.ui:ui-tooling-preview")
    debugImplementation(bom)
    debugImplementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.core:core:1.13.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    // Mochi Compose 0.7.0（官方 feice11，0.7.1 未发布勿写）：
    // iOS 风动效/G2 圆角/AGSL 液态玻璃，逐屏替换安卓 UI
    implementation("io.github.feice11:mochi-compose:0.7.0")
    // mochi-icons 0.7.0：Lucide 图标（ISC，非 SF Symbols 几何），
    // 作者仓库 feice11 与许可证已核，许可页已署名
    implementation("io.github.feice11:mochi-icons:0.7.0")
}
