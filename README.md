# AutoSign

AutoSign 是一个原生 macOS 图形工具，用自己的 Apple 开发者身份，为本地或应用源中的 `.ipa` 重新签名并安装到自己的 iPhone 或 iPad。支持跨源批量安装、按设备和应用自动续签，以及通过 [AutoSign Store](https://github.com/tignioj/auto-sign-store) 手机客户端安装、更新和刷新签名。

当前源码版本为 **1.14.0（build 30）**。安装和续签由 Mac 完成，手机端无需输入 Apple ID 或保存签名证书。支持简体中文 / English 即时切换，界面及后台续签提示跟随所选语言。已完成的真机验证及其范围见[描述文件续签真机验证](docs/profile-refresh-verification.md)。

## 使用前准备

1. 安装支持 Swift 6 的完整 Xcode，完成首次启动所需的组件安装以提供设备工具。使用独立账号时在 AutoSign“签名设置”登录；采用兼容模式时在 **Xcode → Settings → Apple Accounts** 登录 Apple ID。
   首次打开 AutoSign 时，在前台允许本地网络访问并等待“检查通过”；拒绝后可在 **系统设置 → 隐私与安全性 → 本地网络** 中允许 AutoSign，再点击“检查本地网络权限”。此项用于无线安装、手机 Store 连接与后台续签，macOS 14 无此权限要求。
2. 用 USB 连接所有目标设备、解锁并选择“信任此电脑”。
3. 如果设备尚未完成开发者配对，在 AutoSign 中逐台点击 **发起配对**，保持设备解锁并确认提示。
4. 在每台设备的 **设置 → 隐私与安全性 → 开发者模式** 中开启开发者模式并重启。
5. 在 AutoSign 的“签名设置”登录独立 Apple 账号并选择团队，首次安装时自动配置证书和描述文件。兼容模式会读取钥匙串证书及 Xcode 本地未过期、匹配所选设备的描述文件；也可点击 **选择…** 手动指定该团队的 `.mobileprovision`。

**Windows Anisette v3 服务不会随首次安装自动部署。** 如需使用，请先按[本机 Windows Anisette v3 服务](#本机-windows-anisette-v3-服务)的步骤启动并在“签名设置”启用，再登录独立 Apple 账号。应用内“使用指南”也提供完整步骤。

独立账号首次安装使用所选团队，直接向 Apple 为应用和目标设备签发描述文件；Xcode 兼容模式使用所选描述文件确定团队，再经 Xcode 申请。无需事先为源中的每款应用手动下载文件。免费 Personal Team 可用，签名通常有效 7 天。后续续签或升级沿用各应用已保存的标识和团队。

如果本机还没有开发描述文件，可先在 Xcode 创建一个 iOS App 工程，选择自己的 Team、唯一 Bundle ID 和自动签名，以已连接的真机为目标构建，再回到 AutoSign 点击 **刷新账号与证书**。需要手动选择时，可在 Finder 的“前往文件夹”中检查以下 Xcode 缓存目录：

```text
~/Library/Developer/Xcode/UserData/Provisioning Profiles/
~/Library/MobileDevice/Provisioning Profiles/
```

首次安装完成后，还需要在每台 iPhone 或 iPad 上进入 **设置 → 通用 → VPN 与设备管理**，在“开发者 App”下选择本次签名使用的开发者并点 **信任**，然后再打开应用。每台设备通常只需操作一次；更换签名身份后可能需要重新信任。

> 开启“开发者模式”只表示设备允许运行开发 App，不会自动把设备 UDID 写入描述文件。如果当前描述文件缺少目标设备，AutoSign 会通过 Xcode 尝试注册设备并重新生成描述文件。

## 构建和运行

要求 macOS 14 或更高版本，并安装支持 Swift 6 的完整 Xcode；下载发行版后，签名和设备操作仍依赖 Xcode。手机 Store 要求 iOS / iPadOS 17 或更高版本。

### 下载发行版

从 [GitHub Releases](https://github.com/tignioj/auto-sign/releases) 下载与 Mac 芯片匹配的压缩包，解压后打开 `AutoSign.app`：

| Mac | 下载文件 |
| --- | --- |
| Apple 芯片 | `AutoSign-v版本号-macOS-arm64.zip` |
| Intel | `AutoSign-v版本号-macOS-x86_64.zip` |

每个压缩包附带 `.sha256` 校验文件。建议将应用放到固定位置后再开启后台自动续签。

### 从源码构建

在项目根目录运行：

```sh
./Scripts/build-app.sh
open dist/AutoSign.app
```

开发调试可执行：

```sh
swift build
swift run AutoSign
```

`swift build` 会同时生成管理设备描述文件的 `AutoSignDeviceHelper` 和 `AutoSignRemoteHelper`。打包脚本将这两个原生组件和 `ProvisioningHelper` Xcode 工程放入应用，并进行本地 ad hoc 签名；无需额外安装 Python 或 libimobiledevice。后台续签建议使用打包后的应用，避免构建目录变化导致任务找不到可执行文件。

## 操作

### 界面语言

AutoSign 支持 **简体中文 / English**，默认跟随系统语言；其他系统语言回退到英文。可在侧边栏底部的语言菜单，或 **签名设置 → 语言** 中切换，界面立即生效，选择会保存在本机。后台续签和手机服务新生成的提示、错误与通知也使用该语言，日期按所选语言格式显示。应用源提供的应用名称、介绍、更新说明及外部工具原始诊断保持原内容；历史详细日志保留记录时的语言。

翻译资源位于 `Sources/AutoSignLocalization/Resources/{en,zh-Hans}.lproj/Localizable.strings`，通过 `L10n.tr("文案 \(value)")` 统一读取。插值会转换成 `{0}`、`{1}` 等占位符，翻译可调整顺序，但应保留全部占位符。`Scripts/build-app.sh` 会同时打包语言资源及本地网络权限说明。可分别运行 `AUTOSIGN_LANGUAGE=en swift test` 和 `AUTOSIGN_LANGUAGE=zh-Hans swift test` 验证两种语言；环境变量只用于测试或启动时覆盖，普通使用无需设置。

界面按功能分为独立页面，通过左侧导航切换：

| 页面 | 内容 |
| --- | --- |
| 安装应用 | 选择目标设备、安装本地 IPA、从应用源多选安装或续签、查看本次处理结果 |
| 应用源 | 添加、刷新、移除订阅，跳转浏览源中的应用 |
| 设备管理 | 按 iPhone / iPad 浏览设备、选择设备、移除与恢复设备、USB 配对与开发者模式提示 |
| 自动续签 | 后台任务和启动验证开关、各设备应用的到期时间与续签记录 |
| 手机连接 | AutoSign Store 局域网服务、连接地址、配对密钥及源更新检查 |
| 签名设置 | Xcode 账号状态、签名证书、描述文件 |
| 使用指南 | 首次使用、Windows Anisette v3 服务启动、无线连接、开发者信任及设备注册说明 |

切换页面保留本次应用选择、搜索条件及操作进度。左下角始终显示操作状态，点击可返回安装页；安装页提供设备和签名设置的快捷入口。

连接设备后，AutoSign 会恢复上次选择的一台设备，首次使用时优先选择第一台可用设备，并读取钥匙串证书和 Xcode 中可用的描述文件。设备卡片只支持单选，可按 iPhone 或 iPad 分类浏览，也可直接在安装页切换设备。先选择一台设备，再从所有已添加源的完整应用列表中勾选一个或多个应用；同一 Bundle ID 每批只处理一次。切换目标设备会清空本次应用选择，设备离线时不会自动改装到其他设备。

不再使用的设备（例如 SE3、17PM）可在“设备管理”的设备卡片下点击 **移除设备**；离线的后台目标也可在“自动续签”页移除。确认后，设备会从 Mac 安装列表和手机 Store 列表隐藏，并停止后续自动续签，刷新或重启应用不会重新出现。此操作按设备 UDID 生效，保留已安装应用、保存的 IPA、描述文件和续签历史，也保留 macOS / Xcode 的系统配对。在“设备管理 → 已移除的设备”点击 **恢复设备**，会重新显示设备并恢复移除前的自动续签设置。已开始的设备操作不会被强制中断。

1.12.0 支持新版 Xcode 的设备 JSON 结构，设备列表通过真实设备请求核对已配对设备的在线状态，避免把空闲隧道误判为离线，或把缓存中的已连接状态当作实际可用。CoreDevice 描述文件通道对同一已配对设备的暂时未就绪状态最多尝试三次；设备身份、配对状态或隧道地址无效时停止操作。系统更新后若仍持续不可达，可先在 Xcode 检查设备连接；能 ping 通设备只说明 IP 网络可达，不代表开发者配对通道可用。

点击 **安装所选应用**，会逐个重新检查最新源、下载并验证 IPA，为每个应用生成独立的描述文件后签名安装。点击 **续签所选应用**，则使用这台设备已有安装记录中的原始 IPA、应用标识及团队，只刷新签名，不自动升级；所选应用必须都已在该设备安装。每个应用分别显示进度、结果、到期时间或错误，某个应用失败后继续处理其余应用。处理期间锁定设备及应用选择，并暂停源更新。

### 续签校验与兼容

Personal Team 免费签名通常只有 7 天有效期。手机 Store 手动刷新或 Mac 进入后台续签窗口时，独立账号直接请求 Apple 重新签发描述文件；Xcode 兼容模式会备份并隔离匹配该团队与 Bundle ID 的缓存，使用独立构建目录请求签发。免费签名必须通过新 UUID、签发日期、新的 7 天有效期及到期时间延长校验，旧文件或有效期不足时直接报错，不会把普通重装显示为续签成功。缓存处理失败时回滚，中断后下次续签会自动恢复；不会撤销开发者证书。如果 Xcode 暂时无法挂载开发者磁盘镜像或等待目标设备准备超时，手动及后台续签都会等待 15 秒后自动重试一次；再次失败时保留错误详情。系统更新后可先通过 Wi-Fi 重试，持续失败再解锁设备并通过 USB 连接，在 Xcode 中检查设备支持。

Mac 1.4.1 起，续签优先通过 macOS 的 MobileDevice / `com.apple.misagent` 服务单独安装新描述文件，不重新签名或传输 IPA。只有已安装证书被新描述文件允许、原签名权限兼容且不包含未单独处理的扩展时才使用此路径。随后读回设备上的原始 CMS 文件，确认与已校验的新文件逐字节一致，检查安装位置和版本保持不变。

Mac 1.6.0 起，如果 MobileDevice 无法发现已配对的无线设备，会再尝试 Xcode 已建立的 CoreDevice 隧道及 `com.apple.misagent.shim.remote` 服务。连接前核对目标 UDID、配对和开发者模式，服务握手后再次核对设备身份，再执行相同的描述文件安装与逐字节读回验证。Finder 的无线同步连接与 Xcode 的开发者连接可能分别可用；Finder 暂时找不到设备不等于不能单独更新描述文件。CoreDevice 通道中断时重新发现端口并有限重试，不会将连接错误直接当成需要重装。

安装页可按设备开启 **此设备仅更新描述文件，禁止覆盖安装**，默认关闭。该限制保存到本机，并用于此设备的 Mac 手动、手机 Store 和后台续签；连接或兼容性检查失败时停止，不会回退重装。首次安装和主动点击“安装所选应用”仍按正常安装流程执行。

“自动续签”页面提供 **刷新签名后验证应用启动** 开关，默认关闭并保存到本机。Mac 安装页的手动续签、手机 Store 发起的单个 / 批量刷新及 Mac 后台续签都遵循此设置，包括续签时的覆盖安装。关闭后不会自动启动应用或检查进程，仍校验新描述文件、有效期及安装结果，完成提示为“已跳过启动验证”。开启后会启动应用并检查进程仍在运行，不会主动结束已有应用或切换到前台；手机锁定时启动验证会失败，等待解锁后重试。关闭启动验证不保证锁定设备可完成其他设备操作。

证书变化、权限不兼容、应用扩展或设备明确不支持单独更新时，自动回退到原标识、原团队的完整签名和覆盖安装，并按上述开关决定是否验证启动。扩展仍受现有签名器的支持范围限制，不支持的扩展会报错。若系统不支持读回描述文件，此路径依据已验证的新签名包、安装成功响应及可选的启动检查确认结果；支持读回时必须核对设备文件。临时 Wi-Fi Mux 连接错误及应用信息查询中的 RSD 分配失败、连接建立后断开，最多重连两次，每次等待 2 秒并重新探测原目标设备；旧描述文件通道仍失败时再尝试核对过设备身份的 CoreDevice 通道，端点发现也会有限重试。连接中断、设备锁定、取消、本地校验失败、设备报告描述文件被封禁或无法完成验证，都不会盲目触发重装。版本升级及首次安装继续使用完整安装流程，不要求其到期时间晚于原签名。本功能不引入 AltStore 的 Apple ID / Anisette 登录链路；MobileDevice 是系统设备协议实现，仍需随系统版本验证兼容性。

若 Apple 要求重新登录或接受新的开发者协议，需要先在 Xcode 中完成该步骤。

当描述文件不包含所选设备时：

- 免费 Apple ID / Personal Team：保持 Xcode 账号登录、Mac 联网，并确保设备已解锁、信任此 Mac。AutoSign 会请 Xcode 自动注册设备。
- 付费开发者账号：如果自动注册失败，可在 Apple Developer 的 **Certificates, Identifiers & Profiles → Devices** 中添加 UDID，再重新生成并下载 Development 或 Ad Hoc 描述文件。

## 从 Mac 安装本地 IPA

在 Mac 的 **安装应用** 页确认目标设备。在 **本地 IPA** 中点击 **选择 IPA…**，选中 Mac 上的 `.ipa` 文件，再点击 **安装 IPA**。

首次安装使用当前的签名设置。如果 AutoSign 已在这台设备上管理该应用，覆盖安装会沿用原 Bundle ID 和签名团队。安装成功后，AutoSign 会把原始 IPA 保存到该设备的应用库，供后续续签使用。

## 从应用源安装

打开侧边栏的“应用源”，粘贴 AltStore / SideStore 格式的 JSON 源地址并点击 **添加源**。安装页没有源时，也可点击 **添加应用源** 跳转到此页面。也可以点击 **添加 Kazumi 源** 使用以下地址：

```text
https://raw.githubusercontent.com/ChouChiu/Kazumi-AltStore-Source/kazumi/generated/apps.json
```

安装手机续签客户端时，点击 **添加 AutoSign Store 源**，或手动添加以下固定地址：

```text
https://raw.githubusercontent.com/tignioj/auto-sign-store/source/apps.json
```

该源由 [auto-sign-store 的 GitHub Actions](https://github.com/tignioj/auto-sign-store/actions) 在正式版本标签发布后自动更新；IPA 托管在 GitHub Releases，无需本地构建 Store。

“安装应用”页按源直接展开所有已订阅的应用，无需切换下拉框。可以跨源搜索应用名称或 Bundle ID，查看最新版本、包大小、iOS 版本要求和更新说明，同时显示当前设备的受管理安装版本与签名到期时间。勾选多个应用，或点击 **全选当前列表** 选择搜索结果中的应用；同一 Bundle ID 只选择一次，搜索后已选应用会保留在本次操作列表中。确认目标设备和签名设置后，点击 **安装所选应用**。已安装应用可使用同一份选择点击 **续签所选应用**。

源地址和上次获取的列表会保存在本机；打开界面或点击 **刷新源** 可检查更新。下载时，Mac 安装页显示已接收的数据量，已知总大小时也会显示百分比。最新版本遵循 [AltStore 的版本顺序规则](https://faq.altstore.io/developers/updating-apps)，使用 `versions` 数组的第一项，也兼容旧源的顶层 `version` / `downloadURL` 字段。当前不会按设备系统版本自动改选历史版本，安装前请核对列表显示的系统要求。刷新失败时保留上次列表，下载前必须成功重新获取源。

安装时的临时 IPA 下载到 `~/Library/Application Support/AutoSign/Downloads/`，处理后清理；成功安装的原始 IPA 和描述文件会按设备、应用独立保存在应用库中，供手动与后台续签使用。切换设备或应用选择不影响其他应用的续签。手机端的版本升级见下方“源更新检测与一键更新”。移除源仅移除订阅记录，已保存的应用续签资产会保留。

参考：[Kazumi iOS 安装说明](https://kazumi.app/docs/misc/how-to-install-in-ios/) · [AltStore 源格式](https://faq.altstore.io/developers/make-a-source)。

## 源更新检测与一键更新

Mac 1.4.0 配合 Store 1.2.0，开启局域网服务后默认每 30 分钟检查所有已订阅源；服务启动时若已到检查时间会立即补查，签名、下载或刷新忙碌时延后重试。Mac 需保持 AutoSign 运行并联网，休眠期间暂停，唤醒后补查。可以在“手机连接”页关闭自动检查；检查时间与缓存保存在本机，重启不会重新计时或丢失已发现的更新。

手机“我的应用”显示可更新数量徽标、当前与最新版本、版本说明，可单独更新或点击 **一键更新全部**（每批最多 50 个）。手机在前台每 30 秒同步，重新打开也会自动同步；**检查更新**可立即让 Mac 获取所有远端源。提示在 Store 内显示，手机完全关闭时没有系统推送。离线时显示上次结果，源检查失败会显示提示并保留缓存。

Mac 1.7.0 起，“安装应用”侧栏显示当前设备的更新数量，应用列表标记 **可更新** 并显示当前版本 → 最新版本；勾选后点击 **安装所选应用** 即可升级。GitHub raw 源地址的短分支写法与 `refs/heads/分支` 写法可匹配同一条旧安装记录，无需重新安装来恢复更新提示。

手机更新只针对所选设备已有的受管理应用，取源的 `versions` 第一项，与 AutoSign 应用库记录的安装版本及构建号比较，避免降级和重复提示。旧安装记录可从保存的原始 IPA 识别应用及构建号；已有源关联会固定使用该源，没有关联且多个源都包含相同应用时不自动选择。移除订阅后不再提示该源的版本。通过其他工具更改设备上的应用版本，不会自动同步到此应用库。

更新任务在执行前保存，逐应用重新获取源、下载并验证 IPA 的 Bundle ID、版本、构建号及完整性，再沿用原应用标识和签名团队覆盖安装。失败的应用保留旧记录，其他应用继续执行；Store 自身最后更新，手机退出或被覆盖安装后 Mac 继续执行，重开可恢复结果。相同请求不会重复执行。“刷新签名”仍使用已保存的 IPA，不自动升级。

## 同一 Wi-Fi 后台自动续签

在“自动续签”页打开“为已安装的应用自动续签”。AutoSign 会安装当前用户级后台任务，加载时立即检查，之后每 30 分钟检查一次。在 **Mac“安装应用”页**成功安装或续签过应用的设备会加入后台目标列表，切换界面当前设备不会移除此前的目标，旧版保存的设备组也会保留。仅通过手机 Store 操作新设备不会自动将其加入后台目标，需先在 Mac 为该设备成功安装或续签一次，并在“自动续签”确认它已列出。

后台从应用库读取这些目标设备的全部应用记录，按每个应用各自的到期时间判断：剩余超过 24 小时则跳过，进入最后 24 小时或已经过期则尝试续签。同一应用在不同设备上也独立判断；不依赖界面当前选择的设备、应用、描述文件或证书，不会自动安装到没有该应用记录的设备。

续签复用该应用记录自己的原始 IPA、描述文件、团队及证书，Apple 发放并通过校验的新描述文件后，优先单独更新设备描述文件，不兼容时覆盖安装；仅在开启“刷新签名后验证应用启动”时自动启动应用验证。AutoSign Store 自身最后处理。某个应用失败或某台设备离线不会阻止其他应用处理；只有确认成功后才更新该应用的到期记录，失败或离线的应用在后续检查中继续重试。已有应用库记录自动纳入，无需重新安装；没有记录的旧应用需要通过 AutoSign 安装一次。此功能只刷新签名，不自动升级应用版本。

“签名设置”页显示 Xcode 本地账号记录；“自动续签”页每 15 秒刷新，显示后台任务加载状态、预计下次检查时间，以及每台后台目标设备的汇总状态和各应用的独立到期时间、续签窗口、预计下次续签时间、最近成功时间与失败详情。设备最早到期时间取该设备应用记录的最小值。检测到账号记录不等于在线登录仍有效；最近旧版后台错误仍可展开查看。续签时间为预计值，Mac 休眠、设备离线或 Apple 尚未发放新描述文件都会延后。

Mac 需要保持开机、当前用户登录且联网，无线目标设备与 Mac 必须位于同一可互访的局域网。每台设备首次无线使用前仍需通过 USB 完成配对，并在 Finder 中启用“连接到 Wi-Fi 时显示此设备”；也可保持 USB 连接。

灭屏、锁屏和系统睡眠是不同状态。插电时开启“使用电源适配器供电且显示器关闭时，防止自动进入睡眠”允许系统在灭屏后继续运行，但不保证锁屏后 Xcode 的账号凭据仍可读取。本机 Xcode 27 的锁屏测试中，凭据读取返回 `errSecInteractionNotAllowed (-25308)`，随后 Xcode 移除了本地账号记录。Xcode 兼容模式在请求新描述文件前检查当前登录会话：锁屏时显示“等待 Mac 解锁”，解锁后自动继续；无法确认会话状态时停止调用 Xcode。此检查不绕过锁屏，也不保证锁屏期间即时续签。若此前已出现 `missing Xcode-Username`、`missing Xcode-Token` 或 `No Accounts`，需先解锁 Mac 并在 **Xcode → Settings → Apple Accounts** 重新登录。Mac 在检查通过后再次锁屏仍可能导致凭据读取失败。

后台续签由 launchd 单独启动，关闭 AutoSign 图形界面后仍可执行，无需开启“手机连接”的局域网服务。手机请求和源更新检查则要求 AutoSign 图形应用保持运行。Mac 休眠时任务可能延后，不保证在预计时间执行。移动或重新安装 AutoSign 后，应在新位置关闭再开启自动续签，以更新后台任务的可执行文件路径。

Mac 1.10.2 起，同一用户只允许一个 AutoSign 图形实例运行。从 Finder、Spotlight、终端或另一位置再次启动时，新进程会在加载界面与设置、检查网络及迁移后台任务前退出，并切回已运行的窗口；窗口已关闭或最小化时会重新显示。图形界面和后台检查各自使用跨进程锁，允许界面与定时续签同时运行，同时阻止重复后台检查。命令行安装后台任务也遵循图形实例锁，避免其他副本改写任务路径。异常退出后系统自动释放锁，遗留的锁文件不会妨碍重新启动。旧版不包含此保护，应先退出旧版再使用新版，并避免重新打开旧副本。

Mac 1.8.0 起，开启后台任务前，AutoSign 会在前台检查本地网络访问。检查未完成或无法确认访问时不会新建后台任务。后台进程还会核对当前可执行文件和位置是否完成过前台检查；更新或移动应用后，请先打开 AutoSign 完成检查。缺少当前版本的检查记录时，后台在访问局域网前停止并提示完成首次设置。已有后台任务会在前台检查通过后自动补上应用关联和当前路径，避免权限首次请求留到无人值守时。

macOS 没有通用的本地网络授权查询 API；这里通过短暂发布和浏览唯一的 AutoSign Bonjour 服务验证当前访问，浏览器启动成功本身不算通过。检查记录也不代替系统权限，用户之后撤销权限或网络不可用时仍可能失败。系统按代码签名识别应用，默认临时签名的构建在更新后可能重新请求授权。正式发行应使用稳定的 Apple 签名身份；本地构建可通过 `AUTOSIGN_MAC_SIGNING_IDENTITY` 指定 Mac 代码签名身份，未指定时优先使用本机可用的 Apple Development 身份，没有可用身份才使用 ad hoc 签名。参见 [Apple 本地网络隐私说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)。

## AutoSign Store 手机客户端

[auto-sign-store](https://github.com/tignioj/auto-sign-store) 提供 iOS 17+ 原生客户端，可在手机管理应用源、选择应用让 Mac 自动下载安装，查看签名到期时间、逐个 / 批量刷新应用，并刷新 Store 自身。在“应用源”页添加 AutoSign Store 源，再到“安装应用”页勾选 Store 并点击 **安装所选应用**；也可以用相邻项目的 `Scripts/build-ipa.sh` 在本地构建。

在本工具的“手机连接”页开启局域网服务。手机与 Mac 连接同一可信 Wi-Fi，允许本地网络权限，在 Store 中发现 Mac 并输入页面中的配对密钥，核对并选择本机设备后即可发起刷新。发现失败时可手动输入 Mac 显示的 `.local` 地址，或 `http://Mac的局域网IP:8091`。服务监听端口 `8091`，通过 Bonjour `_autosign._tcp` 广播；AutoSign 图形应用必须保持运行，首次无线连接前仍需 USB 配对。重置配对密钥后，手机需使用新密钥连接。

各功能的最低版本如下，建议两端均使用最新版：

| 功能 | Mac AutoSign | AutoSign Store |
| --- | --- | --- |
| 手机显示源下载进度条 | 1.14.0 | 1.5.1 |
| 从手机“文件”安装本地 IPA | 1.13.0 | 1.5.0 |
| 手机源管理与安装 | 1.3.0 | 1.1.0 |
| 源更新检测与一键更新 | 1.4.0 | 1.2.0 |
| 优先仅更新描述文件续签 | 1.4.1 | 兼容旧客户端，界面说明需 1.2.0 |

手机“应用源”与 Mac 共用源订阅，可添加、刷新、移除源，浏览和搜索应用，选择目标设备并发起安装。Mac 先保存任务，再重新检查最新源、下载并验证 IPA、通过独立账号或 Xcode 兼容模式请求匹配的描述文件，然后签名和安装。进度及错误在手机“活动”中显示；手机退出后 Mac 继续执行，重新打开可恢复结果。

支持本地 IPA 安装的 Store 可在“我的应用”选择目标设备，从系统“文件”选择一个 `.ipa` 并确认上传。Mac 接收并校验整个安装包后，使用现有签名设置安装，结果显示在手机“活动”中。两端需支持此功能，单个文件最大 4 GiB。

Mac 保留最近 30 条手机任务；在记录保留期间，相同请求编号和参数返回原任务，不会重复安装。Mac 服务重启后，已完成结果保留，未完成项会标记为中断，需要重新发起，不会自动接着安装。

首次安装采用 Mac 当前描述文件的签名团队，为应用生成独立的团队专属 Bundle ID；不会复用 Store 的明确标识覆盖 Store。升级受管理应用保留原标识和团队，后续刷新继续使用已安装版本的原始 IPA。手机不需要输入 Apple ID 或持有证书。两端均需更新；本地构建不更新公开源或 GitHub Release。

安装 AutoSign Store 时，Mac 会在签名前将此次目标设备的 UDID 写入其 `Info.plist` 的 `AutoSignStoreDeviceUDID` 字段，仅处理带 `AutoSignStoreClient = true` 标记的应用。支持此字段的新版 Store 连接后会自动选择本机，仍可手动切换管理其他设备。手动安装、源安装、更新及续签回退覆盖安装均重新写入实际目标；每台设备独立绑定，原始 IPA 保持不变。仅更新描述文件保留原绑定，不会为补绑定强制重装旧 Store。旧客户端与配对接口继续兼容；已有旧 Store 用新版 Mac 覆盖更新后启用自动选择，缺少绑定时保留原有手动选择流程。新版 Store 也会本地保存安装绑定，以兼容旧 Mac 后续覆盖更新。

成功安装后，原始 IPA 和每应用独立描述文件会保存在 `~/Library/Application Support/AutoSign/Store/`，供手动、手机和后台续签共用。没有应用库记录的旧应用需通过 AutoSign 安装一次才能纳入列表；已在应用库中的旧记录兼容迁移，无需专门重装。Store 自身最后处理，优先仅更新描述文件；发生覆盖安装导致手机应用关闭时，Mac 继续执行。有效期延长并通过设备验证后才显示刷新完成，启动检查遵循 Mac 中的开关。

实现参考：AltStore 的 [`FetchProvisioningProfilesOperation`](https://github.com/altstoreio/AltStore/blob/main/AltStore/Operations/FetchProvisioningProfilesOperation.swift) 每次刷新获取新描述文件；[Apple 的自动签名说明](https://developer.apple.com/help/account/provisioning-profiles/edit-download-or-delete-profiles/) 明确指出本地缓存满足条件时 Xcode 不会请求新描述文件。AutoSign 继续使用 Xcode 已登录的账号完成请求，手机无需输入 Apple ID。

局域网服务默认关闭，所有接口需要配对密钥；此版本使用 HTTP，只在可信局域网使用，不要将端口映射到公网。完整构建、首次安装和自身刷新见 [AutoSign Store README](https://github.com/tignioj/auto-sign-store#readme)，接口定义见 [API v1 说明](https://github.com/tignioj/auto-sign-store#局域网-api-v1)。

## 本机数据与排错

### 独立 Apple 账号与锁屏续签

AutoSign 1.9.0 在“签名设置”提供独立 Apple 账号登录，使用 AltStore 的 AltSign 登录和签发流程，支持免费 Personal Team。在 AutoSign 界面输入 Apple 账号、密码和六位双重验证码；成功后，手机请求、手动续签与后台任务直接向 Apple 签发描述文件，不再读取 Xcode 的账号凭据。已有应用严格沿用各自记录中的团队、标识和证书；新应用使用所选团队。不会为腾出额度自动撤销其他证书，免费账号的证书、App ID、设备和应用数量限制仍由 Apple 执行。

1.9.3 同时查询统一的 Apple Development（`DEVELOPMENT`）与旧 iOS Development（`IOS_DEVELOPMENT`）证书，按公钥证书指纹匹配本机可用签名身份，优先复用已有私钥及 AutoSign 保存的证书。证书由 Xcode 创建也可复用，不依据证书显示名称推断团队。如果 Apple 返回 7460 且仍无匹配私钥，会提示从原签名 Mac 导入 `.p12`，不会自动撤销现有证书。`--verify-independent-account` 只读诊断会报告服务器证书数量、公开指纹及本机是否可复用，不输出私钥或账号凭据。

账号密码、会话、签名私钥备份和本机 Anisette 身份保存在 macOS 系统登录钥匙串中，使用 `SecAccess` 将访问限制到 AutoSign 的代码签名，不启用 iCloud 同步，不开放给所有应用。配置文件仅保存显示用的账号与团队信息。本机构建脚本优先使用可用的 Apple Development 身份，使同一签名团队的应用更新保持稳定访问；更换签名身份后可能需要重新授权。免费账号无需额外签发 macOS 数据保护钥匙串访问组配置文件。读取失败不会清除凭据；会话到期时尝试重新认证，Apple 再次要求双重验证时需回到 AutoSign 完成登录。

设备认证支持本机 AnisetteKit 和用户明确选择的 Windows Anisette v3 服务。本机方案首次从 Apple 下载 Apple Music 的认证组件，但 2026-10-12 起上游报告 Apple 以 `-80045` 拒绝 Android 认证，当前本机登录也复现。Windows 方案参考 [AltStore PR #1834](https://github.com/altstoreio/AltStore/pull/1834) 与 [AltSign PR #61](https://github.com/rileytestut/AltSign/pull/61)，尚未成为上游正式修复，部分账号仍可能失败。不会自动连接第三方服务：需在签名设置明确启用自己的服务地址；外部地址必须使用 HTTPS，本机地址仅允许 `http://127.0.0.1:端口` 或 `http://[::1]:端口`。界面不预填公共服务。服务接收随机设备身份、Apple 设备认证握手与 ADI blob；账号密码、验证码、开发者会话令牌和签名私钥不会发送给该服务。拒绝重定向，不关闭 TLS 验证，不使用共享身份。

插电且启用“显示器关闭时防止自动睡眠”、登录钥匙串保持解锁时，可以保留自动锁屏并续签。屏幕锁定与登录钥匙串锁定不同；AutoSign 不更改自动锁屏或钥匙串自动锁定设置。重启后必须先登录一次 Mac；手动锁定登录钥匙串、设置钥匙串闲置锁定或真正系统睡眠时仍不能执行续签。未启用独立账号时仍采用 Xcode 兼容模式，锁屏期间等待解锁。退出独立账号删除 AutoSign 保存的账号密码和会话，保留现有证书、应用和设备认证身份。

本机和自托管设备身份、ADI 数据均保存在钥匙串；不同服务分别保存身份，读取失败不重置。签入后更换服务需先退出并重新登录。组件缓存位于 `AutoSign/Anisette/Libraries/`，不包含账号密码。2026-10-16 已在 macOS 27.0.1、Apple 芯片 Mac 上完成免费账号真实登录，以及插电灭屏、锁屏期间两款 iPhone 应用续签：2/2 成功，均仅更新描述文件并通过设备逐字节读回校验，新有效期均为 168 小时。本机 Windows 服务重启后，全新 AutoSign 进程也在锁屏状态下恢复钥匙串凭据并验证 Apple 会话。详见 [真机验证记录](docs/profile-refresh-verification.md)。1.9.3 已使用原有开发证书在 iPad Pro 11 M5（iPadOS 27.0.1）首次安装 AutoSign Store 成功；用户完成设备上的开发者信任后，全新进程启动及两秒存活验证通过，服务器三张证书的指纹均保持不变。其他系统版本、Intel 构建及新账号首次签发证书尚未验证。

构建及测试前运行 `./Scripts/prepare-native-auth.sh`，下载锁定版本的 AltSign / AnisetteKit 并构建认证所需的密码库。该脚本为上游 AltSign 的 CAltSign 和 ldid 静态目标补齐 OpenSSL 依赖，恢复其 manifest 预期的头文件布局，并修正一处 Intel 编译器拒绝的 BOOL 失败回调；不改变认证协议。随后运行 `swift test` 或 `./Scripts/build-app.sh`。依赖版本固定在 `Package.resolved`。AltSign、AnisetteKit、Unicorn、OpenSSL 与 corecrypto 各自保留其上游许可；分发需同时遵循相应许可与源码要求。

### 本机 Windows Anisette v3 服务

首次安装 AutoSign 不会自动部署或启用 Windows Anisette v3 服务；未配置时使用本机 AnisetteKit。需要 Windows 认证时，可将服务部署在这台 Mac 的 Docker Desktop 中，无需另一台 Windows 电脑。

#### 首次部署与启用

1. 安装并启动 Docker Desktop，等待 Docker 引擎就绪。
2. 准备 AutoSign 项目源码。部署脚本与 `SelfHostedAnisette` 文件夹不随 `AutoSign.app` 分发；使用发行版的用户也需先从[项目仓库](https://github.com/tignioj/auto-sign)下载并解压源码。
3. 在终端进入包含 `Scripts` 和 `SelfHostedAnisette` 文件夹的项目根目录，运行：

```sh
./Scripts/setup-local-anisette.sh
```

4. 等待终端显示 `本机 Windows 认证服务已启动：http://127.0.0.1:6969`。
5. 打开 AutoSign **签名设置 → 设备认证服务**，填写 `http://127.0.0.1:6969` 并点击 **启用此服务**，再登录独立 Apple 账号。已登录时需先退出账号才能更换服务。

脚本从 Apple 下载固定版本 iTunes 12.13.11.1，校验安装包及 CoreADI64.dll 的 SHA-256，在本机构建隔离服务。仅发布 `127.0.0.1:6969`，不向局域网开放。可在运行部署脚本时用 `AUTOSIGN_ANISETTE_PORT` 更换端口，并在 AutoSign 中填写相同端口。Apple 组件只下载到本机构建缓存，不随 AutoSign 应用或仓库分发。

#### 后续启动、停止与排查

运行服务需保持 Docker Desktop 启动；容器采用 `unless-stopped` 重启策略，通常会随 Docker 启动恢复。若曾手动停止容器，启动 Docker Desktop 后运行：

```sh
docker start autosign-anisette-local
```

停止服务时运行：

```sh
docker stop autosign-anisette-local
```

若 AutoSign 提示服务不可用，先确认 Docker 引擎已就绪，再检查容器状态和服务响应：

```sh
docker ps -a --filter name=autosign-anisette-local
curl --fail http://127.0.0.1:6969/v3/client_info
```

容器已停止时按上面的命令启动；刚启动时等待服务就绪后再重试。自定义端口时，检查命令和 AutoSign 中的地址也需使用对应端口。

停止服务会保留钥匙串凭据。容器不接收 Apple 账号、密码、验证码、开发者令牌或签名私钥；设备认证文件在容器内存目录中临时恢复，请求结束即清理，持久化副本由 AutoSign 保存在 Mac 系统钥匙串。

真实登录后可用 `dist/AutoSign.app/Contents/MacOS/AutoSign --verify-independent-account` 在全新进程中验证钥匙串、本机设备认证和 Apple 会话。输出仅包含状态布尔值、时间及有限的诊断错误，不输出密码、令牌或认证头。

如果安装时提示钥匙串认证失败 `-25293`，且刚更新或重新构建过 Mac 应用，请完全退出 AutoSign 后重新打开再试。旧进程可能仍持有更新前的代码签名状态，不代表 Apple 账号密码错误，无需删除凭据或重新登录。构建脚本现在先在临时目录完成打包、签名和验证，再替换应用，避免原地覆盖正在运行的可执行文件；构建后仍需重启应用以使用新版本。重启后仍失败时，请解锁登录钥匙串并检查应用的签名与钥匙串访问控制。

运行数据位于 `~/Library/Application Support/AutoSign/`：

| 相对该目录的路径 | 用途 |
| --- | --- |
| `Store/library.json`、`Store/Packages/` | 按设备和应用保存的安装记录、原始 IPA 及描述文件，后续续签依赖这些资产 |
| `Store/jobs.json` | 手机任务历史与逐应用结果 |
| `Downloads/` | 源安装的临时下载目录，处理结束后清理 |
| `Profiles/` | Xcode 为应用生成的新描述文件 |
| `ProfileCacheBackups/` | 描述文件缓存隔离与中断恢复资料 |
| `Logs/refresh.log`、`Logs/refresh-error.log` | 后台任务的标准输出与错误日志 |

源订阅、缓存、设备选择和开关等配置保存在本机用户偏好中。后台任务文件为 `~/Library/LaunchAgents/local.autosign.desktop.refresh.plist`；关闭自动续签会卸载该任务，保留应用库。移除源不卸载应用，也不删除其续签资产。

| 问题 | 检查方式 |
| --- | --- |
| 找不到设备或显示未就绪 | 解锁设备并通过 USB 信任、配对，确认开发者模式；无线连接需启用 Finder 的 Wi-Fi 显示选项并使用可互访的网络 |
| `xcrun` 找不到 `devicectl` 或无法调用 `xcodebuild` | 确认安装完整 Xcode，执行 `xcode-select -p` 检查当前工具路径；只有 Command Line Tools 不够 |
| 无证书、描述文件或 Apple 拒绝签发 | 在 Xcode 检查账号、Team、证书和开发者协议；按“使用前准备”生成初始开发描述文件，保留完整错误详情 |
| 提示无法挂载开发者磁盘镜像或准备设备超时 | AutoSign 会等待 15 秒重试一次；持续失败时解锁并通过 USB 连接，在 Xcode 检查设备支持 |
| 手机找不到 Mac 或密钥错误 | 确认局域网服务开启、AutoSign 正在运行、本地网络权限及防火墙设置；尝试手动地址，密钥重置后重新配对 |
| 后台未续签 | 在“自动续签”确认任务已加载、设备已列为目标及应用进入 24 小时窗口，展开失败详情；移动应用后关闭再开启后台任务 |
| 应用已过期，Store 无法打开 | 在 Mac“安装应用”选择原设备和已有记录的应用，点击“续签所选应用”；按系统提示重新信任开发者 |

> iOS 应用安装包的扩展名是 `.ipa`，不是 `.ipk`。工具不绕过激活锁、开发者模式、证书校验或 iOS 代码签名安全机制。请只签名和安装你有权使用、测试或分发的应用。IPA、描述文件和证书属于本机私有资产，已默认被 Git 忽略。

## 开发与验证

在项目根目录运行常规自动测试：

```sh
./Scripts/prepare-native-auth.sh
swift test
```

测试覆盖设备选择、跨源批量处理、逐应用后台续签、源缓存与 IPA 校验、版本更新、请求鉴权与去重、描述文件有效期、兼容性回退、Wi-Fi 有限重连、取消及旧记录迁移。未设置集成测试环境变量时，真机测试函数直接返回；常规测试不向 Apple 请求签名，也不安装或续签真机应用。

`AUTOSIGN_INTEGRATION_IPA` 与 `AUTOSIGN_INTEGRATION_PROFILE` 同时设置会启用真实签名安装；`AUTOSIGN_INTEGRATION_REFRESH_DEVICE` 启用描述文件真机续签测试；`AUTOSIGN_SOURCE_INTEGRATION_URL` 启用真实源下载。日常测试前应确认未继承这些变量。

仅更新描述文件续签已完成真机验证；手机“更新 / 一键更新全部”尚未完成真机版本升级验证。详细记录及复现步骤见 [描述文件续签真机验证](docs/profile-refresh-verification.md)。

发行工作流见 [`.github/workflows/release.yml`](.github/workflows/release.yml)：推送 `v*` 标签后，先检查标签提交属于 `main` 历史，再分别测试、构建 Apple 芯片与 Intel 应用，生成 ZIP 和 SHA-256 文件并发布到 GitHub Releases。普通分支推送不会触发该工作流。版本号和构建号定义在 [`Resources/AppInfo.plist`](Resources/AppInfo.plist)。
