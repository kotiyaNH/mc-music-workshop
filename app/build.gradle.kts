import java.util.Base64

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// 固定签名：CI 每版用同一把 keystore，覆盖安装不冲突。
// 仓库只存 signing/debug.keystore.b64，工作流构建前还原；本地缺文件时这里自动解码。
val fixedKeystoreFile = rootProject.file("signing/debug.keystore")
if (!fixedKeystoreFile.exists()) {
    val encoded = rootProject.file("signing/debug.keystore.b64").readText()
    fixedKeystoreFile.parentFile.mkdirs()
    fixedKeystoreFile.writeBytes(Base64.getMimeDecoder().decode(encoded))
}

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
        versionCode = 2
        versionName = "0.2.0"
    }

    signingConfigs {
        getByName("debug") {
            storeFile = fixedKeystoreFile
            storeType = "PKCS12"
            storePassword = "dGSTgxDximZ2CNGuTecdzb7ThiVyeWgm"
            keyAlias = "mcmusic"
            keyPassword = "dGSTgxDximZ2CNGuTecdzb7ThiVyeWgm"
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
