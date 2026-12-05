allprojects {
    repositories {
        maven {
            name = "LocalFfmpegKitNext"
            url = uri(rootProject.file("../.build/vendor/ffmpeg-kit-next/flutter/flutter/android/libs-maven"))
            content {
                includeModule("com.arthenica", "ffmpeg-kit-next")
            }
        }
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
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
