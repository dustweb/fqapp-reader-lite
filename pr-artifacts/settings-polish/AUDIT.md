# #612 设置界面呈现审计（修整前）

基线源码：`76c0f8c1503e85173b9a255280a7819ee47f1a84`；基线渲染包源码：`89f77dc77e737240fef81a6211f88d784dc13b3b`。版本 `1.0.207+212`。本清单承接上一轮只读审计，先阅读原截图，再补齐本轮改前矩阵；不改变 31 项归属、显示条件、偏好行为、测试或 Windows 双栏。

| 编号 | 可见违规 | 修整范围 | 改前证据 |
| --- | --- | --- | --- |
| A1 | 首页分类使用青、橙、蓝、粉、紫等多个强调色，分类、搜索和箭头混用图标库 | 经典、档案设置首页与搜索结果；统一当前外观主题强调色及 Lucide | [经典首页](../settings-page/home-classic.png)、[档案首页](../settings-page/home-archive.png) |
| A2 | 档案分类页同时用外框、行分隔线、页头装饰线表达层级，并显示 `SYSTEM / …` 装饰编号 | 手机分类页只保留一种分隔层级；去除编号与装饰线 | [档案外观页](../settings-page/appearance-dark-oled.png)、[档案听书定位](../settings-page/search-target-archive.png) |
| A3 | 分类页中 Cupertino、Material、Lucide 图标混用，行内尺寸不一致 | 十个分类页的入口图标、导航箭头及选择器图标统一 Lucide | [外观](../settings-page/category-appearance.png)、[听书](../settings-page/category-listening.png)、[核心库](../settings-page/category-core.png) |
| A4 | 「主题风格」同时显示选择概述和当前值，概述重复 | 隐去「经典主题、档案主题」，保留当前主题值；搜索元数据保留 | [外观页](../settings-page/category-appearance.png) |
| A5 | 关于页有独立紫色大支持块及按钮、图标彩色阴影；两段应用内容介绍重复；档案有额外编号与分节装饰 | 支持区和按钮使用主题强调色或中性色；删除重复概述及装饰，保留本地处理说明与全部动作 | [关于页](../settings-page/category-about.png) |
| A6 | 可见行内图标块圆角 10、行内边距 14、图标间距 7、说明间距 5/6/2 等偏离 4dp 网格 | 只修本轮范围内对应组件，逐屏查看改后截图；字体大小和发丝线宽不按间距处理 | [首页](../settings-page/home-classic.png)、[外观](../settings-page/appearance-dark-oled.png)、[关于](../settings-page/category-about.png) |

保留承载功能的信息：开关效果说明、当前主题/音色/倍速/解码器值、核心库版本与导入限制、接口或代码地址、权限及重启状态。设置子页内部与 Windows 两栏不纳入本轮。

改前、改后原始截图与同屏对照索引在本目录 `README.md` 汇总。
