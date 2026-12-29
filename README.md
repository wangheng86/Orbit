<p align="center">
  <img src="docs/images/launch.gif" width="144" alt="海湾图标的弧段逐层展开成旭日图">
</p>

<h1 align="center">Orbit</h1>

<p align="center">
  <strong>用一张旭日图看清 Mac 上的空间都去了哪里。</strong><br>
  macOS 27 · Apple Silicon · Swift / AppKit · C++20 · 只读
</p>

<p align="center">
  <a href="#开始使用">开始使用</a> ·
  <a href="#图表配色">图表配色</a> ·
  <a href="#近期活动">近期活动</a> ·
  <a href="#时间与占用">时间与占用</a> ·
  <a href="#常用操作">常用操作</a> ·
  <a href="#从源码构建">从源码构建</a> ·
  <a href="#验证">验证</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/orbit-dark.png">
  <img src="docs/images/orbit-light.png" width="1080" alt="示例目录创作空间的旭日图与空间排行。影片占 48.8 GB，约为总量的 38.8%">
</picture>

<sub>使用示例目录渲染的原生界面 · <a href="docs/images/orbit-light.png">浅色</a> · <a href="docs/images/orbit-dark.png">深色</a></sub>

Orbit 是一款原生 macOS 磁盘空间分析工具。先看哪一类目录占用最多，再沿着同色分支逐层进入，或直接列出整个目录树中最大的文件。找到值得检查的项目后，可以在 Finder 中定位。

**扫描只读取目录和文件元数据。** Orbit 不读取文件正文，不提供删除、移动或自动清理功能。扫描结果保存在内存中，退出后清空。

## 开始使用

1. 打开本机构建的 `Orbit.app`，选择文件夹、外接磁盘或「扫描启动数据卷」。首次使用建议从一个熟悉的目录开始。
2. 从圆心向外读图。圆心显示当前范围的已统计占用，扇区角度代表占比，每向外一圈深入一级。子目录沿用父级色系，文件颜色较淡。
3. 单击目录扇区或排行中的目录进入。单击圆心返回一级，点击顶部路径可直接返回任一上级。较小的同级项目合并为「其余」，点击可展开查看。
4. 在右侧切换排行。两种视图均按占用降序排列，切换时复用本次扫描结果。

| 想知道什么 | 使用哪种排行 | 显示内容 |
| --- | --- | --- |
| 当前目录里，谁占用最多？ | 当前层级 | 直属文件和文件夹一起排序，文件夹按完整子树合计 |
| 最大的一批单文件藏在哪里？ | 全部文件 | 递归列出已计入占用的文件，附相对路径，点击可定位到所在目录 |

例如，图中的「影片」占用 48.8 GB。进入它并切到「全部文件」，就能判断空间主要集中在几段大视频，还是分散在许多小文件中。

## 图表配色

在「外观 → 图表配色」中选择「默认」「朝霞」或「海湾」。旭日图和排行会同步换色，下次打开 Orbit 会沿用你的选择。切换配色不需要重新扫描，也不会改变扇区的位置。

| 朝霞 | 海湾 |
| :---: | :---: |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/dawn-dark.png"><img src="docs/images/dawn-light.png" width="520" alt="朝霞配色，珊瑚红、藤紫和杏黄的分支"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/bay-dark.png"><img src="docs/images/bay-light.png" width="520" alt="海湾配色，深蓝、湖蓝和青绿的分支"></picture> |

## 近期活动

扫描完成后，在旭日图下方选择视图。筛选从当前目录开始，图表和右侧排行同步更新。切换到「全部占用」可回到筛选前的目录、排行和滚动位置。

| 视图 | 默认范围 | 统计口径 |
| --- | --- | --- |
| 新增文件 | 近 7 天 | 创建时间在范围内或有创建事件的现存文件，按扫描时占用合计，同一文件只计一次 |
| 变动大文件 | 近 30 天 | 有创建或内容修改事件的现存文件，按当前占用降序。默认至少 100 MB，也可选择 10 MB、1 GB 或不限大小 |
| 活跃目录 | 近 7 天 | 按创建、移除、重命名和内容修改的事件条数排行。「全部目录」只计直接发生在各目录中的事件，「当前层级」按子树汇总 |

三个视图都可以切换 1、7、30 天，截止时间为本次扫描结束时。**文件占用反映它们现有的大小，无法据此计算磁盘净增量。** 已移除文件只可能计入目录活动。系统可能合并多次操作，一条记录带多个标记也只计一次。

无需上一次扫描。首次打开时间视图时，Orbit 按需读取 macOS 的 FSEvents 历史。整卷可能需要几分钟，期间前两个视图会先按创建时间或修改时间预览。按 Esc 可取消。已经读取的较长时间范围可在内存中复用，退出应用后清空。

事件的时间边界是近似值。日志保留期、访问权限以及路径变化都可能影响覆盖范围。事件缺失或不可用时会显示提示。日志不可用时，「新增文件」仍可按创建时间查看，其他两个视图无法确认活动情况。

## 时间与占用

将鼠标停在任一层扇区上约 0.35 秒，[信息卡片](docs/images/card-dark.png) 会在图表的对角显示路径、大小、占比和时间。悬停「其余」可查看合并的项目数和总占用。隐藏排行后也能查看卡片。

在排行中，悬停一行或选中后按空格也能查看详情。右上角的菜单只切换显示的时间，排序和滚动位置保持不变。

| 时间 | 含义 | 解读时注意 |
| --- | --- | --- |
| 最近修改 | 项目自身的修改时间 | 编辑文件内容可能不会更新父目录时间 |
| 内容修改 | 目录树内文件最晚的修改时间 | 星号表示部分记录缺失 |
| 最近使用 | Spotlight 记录的最近使用时间 | 缺少记录时显示「—」，仍可能使用过 |
| 最近访问 | 文件系统记录的访问时间 | 后台进程也可能更新它 |

**按住 ⌥ 查看时间分布。** 三套配色都用橙色表示超过一个公历年未修改，蓝色表示较新，灰色表示时间未知。圆心显示旧文件的占用和占比。点击底栏「超 1 年未修改」可以固定这一视图。长期未修改的文件也可能经常使用。

**点击「合计」后跨行拖选。** 也可以用 ⌘ 单击逐项选择，用 Shift 扩选。普通选择和合计选择共用浅色高亮，容量条保留图表配色。切换目录、切换排行或隐藏面板会清空选择。合计按扫描到的占用计算，实际可释放空间可能更少。

## 常用操作

手势按手指移动的方向识别。图表和排行都支持左右滑动，排行里的上下滑动保留给列表滚动。前进、后退会恢复当时的排行模式和滚动位置。新扫描成功后，导航历史重置。

| 操作 | 快捷键或手势 |
| --- | --- |
| 选择文件夹 / 重新扫描 | ⌘O / ⌘R |
| 取消扫描或撤销本次拖选 | Esc |
| 后退 / 前进 | 双指右滑 / 左滑，或 `⌘[` / `⌘]` |
| 返回上一级 | 在旭日图区域双指上滑，或按 ⌘↑、← |
| 预览选中项目 / 在 Finder 中显示 | 空格 / ⌘↩ |
| 复制路径 | ⌥⌘C |
| 显示或隐藏排行 | <kbd>⌘</kbd> + <kbd>\</kbd> |
| 调整排行宽度 | 拖动面板左边缘，双击恢复默认值 |
| 查看权限说明 | ⌘, |

## 扫描范围与统计口径

- **受限扫描**默认跳过一部分敏感目录，减少访问提示。底栏会列出主动跳过的数量。可以用文件选择器直接指定想分析的目录。
- **完整扫描**尝试访问所有可读目录，系统仍可能提示授权。切换范围会在下次扫描生效，不会修改系统权限。只有需要更广覆盖时才考虑在系统设置中授予完全磁盘访问权限。
- **进度是估计值。** 首次扫描在中央显示进度，重扫时在底栏显示。取消或失败会保留上一份成功结果。扫描完成后，悬停底栏可查看耗时。
- **统计的是普通文件的已分配空间。** 包含隐藏项目，跳过符号链接、其他挂载卷、云端占位目录和不可读项目。同一卷内的硬链接只计一次。启动数据卷对应 `/System/Volumes/Data`。
- **与系统显示有差异很正常。** APFS 克隆可能共享物理块，快照、目录元数据、其他卷和受限内容也会影响差值。扫描期间文件还可能发生变化。不要直接用合计值推算删除后可用空间的增量。

## 从源码构建

当前版本为 **0.12.0**。已在 Apple Silicon、macOS 27、Xcode 27 和 Swift 6.4 下验证。构建脚本使用 `/Applications/Xcode.app` 和系统框架，无需安装第三方依赖。需要本机钥匙串中可用于签名的 Apple Development 身份。

```sh
git clone https://github.com/wangheng86/Orbit.git
cd Orbit
security find-identity -v -p codesigning
```

从输出中选择自己的开发证书，使用对应的 40 位指纹构建。

```sh
export ORBIT_SIGN_IDENTITY='替换为你的开发证书指纹'
./build.sh
open ./Orbit.app
```

也可以把指纹单独写入仓库根目录的 `.signing-identity`。该文件已被 Git 忽略，环境变量优先。构建脚本编译应用和测试工具，验证本地签名，并在 `dist/` 生成 ZIP 包。构建不会覆盖「应用程序」目录中的版本。

每次构建都会从「海湾」母版生成图标。[图标检查](Tests/CheckIcon.swift) 会从已签名应用中读取图标，验证 10 个规格的尺寸、图案和透明边缘。脚本还会核对压缩包中的图标与 `Info.plist`，检查通过后才会把 ZIP 放入 `dist/`。

## 验证

从仓库根目录执行。以下检查使用项目文件和内存样本，无需扫描整盘。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
.build/activity-test
.build/recent-test
.build/compare Design
xcrun clang++ -std=c++20 Tests/Privacy.cpp -o .build/privacy
.build/privacy
./Orbit.app/Contents/MacOS/Orbit --check
```

- `activity-test` 核对时间戳、目录汇总和 Spotlight 查询。
- `recent-test` 验证事件边界、文件身份、去重、目录排行、日志不可用时的预览和取消，并只读查询示例目录的事件。
- `compare` 对照批量与逐项扫描，检查进度和取消。运行期间请保持被测目录稳定。
- `privacy` 在内存中检查受限路径规则、时间边界和去重逻辑。
- `--check` 使用当前工作目录验证扫描、首页、图表、排行、配色和悬停卡片。它还会向测试窗口发送模拟滚动事件，检查手势导航和历史恢复。请在图形登录会话中运行。

另有可选的 `.build/test` 会在系统临时目录创建并清理自己的测试样本，覆盖稀疏文件、硬链接和符号链接等场景。

## 代码导览

| 入口 | 职责 |
| --- | --- |
| [Scanner.swift](Sources/Scanner.swift) · [Bulk.cpp](Sources/Bulk.cpp) | 只读打开目录，使用 `getattrlistbulk` 批量获取元数据，限制并发并汇总分配空间 |
| [RecentBar.swift](Sources/RecentBar.swift) · [RecentJournal.swift](Sources/RecentJournal.swift) · [Recent.hpp](Sources/Recent.hpp) | 图表下方的时间筛选、按卷回放系统事件、匹配扫描结果与目录汇总 |
| [Tree.swift](Sources/Tree.swift) · [Colors.swift](Sources/Colors.swift) | 扇区布局、小项合并、文件排行、OKLCH 分支配色和 OKLab 插值 |
| [Themes.swift](Sources/Themes.swift) · [Navigation.swift](Sources/Navigation.swift) · [Interactions.swift](Sources/Interactions.swift) | 主题选择、历史导航、触控板手势与悬停卡片 |
| [main.swift](Sources/main.swift) · [Interface.swift](Sources/Interface.swift) | AppKit 窗口、旭日图、原生表格、扫描进度和界面检查 |
| [Activity.swift](Sources/Activity.swift) · [Tally.swift](Sources/Tally.swift) | 时间信息、异步查询、范围选择与合计 |
| [Welcome.swift](Sources/Welcome.swift) · [Render.swift](Design/AppIcon/Render.swift) | 启动动画与多尺寸图标生成 |

图表最多同时展示五层。每个父目录通常单列最多 12 项，综合考虑父级占比、绝对占用和屏幕上的弧长。缩放窗口会重新计算可见扇区，合并展示不会改变原始路径和统计总量。
