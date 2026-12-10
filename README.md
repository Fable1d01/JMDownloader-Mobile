# JMDownloader Mobile

JMDownloader 的 Android 版。应用通过 Dart 客户端直接访问 JM 服务，支持搜索、收藏、下载和本地阅读。

## 构建

使用 Flutter 3.41.8（Dart 3.11.5）、JDK 17 和 Android SDK。可用 `flutter doctor -v` 检查 Android 工具链。最低支持 Android 7.0（API 24）。

在仓库根目录执行：

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

APK 位于 `build/app/outputs/flutter-apk/app-release.apk`。当前 release 构建使用本机的 Android debug 签名，供本地验证。包名为 `com.jmdownloader.app`。覆盖安装时，APK 的签名证书需与设备上的版本一致。

第三方许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
