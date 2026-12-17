# sing-box 新界面版 · 自签说明

这是官方开源客户端 [SagerNet/sing-box-for-apple](https://github.com/SagerNet/sing-box-for-apple)
（GPL-3.0）的修改版：iOS 首页换成简洁中文界面（一屏大开关 + 节点卡片），
其余功能（日志/工具/设置/导入配置）保持原样。用 GitHub Actions 云编译出**未签名 IPA**，
你用自己的付费开发者账号或买的证书签名后装到手机。

> ⚠️ 重要：这套东西**没有在真机验证过**，首次云编译也可能报错。
> 编译失败就把 Actions 的红色日志发回来修；签名/安装出问题先看下面「常见失败」。

## 一、把仓库传到你自己的 GitHub

1. 在 GitHub 新建一个仓库（**公开仓库** Actions 的 Mac 机器免费；私有仓库 Mac 分钟数
   按 10 倍扣免费额度，大概率不够用）。
   本项目是 GPL-3.0，公开分发时必须保留 LICENSE 和开源声明，不要删。
2. 把本目录全部文件传上去（网页拖拽上传或 git push 都行）。
   注意 `.github/workflows/build-ipa.yml` 这个隐藏目录也要传，网页上传容易漏，
   建议用 git 命令行或 GitHub Desktop。

## 二、云编译未签名 IPA

1. 打开你仓库的 **Actions** 页，左侧选 **Build unsigned IPA**，
   点 **Run workflow**。
2. 填 `bundle_id_prefix`（Bundle ID 前缀），**必须和你的证书/描述文件匹配**：
   - 主 App 的 Bundle ID = 前缀本身，例如 `com.example.singbox`
   - VPN 扩展 = `com.example.singbox.extension`
   - 小组件/分享等扩展 = 前缀 + `.widget` / `.share` / `.action` / `.intents` / `.fileprovider`
   - App Group = `group.com.example.singbox`
   如果你的证书是通配符（如 `com.example.*`）或买证书时绑定的前缀，
   就填那个前缀；填错的话签名那一步会报 Bundle ID 不匹配。
3. 等编译跑完（编核心库 + 编 App，大约十几到几十分钟），
   在运行页底部 **Artifacts** 下载 `sing-box-unsigned-ipa`，
   里面是 `sing-box-unsigned.ipa` 和 `entitlements/` 文件夹。

## 三、用你的证书签名

用你平时签名的工具（电脑端或手机端都行）签这个 IPA，关键就一条：

**必须保留 entitlements（权限），尤其是这两项，丢了 VPN 就起不来：**

- 主 App 和 VPN 扩展都要有
  `com.apple.developer.networking.networkextension = [packet-tunnel-provider]`
- 主 App 和所有扩展的
  `com.apple.security.application-groups = [group.<你的前缀>]`
  必须**完全一致**（主 App 与扩展靠它共享配置，改一个不改另一个就会连不上/读不到配置）

注意：

- 如果签名工具提供「保留原权限 / Keep entitlements」之类选项，**打开它**；
  不要让工具用一份空白权限重签。
- 如果工具要求手动提供 entitlements 文件，用 artifact 里 `entitlements/` 下对应的：
  `main-app` 给主 App，`vpn-extension` 给 Extension.appex，其余按名字对扩展。
- VPN 扩展（Extension.appex）还带 `multicast`、`wifi-info`、定位等权限，
  付费开发者账号一般都能开；如果你的证书开不了其中某项，
  可以在 entitlements 文件里删掉那一项再签，核心连接功能不受影响。
- 本版已去掉 iCloud 权限（买的证书常没有），所以 iCloud 同步配置用不了，
  本地导入/订阅不受影响。
- 免费 Apple ID 签不了这个 App：没有 Network Extension 权限，
  装得上但点连接没反应。必须用付费开发者账号或带该权限的证书。

## 四、装到手机后

1. 安装签名好的 IPA，首次打开首页会提示「还没安装 VPN 配置」，
   点按钮安装，系统弹窗时允许添加 VPN 配置。
2. 去底部「设置」导入你现有的 sing-box 配置或订阅
   （和官方 App 一样的导入方式，配置文件格式不变）。
3. 回到「连接」页，点大开关连接；连接后点当前节点那一行展开列表，
   点哪个换哪个、选完自动收起，「全部测速」在展开区里。
   模式切换（规则/全局/直连）只有你的配置里带 clash 模式时才会显示，
   没显示说明配置里没开，不是故障。

## 五、常见失败排查

| 现象 | 多半是 | 怎么办 |
| --- | --- | --- |
| Actions 编译红在 libbox 步骤 | Go 版本或核心提交对不上 | 把日志发回来，不要自己改核心版本（客户端用了新版 libbox 接口，旧核心编不过） |
| Actions 编译红在 xcodebuild，报 Swift/Xcode 版本 | macos-latest 的 Xcode 与工程要求不一致 | 把 workflow 里 `runs-on: macos-latest` 改成 `xcode-27` 再跑（上游官方 CI 用的就是这个标签） |
| 签名报 entitlements 不匹配 / 权限超出描述文件 | 证书没开 Network Extension 或 App Group，或前缀与证书不一致 | 确认填的 `bundle_id_prefix` 与证书绑定的一致；付费账号在开发者后台给 App ID 勾上 Network Extensions（Packet Tunnel）和 App Groups 后重新生成描述文件 |
| 装上了，点开关没反应/立刻断开 | 签名时 entitlements 被工具丢掉了，或主 App 与扩展 App Group 不一致 | 换「保留权限」方式重签；核对主 App 与 Extension.appex 的 application-groups 完全相同 |
| 连接成功但首页没有节点 | 配置里没有 selector/urltest 分组，或还没导入配置 | 检查配置的 outbounds 分组；先确认「设置」里配置已导入并选中 |
| 首页显示「还没有配置文件」 | 没导入或没选中配置 | 去「设置」导入并选中配置再回来 |
| 证书过期后 App 打不开 | 买的证书有效期到了 | 用新证书按上面步骤重签重装，配置数据可能需要重新导入 |

## 六、改了什么（相对官方源码）

- 新增 `ApplicationLibrary/Views/Dashboard/SimpleHomeView.swift`：简洁中文首页。
- `ApplicationLibrary/Views/NavigationPage.swift`：iOS 的 dashboard tab 换成新首页，
  tab 名改「连接」；macOS/tvOS 不受影响，原仪表盘代码保留（远程控制模式仍走原仪表盘）。
- `SFI/SFI.entitlements`、`IntentsExtension/IntentsExtension.entitlements`：去掉 iCloud 权限。
- 新增 `.github/workflows/build-ipa.yml`：云编译未签名 IPA。
- VPN 核心逻辑、配置格式、导入方式全部未动。

## 七、许可

本仓库基于 SagerNet/sing-box-for-apple，按 GPL-3.0 发布（见 LICENSE）。
分发修改版（包括公开仓库和 IPA）时须保留版权与许可声明，并提供对应源码。
