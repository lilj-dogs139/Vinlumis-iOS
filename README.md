# Vinlumis for iPhone

Vinlumis（驭酒仪）iPhone App、锁屏与灵动岛实时活动、Apple Watch 配套应用。当前源码对应 0.3.0（116），主应用标识为 `com.vinlumis.ios`。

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

## 116 版

支持 1203 三路测温、设置目标温度和到温提醒，并兼容旧款设备。本机保留最近 48 小时的温度记录，三路读数不变时合并，断连后另起一段。

设备详情右上角的铅笔可修改名称。点「保存」或键盘完成键后，App 将名称写入驭酒仪并通过蓝牙读回确认。首页、详情、锁屏和灵动岛均显示新名称，断开蓝牙再连接后保留。

首页和锁屏显示在线设备。VIN01 的实时温度随设备灯色显示，锁屏在读数右侧用小箭头标注目标温度。单台设备测温时，灵动岛也显示名称和温度；长按可以展开查看。
