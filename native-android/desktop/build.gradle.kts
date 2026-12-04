plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.jetbrains.compose)
    alias(libs.plugins.kotlin.serialization)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(project(":core"))
    implementation(compose.desktop.currentOs)
    implementation(compose.material3)
    implementation(compose.materialIconsExtended)
    implementation(libs.kotlinx.coroutines.core)
    implementation(libs.kotlinx.coroutines.swing)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.sqlite.jdbc)
    implementation(libs.jna)
    implementation(libs.jna.platform)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}

compose.desktop {
    application {
        mainClass = "com.openfilmly.desktop.MainKt"

        nativeDistributions {
            targetFormats(
                org.jetbrains.compose.desktop.application.dsl.TargetFormat.Msi,
                org.jetbrains.compose.desktop.application.dsl.TargetFormat.Exe
            )
            packageName = "Open Filmly"
            packageVersion = "1.1.0"
            description = "Open Filmly Desktop Media Player and Personal Media OS"
            vendor = "Open Filmly"
            licenseFile.set(project.file("packaging/THIRD-PARTY-LICENSES.txt"))
            appResourcesRootDir.set(
                layout.buildDirectory.dir("app-resources").map { dir ->
                    dir.asFile.mkdirs()
                    dir
                }
            )
            modules("java.sql", "java.naming", "jdk.crypto.ec")

            windows {
                menuGroup = "Open Filmly"
                upgradeUuid = "8d8b7b41-4e7a-4b4e-8f59-6b26f1234567"
                perUserInstall = true
            }
        }
    }
}
