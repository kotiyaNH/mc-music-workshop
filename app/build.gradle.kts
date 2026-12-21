plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// 固定签名（v0.2.6 起新钥匙）：keystore 与密码只存 GitHub Secrets，
// CI 构建前还原 signing/debug.keystore 并注入环境变量；仓库内无签名文件。
val fixedKeystoreFile = rootProject.file("signing/debug.keystore")

android {
    namespace = "ci.kz.kotiya.mcmusic"
    compileSdk {
        version = release(37) {
            minorApiLevel = 2
        }
    }

    defaultConfig {
        applicationId = "ci.kz.kotiya.mcmusic"
        minSdk = 26
        targetSdk = 37
        versionCode = 11
        versionName = "2.0.2"
    }

    signingConfigs {
        getByName("debug") {
            storeFile = fixedKeystoreFile
            storeType = "PKCS12"
            storePassword = System.getenv("MCMUSIC_KEYSTORE_PASSWORD") ?: ""
            keyAlias = System.getenv("MCMUSIC_KEY_ALIAS") ?: "mcmusic"
            keyPassword = System.getenv("MCMUSIC_KEY_PASSWORD") ?: ""
        }
    }

    buildTypes {
        debug {
            // 固定签名，聊天内交付覆盖安装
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
}

dependencies {
    val bom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(bom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core:1.13.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
}
