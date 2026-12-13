plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
dependencies {
    implementation(files("libs/sherpa-onnx.aar"))
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.22.0")
}

android {
    namespace = "com.talkcraft.app"
    compileSdk = 35
    defaultConfig {
        applicationId = "com.talkcraft.app"
        minSdk = 28; targetSdk = 35; versionCode = 2; versionName = "2.0.0"
        ndk { abiFilters += "arm64-v8a" }
    }
    androidResources { noCompress += "onnx" }   // supaya assets.openFd() bisa dipakai
    packaging {
        jniLibs {
            useLegacyPackaging = true
            excludes += setOf("lib/x86/**", "lib/x86_64/**", "lib/armeabi-v7a/**")
            pickFirsts += "**/libonnxruntime.so"
        }
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
}
