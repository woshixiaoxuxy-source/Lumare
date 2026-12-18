# 参与贡献 · Contributing

请说明 macOS、芯片、Xcode 版本、复现步骤和预期结果。用合成样片复现，避免上传私人录屏、窗口标题、证书或密钥。

Include macOS, chip and Xcode versions, reproduction steps and expected behavior. Use synthetic media. Keep private recordings, window titles, certificates and credentials out of reports and commits.

提交前在 macOS 上运行以下检查。Run these checks on macOS before submitting changes.

```sh
cargo fmt --all -- --check
./scripts/build.sh --test-core
./scripts/build.sh
```

如修改剪辑或导出逻辑，请安装 FFmpeg 并运行相关测试。For editing or export changes, install FFmpeg and run the relevant tests.

```sh
bash tests/edit.sh
bash tests/export.sh
```
