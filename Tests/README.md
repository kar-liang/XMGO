# 对拍样本（crypto-vectors.json）

由**原版 Dart 代码真跑**生成，不是转译推算：

- 工具链：Dart SDK 3.14.3（`tools/dart-sdk/`，仅本地工具目录，未装系统目录）
- 运行体：`tools/crypto-harness/` —— 其中 `lib/api/xmly_crypto.dart` 与
  `lib/models/xmly_models.dart` 是 upstream @ 3a28338 的**逐字节原样拷贝**
  （md5 分别为 f91bd7cd8a443c560ce1500e8a447599 / 072a8da6c910ea6caa7ff0de5f207172）；
  只有 `lib/services/app_log.dart` 换成了 stub，因为原文件依赖 Flutter 插件
  （path_provider）无法在纯 Dart VM 下运行，而被测两个文件对 AppLog 的引用
  经 grep 确认只有 `AppLog.instance.trace(...)` 一处成员，stub 只实现它。
- 依赖版本与 upstream pubspec 对齐：crypto ^3.0.6、encrypt ^5.0.3。

## 内容

| 段 | 组数 | 说明 |
|---|---|---|
| aesEcbEncryptDecrypt | 4 | playKey × 3（baseInfo 参数、中文+数字、长载荷触发 76 字符换行）、durationKey × 1；每组在 harness 内已用原码 decrypt 回验 round-trip |
| paidMediaUrl | 3 | fileId/ep 由 harness 按源码常量（_paidFileKey/_paidEpKey，Dart 私有故在造数代码里复述）构造：m4a 子路径、mp3 扁平、http 域名各一；expectedUrl 为原码输出 |
| freshTicket | 2 | 含随机数与当前时间，无金标准字节；harness 用原码生成后**独立验结构**（解码 → 重算 sha256(payload+TAC+ticketMaterial+suffix)、校验 md5(uid\|deviceId) 身份块与 suffix 原文），两组均全过，结论字段在 JSON 内 |
| md5 | 3 | 空串 / "abc" / 中文串 |

## 重跑

```bash
cd tools/crypto-harness
../dart-sdk/bin/dart pub get
../dart-sdk/bin/dart run bin/gen_vectors.dart   # 重写本目录 crypto-vectors.json
```

注：freshTicket 段每次重跑数值都会变（随机+时间），其余段应逐字节不变。
下一批接入模型/网络层时，把这些样本落成 XCTest 在 CI 里对 Swift 实现逐组对拍。
