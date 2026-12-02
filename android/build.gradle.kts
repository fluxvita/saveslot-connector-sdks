plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.android.library) apply false
    // Puts the Kotlin version of gradle/libs.versions.toml on the build's classpath: Android
    // Gradle Plugin's built-in Kotlin compiles with it.
    alias(libs.plugins.kotlin.compose) apply false
}
