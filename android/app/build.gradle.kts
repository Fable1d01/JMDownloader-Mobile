import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val repositoryPath = rootProject.projectDir.parentFile.canonicalFile.toPath()
val keystorePropertiesFile = providers.environmentVariable("JMDOWNLOADER_SIGNING_PROPERTIES")
    .orNull?.takeIf { it.isNotBlank() }
    ?.let { File(it) }
    ?.canonicalFile
    ?: File(System.getProperty("user.home"), ".jmdownloader-mobile/key.properties").canonicalFile

val propertiesAreExternal = !keystorePropertiesFile.toPath().startsWith(repositoryPath)
val keystoreProperties = Properties()
if (propertiesAreExternal && keystorePropertiesFile.isFile) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

fun resolveSigningValue(envKey: String, propKey: String): String? =
    providers.environmentVariable(envKey).orNull?.takeIf { it.isNotEmpty() }
        ?: keystoreProperties.getProperty(propKey)?.takeIf { it.isNotEmpty() }

val releaseStoreFile = (
    providers.environmentVariable("ANDROID_KEYSTORE_PATH").orNull
        ?.takeIf { it.isNotBlank() }?.let { rootProject.file(it) }
        ?: keystoreProperties.getProperty("storeFile")?.takeIf { it.isNotBlank() }
            ?.let { keystorePropertiesFile.parentFile.resolve(it) }
    )?.canonicalFile
val releaseStorePassword = resolveSigningValue("ANDROID_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = resolveSigningValue("ANDROID_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = resolveSigningValue("ANDROID_KEY_PASSWORD", "keyPassword")

val releaseSigningProblem = when {
    !propertiesAreExternal -> "JMDOWNLOADER_SIGNING_PROPERTIES must point outside the repository."
    releaseStoreFile == null -> "Release signing requires an external keystore. " +
        "Configure ~/.jmdownloader-mobile/key.properties or the ANDROID_KEYSTORE_* signing variables."
    releaseStoreFile.toPath().startsWith(repositoryPath) -> "The release keystore must be outside the repository."
    !releaseStoreFile.isFile -> "Release keystore file not found. Check storeFile or ANDROID_KEYSTORE_PATH."
    releaseStorePassword == null || releaseKeyAlias == null || releaseKeyPassword == null ->
        "Release signing requires a keystore password, key alias, and key password."
    else -> null
}

val verifyReleaseSigning = tasks.register("verifyReleaseSigning") {
    doLast {
        releaseSigningProblem?.let { throw GradleException(it) }
    }
}
tasks.matching { it.name == "preReleaseBuild" }.configureEach {
    dependsOn(verifyReleaseSigning)
}

android {
    namespace = "com.jmdownloader.jmdownloader_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.jmdownloader.app"
        minSdk = 24
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseSigningProblem == null) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
}
