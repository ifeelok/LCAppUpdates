# LCAppUpdates

[中文](README.md) | [English](README.en.md)

LiveContainer UIAddOn：只做一件事——检查已安装客体应用的更新。

它读取你在 LiveContainer 里已经添加的 AltStore 源，对比已安装应用的版本，在底部「更新」标签页列出有新版的应用，标签上显示角标数量。点「更新」会下载 IPA 并交给 LiveContainer 官方安装流程；支持全部更新排队、忽略某个版本、下拉刷新。启动和回到前台时自动检查（30 分钟内不重复拉源）。

不做源浏览、不做静默覆盖安装——那是完整源管理器的事，这个插件只管更新。

## 安装

需要支持 Add-on / 插件管理的 LiveContainer nightly。

1. 从 [Releases](https://github.com/ifeelok/LCAppUpdates/releases) 下载 `LCAppUpdates.dylib`
2. 放到 LiveContainer 的 `Documents/Tweaks/UIAddOns/`
3. 在 LC 里签名，设置 → 插件管理中启用
4. 完全退出并重新打开 LiveContainer，底部出现「更新」标签即成功

## 说明

- 更新来源是你已在 LC 里添加的源（`LCAltStoreSourceURLs`），插件不单独管理源列表。
- 已安装列表走官方 Add-on 通道（`LCUITweakHelper.apps()`），旧版 LC 回落到扫描 `Documents/Applications`。
- 同一应用在多个源都有新版时，取版本号最高的那个。
- 左滑可忽略某个版本，忽略后该版本不再提醒，更高版本仍会提醒。

## 构建

```sh
make
```

产物 `LCAppUpdates.dylib`（arm64，iOS 16+）。GitHub Actions 推送 `v*` tag 时自动构建并发布 Release。

## 许可

MIT
