<p align="center">
  <img src="./assets/readme/accountswitch-icon.png" width="104" height="104" alt="AccountSwitch 应用图标">
</p>

<h1 align="center">AccountSwitch</h1>

<p align="center">在一处管理多个 Apple 账户，需要时切换 Mac App Store 登录。</p>

<p align="center">
  <a href="https://github.com/LoveMu-498/AccountSwitch/releases/download/v0.7/AccountSwitch-0.7-macos-arm64.zip"><strong>下载 Apple 芯片版</strong></a>
  &nbsp;&nbsp;
  <a href="https://github.com/LoveMu-498/AccountSwitch/releases/tag/v0.7">v0.7 发布说明与校验值</a>
</p>

## 什么时候用

平时用个人账号更新应用，偶尔需要换到工作账号或另一个地区的账号下载应用？可以为每个账号设置别名、头像和地区标签，在主窗口搜索账号，也可以从菜单栏切换。

**地区标签用于区分档案。** App Store 显示哪个地区的内容，由当前登录的 Apple 账户决定。

## 安装

下载包适用于 **Apple 芯片 Mac**，需要 **macOS 14 或更新版本**。解压后将 `AccountSwitch.app` 拖到「应用程序」。

安装包使用 ad-hoc 签名，未经 Apple 公证。如果 macOS 阻止打开，可[从源码构建](#从源码构建)。

## 切换账号

点「添加账号」，填写别名和登录邮箱或手机号。需要从菜单栏操作时，在「设置」中开启「在菜单栏显示 AccountSwitch」。

- **手动登录**　点「复制账号」，再点「打开 App Store」自行登录。无需保存密码。
- **自动填写**　点「设置密码」，把密码存入本机钥匙串。点「切换」后按提示使用 Touch ID 验证身份，并允许 AccountSwitch 控制 App Store。读取、保存和删除密码都需要 Touch ID。

如果已登录目标账号，应用会直接提示。如果需要换号，请先核对当前账号并确认退出。双重认证在 App Store 中完成。切换过程中可按 ⌘. 请求停止，已发出的登录请求仍由 App Store 处理。

## Surge 备用策略（可选）

通常可留空。使用 Surge 的用户可在编辑账号时填入已有策略名称。请将 Surge 安装到「应用程序」，启动并选择规则模式，确保随附的 `surge-cli` 支持网络探测和临时规则。

当原线路无法连接、备用策略可用时，应用会尝试为 `gsa.apple.com:443` 添加临时规则。规则生效期间，其他应用访问该地址也可能使用这条线路。切换结束或停止后，应用会撤回自己添加的规则。

- 备用策略不可用时，应用沿用原网络，并在切换结果中提示原因。可核对策略名称或清空该字段。
- 如果提示规则撤回未确认，请启动 Surge，检查临时规则并重新打开 AccountSwitch。应用会根据本机记录重试清理。即使已清空备用策略，也会处理先前未撤回的规则。

## 隐私与权限

- **本机档案和钥匙串。** 档案及头像保存在本机。移到「最近移除」后仍可恢复账号及密码。只有主动保存密码时，应用才将它写入本机登录钥匙串。
- **剪贴板和辅助功能。** 点「复制账号」会把登录邮箱或手机号复制到系统剪贴板。自动填写需要辅助功能权限。发起切换后，应用只向识别到的 App Store 登录表单填写凭据。
- **网络。** 地区选择器从 Apple 的公开支持页面刷新清单，离线时使用内置清单。应用无需 API 密钥。

## 从源码构建

安装支持 Icon Composer 的完整 Xcode（Swift 6），确认可使用 `xcrun actool`，在仓库根目录运行：

```sh
swift test
./script/build_and_run.sh
```

脚本构建并打开 `dist/AccountSwitch.app`。也可用 `./script/build_and_run.sh --package` 生成当前 Mac 架构的 Release 构建，输出到 `dist/release/AccountSwitch.app`。

## 许可与致谢

AccountSwitch 使用 [Apache License 2.0](LICENSE)。更多来源见 [NOTICE](NOTICE)。

账号列表与切换流程的设计参考了 Licardo 和 Bigwig Club 贡献者的 [Account-Switcher v1.2.0](https://github.com/Bigwig-Club/Account-Switcher/tree/v1.2.0)。原项目用于快速切换多个 Mac App Store 账号，减少手动退出与重新登录的步骤，账号数据保存在本机。该版本的许可为 [Apache License 2.0](https://github.com/Bigwig-Club/Account-Switcher/blob/v1.2.0/LICENSE)。

App Store 地区清单参考 [Apple 的媒体服务可用性页面](https://support.apple.com/en-us/118205)。
