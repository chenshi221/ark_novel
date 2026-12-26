import 'dart:ffi' show Abi;

import 'app_release.dart';

/// 与正式发布的三种二进制架构一一对应；其他架构只提供版本页。
AppPackage? get appUpdateTarget => switch (Abi.current()) {
  Abi.androidArm64 => AppPackage.android,
  Abi.macosArm64 => AppPackage.macos,
  Abi.windowsX64 => AppPackage.windows,
  _ => null,
};
