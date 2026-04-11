import com.android.build.gradle.LibraryExtension

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

// flutter_windowmanager 0.2.0 未声明 namespace，在 AGP 8+ 下会配置失败；与插件 AndroidManifest 的 package 对齐。
subprojects {
    val sub = this
    sub.plugins.withId("com.android.library") {
        if (sub.name == "flutter_windowmanager") {
            sub.extensions.configure<LibraryExtension>("android") {
                namespace = "io.adaptant.labs.flutter_windowmanager"
            }
        }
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
