# android-libtdjson

[![Releases](https://github.com/muort521/android-libtdjson/actions/workflows/main.yml/badge.svg)](https://github.com/muort521/android-libtdjson/actions/workflows/main.yml)

Prebuilt [libtdjson](https://github.com/tdlib/td) for Android

> Version

- Git tag is same as the version of tdlib

> Releases

- libs.tar.gz: .so files without jni
- jniLibs.tar.gz: .so files with jni

> Packages

- 不发布 Maven 包，只用 Release 里的 tar 包（AAR 对本地打包 jniLibs 的用法没有价值，且 GitHub Packages 拉取必须带 token）

> Supported architectures

| Platform         | Architecture |     |
| ---------------- | ------------ | --- |
| Android          | armeabi-v7a  | ✅   |
|                  | arm64-v8a    | ✅   |
| Android emulator | x86          | ✅   |
|                  | x86_64       | ✅   |

> 四种 ABI 全部构建，CI 一个架构约 25–30 分钟，四次约 2 小时。

## Installation

> Method 1: Download jniLibs

- Download `jniLibs.tar.gz` (from `Releases`) and extract it to your ./app/`src/main/jniLibs/`
- Download `./app/src/main/java/io/github/up9cloud/td/JsonClient.java` and put to your code base.

> Method 2: Github Maven（本仓库不再发布）

- 上游 `up9cloud/android-libtdjson` 的做法，本仓库已停用 Maven 发布，只提供 Method 1。
- 仍想用 gradle 依赖时，可以自己 `./gradlew assembleRelease publish` 发到自己的 Packages（仓库地址跟随 `GITHUB_REPOSITORY`）。

## Dev memo

- 发新版本（手动触发 Actions，不在本地编译）

  1. Actions → `build` → Run workflow，`tag` 填 `v1.8.73`
  2. `prepare` job 自动：解析 TDLib 对应提交（优先官方 tag，没有则找 master 上 `Update version to X.Y.Z.` 的提交）→ 校验 `CMakeLists.txt` 版本 → 改 `prepare.sh` 的 `git checkout` 与 `app/build.gradle` 的 `getVersionName` → 提交 main → 打同名标签
  3. `build` job 用该提交编译四种 ABI，产物挂到同名 Release

  - 标签已存在时会用当前代码重建，并把标签强制指到新的提交（构建失败后重跑同一个标签即可，能带上后续流水线改动）。
  - 版本号/提交改了别处不用动：C++17、16 KB 对齐、Actions 权限都与版本无关。
  - 本地验证脚本逻辑（需要 bash/jq，只改文件不提交）：`DRY_RUN=1 INPUT_TAG=v1.8.73 ./scripts/bump-td.sh`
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

- `.travis.yml`: Travis CI has build time limitation (1 hour), and building this lib needs much more than it, so can't build on it.

## License

MIT

- TDLib license, see [td](https://github.com/tdlib/td)
