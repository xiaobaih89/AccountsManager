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

// 部分插件（如 file_picker 8.3.7）把 compileSdk 硬编码成 34，但传递依赖
// flutter_plugin_android_lifecycle 要求所有依赖方以 36 编译。这里把所有库
// 子工程的 compileSdk 统一提到 36（不改 targetSdk / minSdk，运行时行为不变）。
//
// 必须放在下面的 evaluationDependsOn 之前注册：那一步会提前触发子工程求值，
// 之后再调 afterEvaluate 会抛 "project is already evaluated"。
subprojects {
    afterEvaluate {
        extensions.findByType(com.android.build.gradle.BaseExtension::class.java)?.apply {
            compileSdkVersion(36)
        }
    }
}

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}

// screen_protector 1.5.3 的 android/build.gradle 只在 AGP < 9 时自己 apply
// kotlin-android，AGP 9 上它假定使用 AGP 内置 Kotlin。但本项目保留了
// android.builtInKotlin=false（Flutter 迁移器写入，其余插件都显式 apply KGP），
// 结果它的 Kotlin 源码无人编译，app 的 GeneratedPluginRegistrant 找不到
// com.prongbang.screen_protector.ScreenProtectorPlugin。这里补上 Kotlin 插件。
subprojects {
    if (name == "screen_protector") {
        pluginManager.apply("org.jetbrains.kotlin.android")
    }
}

// 所有子工程统一 Kotlin JVM target 为 17，与 AGP 的 compileOptions 保持一致。
// 不设的话，Kotlin 会跟随当前 JDK（本机 25），与 Java 的 17 冲突并直接报错。
subprojects {
    plugins.withId("org.jetbrains.kotlin.android") {
        extensions.configure<org.jetbrains.kotlin.gradle.dsl.KotlinAndroidProjectExtension> {
            compilerOptions {
                jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
            }
        }
    }
}

subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
