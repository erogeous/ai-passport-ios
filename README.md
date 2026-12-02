# 随身管家 · iPhone App

给 FoloToy AI Passport 改造工牌配套的 iOS App。首页可以读取、预览和编辑头像、姓名和岗位。用一个按钮把名片改动和所选苹果日历、提醒事项同步到工牌。

| 功能 | 技术 |
| --- | --- |
| 首页、名片预览和设置 | SwiftUI、PhotosUI |
| 日历和提醒事项读取 | EventKit |
| iPhone 与工牌通信 | CoreBluetooth，通过 BLE 分包并等待工牌确认 |
| 语音输入 | Speech、AVFoundation |

## 安装与同步

1. 使用 Xcode 16 或更新版本打开 `ios/PassportCompanion.xcodeproj`。在 Signing & Capabilities 选择自己的团队，按需修改 Bundle Identifier。运行到 iOS 17 或更新版本的 iPhone。
2. 工牌使用[随身管家固件](https://github.com/erogeous/ai-passport-firmware)。名片与日历、待办一并写入需要支持统一同步的 0.3.10 或更新固件。
3. 在 App 的「同步内容」选择日历和提醒事项列表。航旅纵横同步到苹果日历的日程会随对应日历读取。
4. 工牌首页长按确定。App 点「同步到工牌」，首次配对按提示输入六位码。也可点顶部「读取名片」，从工牌刷新现有资料。

日历和提醒事项只在本机授权后读取，App 通过蓝牙把所选内容发给工牌。语音输入是手机端文字入口。仓库使用示例头像，安装到真机需自己的 Apple 开发签名。代码采用 MIT 许可。

[FoloToy 官方源码](https://github.com/FoloToy/ai-passport) · [FoloToy 玩法社区](https://ai-passport.folotoy.cn/plays/)
