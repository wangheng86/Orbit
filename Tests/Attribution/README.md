# 本地应用归属测试

从仓库根目录执行。脚本使用 arm64、macOS 26+ 和 Xcode。窗口构建的签名身份与 build-beta.sh 相同，输出在 .build/attr2 下独立生成，不替换安装版或生成发布包。对照脚本需要本地包含 P1 提交 `30ecbee`。

## 正确性和窗口

```sh
zsh Tests/Attribution/check.sh --local
```

规则测试覆盖标准目录、选中根目录、子路径继承、文件与目录边界、敏感文件、数据卷别名、相似路径、同标识多版本、名称弱匹配、共享声明与辅助组件。传入 --local 还将使用本机系统应用验证签名及共享组并计时。

窗口测试使用临时小目录和替代路径，在专用的测试进程里运行真实 AppKit 卡片，验证即时显示、延迟与取消、移动指针后不显示旧结果及元数据更新时框架稳定。会用到系统安装的 TextEdit 和提醒事项共享组，系统版本或精简系统可能影响可用声明。输出图片包含本机主目录路径，请勿直接上传。

## 覆盖率

```sh
zsh Tests/Attribution/coverage.sh
```

以当前权限读取启动数据卷。完整和受限范围各扫描一次，各自输出 full.json 和 limited.json。每份报告在同一棵只读树上运行两个版本的匹配器，共用同一个应用索引。对照版本从 P1 提取路径规则，仅重命名类型，保留匹配行为。只统计有占用的叶文件，容量按扫描器的占用口径计算，断言合计等于本次扫描总量。逐个文件统计仅用于测量，应用中保留按需判断。

- totals.all 为分母。p1 和 p2 计入标准路径、应用包、标识、声明及项目结构匹配，排除仅名称相符、歧义、未知、占位和异常项目。IncludingNames 另列含名称弱匹配的结果。lost 仅在有匹配丢失时出现。
- gainedProducts 汇总新获得明确关联的文件。recovery 与 categories 只统计 P2 明确关联的文件。输出仅包含汇总，不记录用户路径或文件名。覆盖率不衡量判断正确率，恢复提示的容量也不能用于估算清理收益。
- 项目结构匹配只查看已有扫描记录，每个标志最多检查同层前 512 条。扫描未包含父目录或证据不足时会漏识别。测试包含同名目录缺少证据的反例。

## 性能

```sh
zsh Tests/Attribution/benchmark.sh
```

测试会以普通用户权限重复读取启动数据卷，可能出现系统权限提示。两个优化构建使用相同扫描器和工作区代码。before 恢复 P1 的信息卡片和匹配器，排除 P2 的知识库及项目结构规则。两边都检查生成排行时未建立应用索引、未显示归属。请与覆盖率测试分开运行。

使用独立进程，每个扫描范围按 AB、BA、BA、AB 的顺序交错运行。CSV 中 scan 是应用内部扫描计时（秒），ready 包括扫描、主队列回调与布局（秒），rss 为进程峰值常驻字节数。使用隐藏 AppKit 窗口，不包含合成器实际显示时间。两组使用同一系统磁盘缓存，不强制清空缓存。比较时保留所有样本并报告波动范围。

## 规则维护

优先使用具体子目录和文件类型，目录规则最长匹配优先。新增可重建或需下载提示时，同时增加保护用户数据的反例。不要根据名称包含 cache、backup 等词推定用途。

- [Apple 的 Xcode 归档说明](https://developer.apple.com/documentation/xcode/building-your-app-to-include-debugging-information)和[设备备份位置](https://support.apple.com/en-in/108809)用于核对重要数据的边界。
- [Docker Desktop 备份](https://docs.docker.com/desktop/settings-and-maintenance/backup-and-restore/)和 [VS Code 用户设置](https://code.visualstudio.com/docs/configure/settings)用于核对虚拟磁盘和用户配置。
- [Gradle 依赖缓存](https://docs.gradle.org/current/userguide/dependency_caching.html)、[uv 缓存](https://docs.astral.sh/uv/concepts/cache/)和 [Git 仓库布局](https://git-scm.com/docs/gitrepository-layout/)用于核对开发数据的不同用途。
