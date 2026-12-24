import '../drama_artwork.dart';
import '../../pages/drama_cast_page.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/series_detail.dart' show CastMember;
import '../copyable_text.dart';
import '../home/home_design.dart';
import 'series_detail_common.dart';

/// 简介 + 演职人员。
///
/// 版式稿：正文 13/1.5 最多 3 行，没有「展开」链接——点正文本身展开 /
/// 收起；演员是 40dp 圆头像 + 11sp 名字。
/// 详情接口返回空不算失败：没有简介和演员就整块不画（目录仍照常渲染），
/// 只有真的请求失败才在区块内给「详情加载失败 / 重试」。
class SeriesDetailIntroSection extends StatefulWidget {
  const SeriesDetailIntroSection({
    super.key,
    required this.loading,
    required this.failed,
    required this.intro,
    required this.cast,
    required this.onRetry,
  });

  final bool loading;
  final bool failed;
  final String intro;
  final List<CastMember> cast;
  final VoidCallback onRetry;

  @override
  State<SeriesDetailIntroSection> createState() =>
      _SeriesDetailIntroSectionState();
}

class _SeriesDetailIntroSectionState extends State<SeriesDetailIntroSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final hasIntro = widget.intro.isNotEmpty;
    final hasCast = widget.cast.isNotEmpty;
    if (!widget.loading && !widget.failed && !hasIntro && !hasCast) {
      return const SizedBox.shrink(
        key: ValueKey('series-detail-intro-section'),
      );
    }
    return SeriesSection(
      key: const ValueKey('series-detail-intro-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SeriesSectionHeader(title: '简介'),
          if (widget.loading)
            const SeriesDetailSkeleton()
          else if (widget.failed)
            SeriesRetryInline(message: '详情加载失败', onRetry: widget.onRetry)
          else ...[
            if (hasIntro) _intro(palette),
            if (hasCast) ...[const SizedBox(height: 10), _castRow(palette)],
          ],
        ],
      ),
    );
  }

  // #477：长按弹系统选择菜单复制；点按展开/收起。两个手势都交给 CopyableText：
  // 选区比外层 GestureDetector 更深，放在外层的话点按会被选区吞掉。
  Widget _intro(HomePalette palette) => CopyableText(
    widget.intro,
    textKey: const ValueKey('series-detail-intro'),
    maxLines: _expanded ? null : 3,
    overflow: _expanded ? TextOverflow.clip : TextOverflow.ellipsis,
    style: TextStyle(fontSize: 13, height: 1.5, color: palette.ink),
    onTap: () => setState(() => _expanded = !_expanded),
  );

  Widget _castRow(HomePalette palette) => SingleChildScrollView(
    key: const ValueKey('series-detail-cast'),
    scrollDirection: Axis.horizontal,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < widget.cast.length; i++) ...[
          if (i > 0) const SizedBox(width: 14),
          InkWell(
            onTap: () => DramaCastPage.open(context, widget.cast[i]),
            child: _castMember(palette, widget.cast[i]),
          ),
        ],
      ],
    ),
  );

  Widget _castMember(HomePalette palette, CastMember member) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      DramaPortrait(url: member.avatar, initial: member.initial),
      const SizedBox(height: 3),
      Text(
        member.actor,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11, color: palette.ink),
      ),
    ],
  );
}
