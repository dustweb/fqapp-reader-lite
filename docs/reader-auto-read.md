# 自动阅读

自动阅读用于文字阅读器。经典阅读菜单的「自动」按钮、阅读设置中的「自动翻页」均可启动；启动后收起菜单并开始推进。会话期间，设置入口显示「管理自动阅读」。漫画阅读器不使用这套功能。

## 使用方式

运行时点击正文中央，会打开唯一的自动阅读浮层并暂停推进。浮层提供「停止」、九档速度和「滚动 / 覆盖」切换；没有常驻控制条，也没有手动暂停或恢复按钮。浮层使用透明背景和透明 modal barrier，不调暗正文；点击外部、下滑或返回键关闭后，在阅读页仍位于前台且没有其他菜单或预览占用时自动恢复。已有阅读底部面板时不会再叠加自动阅读浮层。

速度单位为秒/页，默认 10 秒，九档从慢到快为 **120、90、60、40、30、20、10、5、1 秒**。调整时更新当前速度，松手保存。旧配置先限制在 1–120 秒，再吸附到最近档位；距离相同时取更快的一档，例如 45 秒变为 40 秒、15 秒变为 10 秒。沿用 `reader_auto_turn_seconds`，速度统一在自动阅读浮层调整，原「更多设置」和全局阅读偏好中的重复速度控件已移除。

自动阅读方式独立保存在 `reader_auto_read_page_mode`，默认为覆盖。启动及切换方式时，会临时使用相应的滚动或分页布局；停止后恢复用户保存的手动页面模式和翻页动画偏好，并按当前文字锚点恢复位置。

启动会清除文字选区。整个会话，包括打开浮层或手势导致的暂停期间，都不能创建文字选区；已有段评的段落仍可长按打开段评面板。关闭段评后自动恢复，停止会话后选字入口恢复。自动阅读期间保持屏幕常亮，停止后恢复用户的常亮偏好。

系统返回先关闭当前弹层或菜单；阅读页仍有自动阅读会话时，再按返回只停止会话并留在阅读页，下一次返回才退出。进入后台会停止会话，回到前台不会自动重启；桌面窗口仍可见时的单纯失焦沿用阅读器既有处理。书末停止并提示「没有下一页」，手动停止不提示。下一章预排版或拼接加载失败时停止并提示「下一章暂时无法读取，自动阅读已停止」；常规章节加载错误仍显示原有错误界面。

## 状态与推进

NG 的 `isRunning` 表示会话存在，即使 `isPausing` 为 true 也不清除。Dart 中对应的是 `isActive`；Dart 的 `isRunning` 仅表示会话存在且当前未暂停。

| 动作 | 当前语义 |
| --- | --- |
| `start` | 创建会话，记录启动时的全局墨水屏值，清除上一轮进度并开始调度；已有会话时不重复启动。 |
| `pause` | 保留会话、覆盖进度及小数像素余量，撤销当前调度。 |
| `resume` | 保留连续阅读进度并重建计时基准；墨水屏重新等待完整的当前速度间隔。 |
| `reset` | 清除覆盖进度、小数余量和下一章预览状态；保持当前运行或暂停状态。 |
| `stop` | 清除会话与暂停状态、撤销调度、重置进度，关闭自动浮层并恢复手动布局。 |

普通屏幕使用 Ticker，按实际帧间隔和视口高度计算位移，整数像素交给阅读器，小数余量保留到下一帧。页面或下一章未准备好时不累计这段等待时间。

- **覆盖**：使用分页布局。下一页先绘制完整、不透明的阅读背景，再绘制内容，从顶部向下裁剪揭示；裁剪边缘显示一条主题色的物理像素线。底色、自定义背景图和蒙层复用正文的背景入口，保持与正文位置对齐。达到一屏高度后提交下一页并 reset，自动提交不播放用户的常规翻页动画。
- **滚动**：使用实际滚动布局，推进已有 ScrollController 的 offset，正文相对固定的阅读背景滚动。连续章节沿用现有拼接窗口；未启用拼接时沿用章节导航。
- **墨水屏**：整场会话使用 `start` 保存的墨水屏值。启用时不做逐帧推进，改为完整间隔后的离散翻页，结束后再等待下一个完整间隔。暂停、恢复和重置均不会保留上次剩余倒计时。会话中切换全局墨水屏开关不会切换自动阅读时钟；阅读器外观和手动翻页仍遵循既有全局策略。

手动翻页、拖拽和甩动会临时暂停，等待指针释放、惯性滚动、翻页动画、排队翻页及手动跨章完成后恢复。页面变更、切章、排版或尺寸变化、自动方式切换会重置页内进度。菜单、设置预览和其他面板占用时暂停，关闭后按前台、当前路由和菜单状态恢复；没有额外的手动恢复步骤。

下一章预览复用现有章节内容、替换及排版路径。Flutter 的加载和持久化是异步的：布局就绪前禁止推进；预览请求按 revision 丢弃过期结果；自动跨章在等待持久化后、提交章节前核对会话和导航 generation，防止已经停止的会话继续提交下一章。听书跟随在整个自动阅读会话期间让出导航权，暂停期间也不抢占页面。

## 固定源码对照

行为参考 legado_NG（GPL-3.0）提交 **`53a8aa68740d5078a812e29f34019584d61b6b49`**。以下链接均固定到该提交：

- [AutoPager.kt][ng-auto-pager]：会话状态、帧间隔位移、小数余量、覆盖裁剪、墨水屏完整间隔。
- [AutoReadDialog.kt][ng-auto-dialog]：透明无 dim 的底部浮层、已有底部面板守卫、九档速度、停止和方式切换。
- [ReadView.kt][ng-read-view]：实际滚动、手势动画的暂停与恢复、页面变更 reset、临时翻页方式。
- [ReadBookActivity.kt][ng-read-activity]：启动与停止、自动方式覆盖及恢复、菜单暂停与恢复、返回键和后台停止。

| NG 源码行为 | Dart 对应入口 |
| --- | --- |
| `AutoPager.start/stop/pause/resume/reset` | [`ReaderAutoReadEngine`](../lib/services/reader_auto_read.dart)；host 的 [`_ReaderPageAutoRead`](../lib/pages/reader/reader_page_auto_read.dart) 负责可见进度及页面提交。 |
| `AutoPager.computeOffset/onDraw` | 引擎的帧时钟和 `ReaderAutoReadMotion`；[`ReaderPagedView`](../lib/widgets/reader/reader_paged_view.dart) 的完整下一页及顶部裁剪；host 对 ScrollController 的实际推进。 |
| `ReadView.onScrollAnimStart/onScrollAnimStop/onPageChange` | [`_hideControlsOnDrag`](../lib/pages/reader/reader_page_selection_overlay.dart)、host 的手势结束等待和 [`_onPageChanged`](../lib/pages/reader/reader_page_progress.dart)。 |
| `showActionMenu`、`AutoReadDialog`、`onMenuShow/onMenuHide` | central 点击及设置管理入口打开唯一浮层；host 路由、菜单和预览状态调用 pause/resume。NG 浮层增减 `bottomDialog`，Flutter 使用自身路由所有权适配。 |
| `applyAutoPageMode`、`autoPageStop` | [`_effectivePageMode`](../lib/pages/reader/reader_page_preferences.dart) 临时选择布局；停止后恢复保存的手动模式。 |
| Activity 返回键、`onPause` | [`PopScope`](../lib/pages/reader/reader_page_build.dart) 与 [`didChangeAppLifecycleState`](../lib/pages/reader_page.dart)。 |
| `upSelectAble(false)` 与停止后恢复 | [`_onParagraphLongPress`](../lib/pages/reader/reader_page_selection.dart) 在会话期间禁止选字，保留已有段评入口。 |

## 明确的行为差异

以下差异遵循本次用户要求，不能表述为 NG 源码原样具备的行为：

1. **统一书末提示。** NG 的 `autoPageStop()` 负责停止，没有统一的书末 toast；本实现要求自动到书末时显示「没有下一页」。
2. **旧速度吸附。** NG 面板保留历史非档位秒数，并以线性插值定位滑块，用户拖动后才选择九档；本实现按要求在偏好归一化时吸附到最近档位，平局取更快档。
3. **保留听书闸门。** NG 的 `ReadBookActivity.autoPage()` 会先调用 `ReadAloud.stop()`；本实现保留既有听书系统，以会话期间禁止听书跟随抢占页面处理导航冲突，不在自动阅读启动入口增加强制停听副作用。
4. **适配 Flutter 异步加载。** 当前 host 显式等待排版及下一章准备完成，并用 revision、导航 generation 和串行提交处理异步返回。NG 四份参考中的 `prepareAutoPage()` 明确就绪检查位于 EPUB 分支；这些检查不能直接等同于当前文字阅读器的全部加载链路。

[ng-auto-pager]: https://github.com/joestar817/legado_NG/blob/53a8aa68740d5078a812e29f34019584d61b6b49/app/src/main/java/io/legado/app/ui/book/read/page/AutoPager.kt
[ng-auto-dialog]: https://github.com/joestar817/legado_NG/blob/53a8aa68740d5078a812e29f34019584d61b6b49/app/src/main/java/io/legado/app/ui/book/read/config/AutoReadDialog.kt
[ng-read-view]: https://github.com/joestar817/legado_NG/blob/53a8aa68740d5078a812e29f34019584d61b6b49/app/src/main/java/io/legado/app/ui/book/read/page/ReadView.kt
[ng-read-activity]: https://github.com/joestar817/legado_NG/blob/53a8aa68740d5078a812e29f34019584d61b6b49/app/src/main/java/io/legado/app/ui/book/read/ReadBookActivity.kt
