# 签名轮换证明（留档）

## 现行签名（2026-12-28 实测）
- 包：MC音乐工坊-27.8.36.apk（versionCode 100）
- APK SHA-256：b7f545d73f6f325baa308faadedbcc0b56467ef45352ca3633f0bfb7f7c50e0e
- 签名方案：v2（v1/v3/v3.1/v4 无）
- 证书 DN：C=US, O=Android, CN=Android Debug
- 证书 SHA-256：f31b725be00196ec020061103dc1f3d756cd0f2be4f430806a2d0061e765b54d
- 验包工具：simrig apk-inspect.py（signer.verified=true）
- 现状：CI 未注入 ANDROID_KEYSTORE_B64 时为 debug 签名；
  注入新钥后 release/debug 同新钥，与 debug 签名断覆盖升级。

## 轮换时必须留的证明
1. 旧证书 SHA-256、新证书 SHA-256、轮换日期、首个新签版本号。
2. 若走 v3 签名轮换：保留 apksigner rotate 生成的
   lineage 文件（旧钥签新证的证明链），与 keystore 同级保管，
   不进仓库；后续每次轮换在同一 lineage 上续签。
3. 轮换后首包用 apksigner verify --print-certs 与
   simrig apk-inspect.py 双验，把输出摘录追加到本文件。
4. 断覆盖时在发布说明明示：先导出同步包再卸载安装。

## 追加记录
（轮换发生时在此追加，不改上方历史。）
