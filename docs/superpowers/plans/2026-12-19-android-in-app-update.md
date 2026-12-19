# TrafArch Android 应用内更新 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal**　每次获得用户同意的正式冷启动检查 CNB，设置页可刷新，下载一个可信 APK 并由系统确认覆盖。

**Architecture**　Dart 处理版本比较、受限重定向、流式下载和共享弹窗。Android 负责设备信息、APK 身份、安装会话和回执。读卡与存档拥有更高优先级。

**Tech Stack**　Flutter、dart:io、crypto、Kotlin、PackageInstaller。沿用已有依赖。

**Spec**　[CNB 清单契约](../../CNB.md#应用更新清单-latestjson)、[Gallery 设计](../../../design.md)、[原生契约](../../NATIVE_SESSION_CONTRACT.md) 与已确认的 2338 更新方案。

## Global Constraints

- 兼容 Android 26 到目标 37，包名 com.kajolno.TrafArch，原签名，版本码严格递增。
- 每次仅取一个最多 256 KiB 的清单，确认后才下载一个不超过 256 MiB 的 APK。
- 不打断读卡，不自动上传数据，不放宽参考库下载限制，不改数据库，不生成 APK。

## Review Focus

- 首帧与手动刷新同时完成，只展示一次。
- 新版发布或跳转换域时不能混用不同标签、摘要及文件。
- 进度窗口收起和取消具有不同的文件生命周期。
- 授权返回后可能新增未保存读卡结果，提交前再检查。
- 系统接手后进程退出，重启不能重复提交或误报成功。

### Task 1: 清单与传输

- [x] 在 `test/cnb_update_test.dart` 先测试真实四包映射、顺序匹配、恶意 URI、受控重定向、取消和长度/摘要不符。
- [x] 运行 `flutter test test/cnb_update_test.dart`，确认未实现时失败。
- [x] 在 `lib/features/updates/cnb_release.dart` 定义 CnbRelease、ApkTarget，`update_service.dart` 保留旧 v1 入口，`cnb_transport.dart` 负责受控 GET 和下载到私有临时文件。验收以上测试通过。

### Task 2: 原生安装

- [x] 在 `android/app/src/test/kotlin/com/kajolno/TrafArch/updates/UpdatePolicyTest.kt` 先验证包身份、版本、原生库、摘要及丢失确认界面等状态分支。
- [x] 运行 `:app:testDebugUnitTest`，确认测试基线，再实现同包名的 updates 通道、核验、授权、安装与接收器。在 MainActivity 注册，Manifest 声明权限和内部接收器。
- [x] 仅运行 JVM 单测及 Kotlin 类型检查，确认错误输入不会提交会话。

### Task 3: 应用级状态及交互

- [x] 在 `test/app_update_flow_test.dart`、`test/gallery_live_read_test.dart` 先验证自动手动去重、设置位置、成功提示、进度、安装授权及竞态。运行并确认新用例失败。
- [x] 通过 `lib/platform/updates/android_update_platform.dart` 实现平台接口，`lib/features/updates/update_controller.dart` 持有下载及安装状态，`AppDependencies` 控制生命周期。
- [x] 接入 `update_prompt.dart` 与 Gallery 设置、首帧、弹窗及读卡保护。验证设置首行、同一弹窗状态切换、拒绝权限与重试。

### Task 4: 整体验收

- [x] 与实现同步更新架构、原生接口、设计、发版说明和中文变更记录。
- [x] 运行更新相关测试、全量 Flutter 测试、静态检查、Android JVM 测试，检查文件范围、构建号和数据库摘要。只保留项目指定的两项跳过。
- [x] 分别说明已验证内容及待后续原签名设备验证的系统安装链路。

## 验收记录

2026-12-19 已完成应用与文档改动。静态检查通过。按原有两个已知跳过项运行 Flutter 测试，单独运行曾在整套中停住的厦门 BRT 档案用例，共 3,701 项通过。Android JVM 57 项通过，Release Kotlin 编译与合并清单核对通过。CNB 构建 2340 的四个发布包已逐一核对长度、SHA-256、原生库和签名。

本次未构建 APK，未执行设备上的系统授权和实际覆盖安装。真机步骤见[发布前验收](../../ANDROID_UPDATES.md#发布前验收)。
