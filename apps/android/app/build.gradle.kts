import org.gradle.api.GradleException
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

val appProject = project

val keystorePath: String? = System.getenv("MIRROR_KEYSTORE")
val keystorePassword: String? = System.getenv("MIRROR_KS_PASS")
val keyAliasName: String? = System.getenv("MIRROR_KEY_ALIAS")
val hasReleaseSigning =
    !keystorePath.isNullOrBlank() &&
        !keystorePassword.isNullOrBlank() &&
        !keyAliasName.isNullOrBlank()

val debugKsPass: String? = System.getenv("MIRROR_KS_PASS")
val debugKeyAlias: String? = System.getenv("MIRROR_KEY_ALIAS")
val hasDebugSigning = !debugKsPass.isNullOrBlank() && !debugKeyAlias.isNullOrBlank()

android {
    namespace = "com.mirroring.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.mirroring.android"
        minSdk = 29
        targetSdk = 36
        versionCode = 7
        versionName = "0.4.2"
        // MIRRORING_ALLOW_MANUAL_PAIRING: when true, the 9-digit manual check-code
        // path is enabled on the Pair screen (nypad entry). Manual entry skips
        // certificate pinning — the check code match provides verification.
        buildConfigField("boolean", "MIRRORING_ALLOW_MANUAL_PAIRING", "true")
        buildConfigField("boolean", "MIRRORING_DEV", "false")
    }

    signingConfigs {
        create("release") {
            if (hasReleaseSigning) {
                storeFile = file(keystorePath!!)
                storePassword = keystorePassword
                keyAlias = keyAliasName
                keyPassword = keystorePassword
            }
        }
        named("debug") {
            if (hasDebugSigning) {
                val home = System.getenv("HOME") ?: System.getProperty("user.home")
                storeFile = file("$home/.mirroring-signing/release.jks")
                storePassword = debugKsPass
                keyAlias = debugKeyAlias
                keyPassword = debugKsPass
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            isShrinkResources = false
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
        debug {
            isDebuggable = true
            if (hasDebugSigning) {
                signingConfig = signingConfigs.getByName("debug")
            }
        }
        create("dev") {
            initWith(getByName("release"))
            applicationIdSuffix = ".dev"
            isDebuggable = true
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
            buildConfigField("boolean", "MIRRORING_DEV", "true")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

gradle.taskGraph.whenReady {
    if (!hasReleaseSigning) {
        val releaseTasks = listOf(
            "assembleRelease", "bundleRelease", "packageRelease",
            "assembleDev", "bundleDev", "packageDev",
        )
        val needsSigning = allTasks.any { task ->
            task.project == appProject && releaseTasks.any { prefix -> task.name.startsWith(prefix) }
        }
        if (needsSigning) {
            throw GradleException(
                "Release and dev signing requires MIRROR_KEYSTORE, MIRROR_KS_PASS and MIRROR_KEY_ALIAS. " +
                    "Run ./build.sh or export all three variables.",
            )
        }
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel)
    implementation(libs.androidx.lifecycle.viewmodel.ktx)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.core)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.zxing.android.embedded)
    debugImplementation(libs.androidx.compose.ui.tooling)

    testImplementation(libs.junit)
    testImplementation(libs.kotlin.test)
}
