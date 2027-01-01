# Mac Window Share · 双机协同

两台 Mac 在局域网内发现彼此，按需共享键鼠、单个窗口或桌面。

**macOS 原型 · 已有双向控制与共享模式**

把两台 Mac 并排放好，一端创建会话，另一端选中设备并确认连接。可以只共享键鼠，也可以在需要时共享一个窗口，避免把整个桌面暴露给对方。

## 从哪里开始

- [Sources/MacWindowShare](Sources/MacWindowShare) 设备发现、配对、画面采集、编解码与输入处理。
- [Sources/Shared](Sources/Shared) 两端共用的数据结构。
- [Tests](Tests) 网络、输入和画面处理测试。

## 运行与验证

需要 macOS 13 或更新系统和 Swift 工具链。运行 `swift build` 和 `swift test`。本次做了源文件语法检查，未进行双机实测。

## 当前边界

仅在双方同意的设备上使用。屏幕录制和辅助功能权限需分别授予。公开版不含开发者签名、配对记录或安装包。
