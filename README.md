# Vinlumis for iPhone

Vinlumis（驭酒仪）iPhone App、锁屏与灵动岛实时活动、Apple Watch 配套应用。当前源码对应 0.3.0（103），主应用标识为 `com.vinlumis.ios`。

## 构建

在装有 Xcode 和 iOS、watchOS SDK 的 Mac 上打开 `Vinlumis.xcodeproj`，选择 `Vinlumis` scheme。运行下面的命令可构建未签名的模拟器版本。

```sh
./tools/build_app iphonesimulator unsigned
```

开发配置使用沙盒推送。TestFlight 使用 Release 配置和生产推送，并需在开发者环境中配置匹配主应用、实时活动扩展及 Watch 应用的发行签名。

## 测试

```sh
./tools/test_product1203
sh tools/test_arrival_cycle
```

两项专项分别覆盖 1203 协议、后台测温与历史记录，以及到温提醒。完整的 `tools/test_core` 还从相邻的 `../firmware/NordicBLE` 源码生成旧款固件协议测试数据。

## 103 版

支持 1203 三路测温及目标温度设置，并兼容旧款设备。本机保留最近 48 小时的温度，三路都不变时合并，断连后另起一段。测温设备按各自最后一次采样时间在锁屏和灵动岛保留读数十分钟，重连收到新温度后自动恢复。启动已结束的实时活动需手机联网，并由 Vinlumis 服务通过 Apple 推送。
