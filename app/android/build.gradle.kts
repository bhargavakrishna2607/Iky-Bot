allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
    plugins.withId("com.android.library") {
        val libComponents = extensions.findByType(
            com.android.build.api.variant.LibraryAndroidComponentsExtension::class.java
        )
        libComponents?.finalizeDsl { libExt ->
            val appExt = rootProject.project(":app").extensions.findByType(
                com.android.build.api.dsl.ApplicationExtension::class.java
            )
            val appCompileSdk = appExt?.compileSdk
            if (appCompileSdk != null && (libExt.compileSdk == null || libExt.compileSdk!! < appCompileSdk)) {
                libExt.compileSdk = appCompileSdk
            }
        }
    }
    tasks.matching { it.name.contains("lintVital", ignoreCase = true) }.configureEach {
        enabled = false
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
