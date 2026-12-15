# android-libtdjson

[![Releases](https://github.com/up9cloud/android-libtdjson/actions/workflows/main.yml/badge.svg)](https://github.com/up9cloud/android-libtdjson/actions/workflows/main.yml)

Prebuilt [libtdjson](https://github.com/tdlib/td) for Android

> Version

- Git tag is same as the version of tdlib

> Releases

- libs.tar.gz: .so files without jni
- jniLibs.tar.gz: .so files with jni

> Packages

- maven

> Supported architectures

| Platform         | Architecture |     |
| ---------------- | ------------ | --- |
| Android          | armeabi-v7a  | ✅   |
|                  | arm64-v8a    | ✅   |
| Android emulator | x86          | ✅   |
|                  | x86_64       | ✅   |

> 本仓库的 `build.sh` 目前固定只构建 `arm64-v8a`，CI 产物也只包含这一种架构；需要其它 ABI 时修改 `ABIs`。

## Installation

> Method 1: Download jniLibs

- Download `jniLibs.tar.gz` (from `Releases`) and extract it to your ./app/`src/main/jniLibs/`
- Download `./app/src/main/java/io/github/up9cloud/td/JsonClient.java` and put to your code base.

> Method 2: Github Maven

- Add those to your `build.gradle` file

  ```gradle
  repositories {
    google()
    ...
    maven {
      name = "GitHubPackages"
      url = uri("https://maven.pkg.github.com/up9cloud/android-libtdjson")
      credentials {
        username = System.getenv("GITHUB_ACTOR")
        password = System.getenv("GITHUB_TOKEN")
      }
    }
  }
  dependencies {
    // Modify the version, see release
    implementation 'io.github.up9cloud:td:<version>'
  }
  ```

- Setup ENVs

  ```bash
  export GITHUB_ACTOR=<your github account>
  export GITHUB_TOKEN=<your github personal access token>
  ```

Other refs:

- GitHub Docs - [Gradle registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-gradle-registry#installing-a-package)
- [enefce/AndroidLibraryForGitHubPackagesDemo](https://github.com/enefce/AndroidLibraryForGitHubPackagesDemo)

## Dev memo

- Bump the version of tdlib

  ```powershell
  # 一条命令：解析版本提交 → 校验版本 → 改 prepare.sh 与 app/build.gradle → 提交 → 打 tag → 推送触发 CI
  .\bump-td.ps1 v1.8.73
  # 只看会改什么，不写文件
  .\bump-td.ps1 1.8.73 -DryRun
  # 只提交打标签，不推送
  .\bump-td.ps1 1.8.73 -NoPush
  ```

  - 脚本优先用官方 tag（`tags/vX.Y.Z`）；没有 tag 时自动找 master 上 `Update version to X.Y.Z.` 那条提交的 hash，并回读该提交的 `CMakeLists.txt` 校验版本号。
  - 要改的就是两处：`prepare.sh` 的 `git checkout` 和 `app/build.gradle` 的 `getVersionName`，其余配置（C++17、16 KB 对齐、arm64、Actions 权限）与版本无关，不用动。
- Build on local, see `.github/workflows/main.yml` also

  ```bash
  # cleanup generated .so files for strip testing
  rm -fr \
    ./build/jni/**/*.so \
    ./build/jni/**/td/*.so \
    ./build/td/**/*.so \
    ./jniLibs \
    ./libs

  docker run --rm -v $(pwd):/app sstc/android-ndk ./build.sh
  ```

- update gradle

  ```bash
  docker run --rm -v $(pwd):/app sstc/android-ndk ./gradlew wrapper --gradle-version latest
  ```

- manually publish maven to github

  ```bash
  # The GITHUB_TOKEN must have `write:packages` permission
  docker run --rm -v $(pwd):/app -e GITHUB_TOKEN=${GITHUB_TOKEN} sstc/android-ndk ./gradlew assembleRelease publish
  ```

- `.travis.yml`: Travis CI has build time limitation (1 hour), and building this lib needs much more than it, so can't build on it.

## License

MIT

- TDLib license, see [td](https://github.com/tdlib/td)
