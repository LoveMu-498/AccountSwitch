<p align="center">
  <img src="./assets/readme/accountswitch-icon.png" width="104" height="104" alt="AccountSwitch 应用图标">
</p>

<h1 align="center">AccountSwitch</h1>

<p align="center">在一处管理多个 Apple 账户，需要时切换 Mac App Store 登录。</p>

<p align="center">
  <a href="https://github.com/LoveMu-498/AccountSwitch/releases/download/v0.6/AccountSwitch-0.6-macos-arm64.zip"><strong>下载 Apple 芯片版</strong></a>
  &nbsp;&nbsp;
  <a href="https://github.com/LoveMu-498/AccountSwitch/releases/tag/v0.6">v0.6 发布说明与校验值</a>
</p>

<!-- capture-readme-demo -->
## 账号档案演示

[![演示视频封面](docs/media/accountswitch-demo-preview.png)](https://github.com/user-attachments/assets/6c5292b9-c1bb-41af-afc5-68bf0df1c8e3)

[观看演示](https://github.com/user-attachments/assets/6c5292b9-c1bb-41af-afc5-68bf0df1c8e3) · 用虚构账号展示按地区整理、移除和恢复档案。采用原生账号列表与隔离档案存储；不读取钥匙串，不演示真实 App Store 登录。

## 什么时候用

比如，你平时用自己的账户更新应用，偶尔需要登录另一个地区的账户下载应用。给两个账号分别设置别名、头像和地区标签，下次就能从窗口或菜单栏选中所需账号。

**地区标签用于区分档案。** App Store 显示哪个地区的内容，由当前登录的 Apple 账户决定。

## 安装

下载包适用于 **Apple 芯片 Mac**，需要 **macOS 14 或更新版本**。解压后将 `AccountSwitch.app` 拖到「应用程序」。

安装包使用 ad-hoc 签名，未经 Apple 公证。如果 macOS 阻止打开，可[从源码构建](#从源码构建)。

## 切换账号

1. **添加账号。** 在 AccountSwitch 点「添加账号」，填入别名和登录邮箱或手机号。可以同时设置地区标签和头像。
2. **选择登录方式。** 手动登录时，从账号菜单选「复制账号」，再点「打开 App Store」。需要自动填写时，点「管理密码」，将该账号的密码保存到本机钥匙串，再按提示授权辅助功能。
3. **发起切换。** 使用自动填写时，点目标账号的「切换」。默认会验证 Mac 用户身份，退出当前 App Store 账号前会提示确认。遇到双重认证或无法识别的登录界面，请在 App Store 继续。

常用时，可以在「设置」开启「在菜单栏显示 AccountSwitch」。

## 隐私与权限

- **本机档案和钥匙串。** 档案及头像保存在本机。只有主动保存密码时，应用才将它写入本机登录钥匙串。
- **剪贴板和辅助功能。** 点「复制账号」会把登录邮箱或手机号复制到系统剪贴板。自动填写需要辅助功能权限。发起切换后，应用只向识别到的 App Store 登录表单填写凭据。
- **网络。** 地区选择器从 Apple 的公开支持页面刷新清单，离线时使用内置清单。应用无需 API 密钥。

## 从源码构建

安装包含 Swift 6 的 Xcode 或命令行工具，在仓库根目录运行：

```sh
swift test
./script/build_and_run.sh
```

脚本构建并打开 `dist/AccountSwitch.app`。也可用 `./script/build_and_run.sh --package` 生成当前 Mac 架构的 Release 构建，输出到 `dist/release/AccountSwitch.app`。

## 许可与致谢

AccountSwitch 使用 [Apache License 2.0](LICENSE)。更多来源见 [NOTICE](NOTICE)。

账号列表与切换流程的设计参考了 Licardo 和 Bigwig Club 贡献者的 [Account-Switcher v1.2.0](https://github.com/Bigwig-Club/Account-Switcher/tree/v1.2.0)。原项目用于快速切换多个 Mac App Store 账号，减少手动退出与重新登录的步骤，账号数据保存在本机。该版本的许可为 [Apache License 2.0](https://github.com/Bigwig-Club/Account-Switcher/blob/v1.2.0/LICENSE)。

App Store 地区清单参考 [Apple 的媒体服务可用性页面](https://support.apple.com/en-us/118205)。
