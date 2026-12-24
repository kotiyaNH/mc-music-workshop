import java.util.Base64

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// 签名密钥只从环境变量读取（CI 里由 GitHub Secrets 注入 KEYSTORE_B64 /
// KEYSTORE_PASSWORD / KEY_ALIAS / KEY_PASSWORD），不进仓库。
// 本地无 secret 时不设固定签名，回退 Android 默认 debug 签名，不崩。
val keystoreB64 = System.getenv("KEYSTORE_B64")?.replace(Regex("\\s"), "")
val keystorePassword = System.getenv("KEYSTORE_PASSWORD")
val keyAliasEnv = System.getenv("KEY_ALIAS") ?: "midiplayer"
val keyPasswordEnv = System.getenv("KEY_PASSWORD") ?: keystorePassword
val fixedKeystoreFile = layout.buildDirectory.file("signing/fixed.p12").get().asFile
val hasFixedSigning = !keystoreB64.isNullOrEmpty() && !keystorePassword.isNullOrEmpty()
if (hasFixedSigning) {
    fixedKeystoreFile.parentFile.mkdirs()
    fixedKeystoreFile.writeBytes(Base64.getDecoder().decode(keystoreB64))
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
        versionCode = 59
        versionName = "27.3.4"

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
        if (hasFixedSigning) {
            getByName("debug") {
                storeFile = fixedKeystoreFile
                storeType = "PKCS12"
                storePassword = keystorePassword
                keyAlias = keyAliasEnv
                keyPassword = keyPasswordEnv
            }
        }
    }

    buildTypes {
        debug {
            signingConfig = signingConfigs.getByName("debug")
        }
        release {
            isMinifyEnabled = false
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
    val bom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(bom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core:1.13.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
}
