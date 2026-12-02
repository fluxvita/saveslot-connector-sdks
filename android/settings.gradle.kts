pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "saveslot-connector-demo"

include(":app", ":saveslot-connector")
// The SDK. In a project created from this template the path is the SDK in node_modules/.
project(":saveslot-connector").projectDir = file("sdk")
