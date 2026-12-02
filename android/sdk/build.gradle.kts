// The saveslot connector SDK: an Android library. It builds with the project's settings
// (gradle/libs.versions.toml), except its own minimum Android version.

plugins {
    alias(libs.plugins.android.library)
}

/** The lowest Android version the SDK supports. */
val sdkMinSdk = 26

val projectMinSdk = libs.versions.minSdk.get().toInt()
if (projectMinSdk < sdkMinSdk) {
    throw GradleException(
        "minSdk is $projectMinSdk in gradle/libs.versions.toml; " +
            "the saveslot connector SDK supports $sdkMinSdk and above",
    )
}

android {
    namespace = "com.fluxvita.saveslot.connector"
    compileSdk = libs.versions.compileSdk.get().toInt()

    defaultConfig {
        minSdk = sdkMinSdk
        consumerProguardFiles("consumer-rules.pro")
    }

    val jvm = JavaVersion.toVersion(libs.versions.jvmTarget.get())
    compileOptions {
        sourceCompatibility = jvm
        targetCompatibility = jvm
    }
}

dependencies {
    api(libs.okhttp)
    api(libs.kotlinx.coroutines.core)
    implementation(libs.kotlinx.serialization.json)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}
