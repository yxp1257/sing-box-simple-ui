# sing-box Lite · 自签说明

这是官方开源客户端 [SagerNet/sing-box-for-apple](https://github.com/SagerNet/sing-box-for-apple)
（GPL-3.0）的修改版：iOS 首页重新设计（紧凑单色连接控制 + 实时流量图），
日志/工具/设置保持原版。用 GitHub Actions 云编译出**未签名 IPA**，
用自己的付费开发者账号或买的证书签名后装到手机。

## 云编译未签名 IPA

Actions 页选 **Build unsigned IPA** → **Run workflow**，填两个参数，
必须和签名证书/描述文件匹配：

- `bundle_id_prefix`：主 App 的 Bundle ID 本身（扩展为它加后缀）
- `app_group_id`：描述文件允许的 App Group

编译约十几分钟，产物在运行页底部 **Artifacts**：`sing-box-unsigned.ipa`
加 `entitlements/` 文件夹。

## 签名注意

- 保留 entitlements，尤其主 App 与 VPN 扩展的
  `packet-tunnel-provider` 权限和一致的 App Group，丢了 VPN 起不来。
- 本版已去掉 iCloud 与 multicast 权限（买的证书常没有），
  iCloud 同步不可用，本地导入/订阅不受影响。
- 免费 Apple ID 没有 Network Extension 权限，签了也连不上。
- 核心打包在 IPA 里，不能 App 内更新；更新靠改核心版本重新云编译覆盖安装。

## 许可

基于 SagerNet/sing-box-for-apple，按 GPL-3.0 发布（见 LICENSE），
分发修改版须保留版权与许可声明并提供对应源码。
