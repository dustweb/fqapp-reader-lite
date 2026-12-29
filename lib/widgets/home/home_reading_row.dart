import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/media_item.dart';
import '../../services/app_style_tokens.dart';
import '../../services/library_store.dart';
import '../../services/media_history_store.dart';
import '../../services/reading_progress.dart';
import '../app_motion.dart';
import 'classic_home_continue_row.dart';
import 'home_archive.dart';
import 'home_design.dart';

// 「继续阅读」——推荐页顶上的一张档案条。
//
// 用户 2026-10-30 拍板首屏密度优先、主视觉大图整个去掉；2026-11 重做时
// 这条保留，只是换成档案版式：等宽编号行 + 书名 + 2dp 进度线 + 百分比。

/// 阅读史里的「在读」一本书，这一条要用的文案在这里一次算好。
class ReadingNow {
  final MediaItem item;

  /// 「继续阅读」/「继续收听」。
  final String verb;

  /// 「读到 第32章」/「已读 78%」/「上次阅读」。
  final String detail;

  final double progress;

  /// The fallback detail already contains the percentage when no chapter is saved.
  final bool detailIsProgress;

  const ReadingNow({
    required this.item,
    required this.verb,
    required this.detail,
    required this.progress,
    this.detailIsProgress = false,
  });

  factory ReadingNow.fromHistory(Map<String, dynamic> entry) {
    final kind = entry['kind']?.toString() ?? 'book';
    final audio = kind == 'audio';
    final snapshot = computeReadingProgress(
      kind: kind,
      history: entry,
      fallbackEpTotal: parseTotalUnitCount(entry['ep']?.toString()),
    );
    final value = (snapshot.wholeFraction ?? 0.0).clamp(0.0, 1.0);
    final percent = snapshot.percent;
    final chapter =
        (entry['lastChapterTitle'] ?? entry['chapterTitle'])?.toString() ?? '';
    final String detail;
    if (chapter.isNotEmpty) {
      detail = '${audio ? '听到' : '读到'} $chapter';
    } else if (percent != null && percent > 0) {
      detail = '${progressVerbFor(kind)} $percent%';
    } else {
      detail = lastActionLabelFor(kind);
    }
    return ReadingNow(
      item: MediaItem(
        id: historyContentId(entry),
        title: entry['title']?.toString() ?? '未知作品',
        cover: entry['cover']?.toString() ?? '',
        author: entry['author']?.toString() ?? '',
        badge: '',
        ep: entry['ep']?.toString() ?? '',
        kind: kind,
        source: historySource(entry),
        seriesId: entry['seriesId']?.toString(),
        episodeId: entry['episodeId']?.toString(),
      ),
      verb: audio ? '继续收听' : '继续阅读',
      detail: detail,
      progress: value,
      detailIsProgress: chapter.isEmpty && percent != null && percent > 0,
    );
  }
}

/// The most recent book (or audiobook) in history. 推荐页以书为主，最近看过
/// 的短剧不会顶掉这一条——直接跳过，取下一本书。
Map<String, dynamic>? latestHistoryBook() {
  final store = LibraryStore.instance;
  if (!store.isInitialized) return null;
  for (final entry in store.historySnapshot()) {
    final kind = entry['kind']?.toString() ?? 'book';
    if (kind == 'book' || kind == 'audio') return entry;
  }
  return null;
}

/// The book to put on the continue row, or null when there is none.
ReadingNow? latestReadingNow() {
  final entry = latestHistoryBook();
  return entry == null ? null : ReadingNow.fromHistory(entry);
}

/// 一张档案条：编号行（`CONTINUE / 读到 第32章`）、书名 + 作者、进度线、
/// 右端百分比与关闭。
///
/// 右端的关闭只关掉「这一本」：点它不再显示这一条，换书后重新出现。
class HomeContinueRow extends StatelessWidget {
  final ReadingNow now;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  const HomeContinueRow({
    super.key,
    required this.now,
    required this.onOpen,
    required this.onDismiss,
  });

  Widget _expressiveContinueRow(BuildContext context, HomePalette palette) {
    final compactAction =
        MediaQuery.textScalerOf(context).scale(13) > 17 ||
        MediaQuery.sizeOf(context).width < 320;
    final audio = now.item.kind == 'audio';
    final percent = (now.progress * 100).round();
    final showPercent = percent > 0 && !now.detailIsProgress;
    final detailStyle = TextStyle(fontSize: 12, color: palette.muted);
    final radius = BorderRadius.circular(16);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          palette.accentFill.withValues(alpha: .05),
          palette.surface,
        ),
        borderRadius: radius,
      ),
      child: Row(
        children: [
          Expanded(
            child: HomePressable(
              onTap: onOpen,
              borderRadius: radius,
              semanticLabel: '${now.verb} ${now.item.title}',
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 0, 8),
                child: Row(
                  children: [
                    Icon(
                      audio ? LucideIcons.headphones : LucideIcons.book_open,
                      size: 18,
                      color: palette.accentText,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            now.item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: palette.ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  now.detail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: detailStyle,
                                ),
                              ),
                              if (showPercent)
                                Text(
                                  ' · $percent%',
                                  style: detailStyle,
                                  maxLines: 1,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (compactAction)
                      Icon(Icons.chevron_right, color: palette.accentText)
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 90),
                        child: Text(
                          now.verb,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.accentText,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '隐藏继续阅读',
            onPressed: onDismiss,
            color: palette.muted,
            iconSize: 16,
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
            icon: const Icon(LucideIcons.x),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    if (palette.useExpressiveLayout(context)) {
      return _expressiveContinueRow(context, palette);
    }
    final tokens = AppStyleTokens.of(context);
    final minimal = tokens.isMinimal;
    final panelRadius = BorderRadius.circular(
      minimal ? 16 : tokens.panelRadius,
    );
    if (tokens.isClassic && !minimal) {
      return _ContinueStack(
        palette: palette,
        radius: panelRadius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: panelRadius,
          ),
          child: ClassicHomeContinueRow(
            now: now,
            onOpen: onOpen,
            onDismiss: onDismiss,
          ),
        ),
      );
    }
    final percent = (now.progress * 100).round();
    return _ContinueStack(
      palette: palette,
      radius: panelRadius,
      child: Container(
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: panelRadius,
          border: palette.eink
              ? Border.all(color: palette.ink, width: 1)
              : minimal
              ? Border.all(color: palette.line, width: 0.6)
              : null,
        ),
        child: Row(
          children: [
            Expanded(
              child: HomePressable(
                onTap: onOpen,
                borderRadius: panelRadius,
                semanticLabel: '${now.verb} ${now.item.title}',
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (tokens.showDecorativeCodes)
                        HomeCode('CONTINUE / ${now.detail}')
                      else
                        Text(
                          '${now.verb} · ${now.detail}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.25,
                            color: palette.muted,
                          ),
                        ),
                      const SizedBox(height: 5),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Flexible(
                            child: Text(
                              now.item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.25,
                                fontWeight: FontWeight.w700,
                                color: palette.ink,
                              ),
                            ),
                          ),
                          if (now.item.author.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                now.item.author,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 1.25,
                                  color: palette.muted,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 9),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(minimal ? 2 : 1),
                        child: LinearProgressIndicator(
                          value: now.progress,
                          minHeight: minimal ? 2.5 : 2,
                          backgroundColor: minimal
                              ? palette.soft
                              : palette.line,
                          valueColor: AlwaysStoppedAnimation(
                            minimal ? palette.accentText : palette.mark,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (percent > 0)
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: Text(
                  '$percent%',
                  style: homeCodeStyle(palette, size: 12, color: palette.ink)
                      .copyWith(
                        letterSpacing: 0,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                ),
              ),
            IconButton(
              onPressed: onDismiss,
              tooltip: '隐藏继续阅读',
              color: palette.muted,
              iconSize: 15,
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              icon: const Icon(LucideIcons.x),
            ),
          ],
        ),
      ),
    );
  }
}

/// 两张衬页收在上间距内。正文始终静止可点，换页时也不复制语义。
class _ContinueStack extends StatelessWidget {
  const _ContinueStack({
    required this.palette,
    required this.radius,
    required this.child,
  });

  final HomePalette palette;
  final BorderRadius radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final top = palette.isArchive ? 14.0 : 10.0;
    final front = Padding(
      padding: EdgeInsets.only(top: top),
      child: child,
    );
    final layered = !palette.eink && !MediaQuery.highContrastOf(context);
    Widget stack(double value) => Stack(
      children: [
        for (final layer in [2, 1])
          Positioned(
            top: top,
            left: layer * 12.0,
            right: layer * 12.0,
            height: 32,
            child: IgnorePointer(
              child: Transform.translate(
                offset: Offset(0, -4 * layer * value),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    color: Color.alphaBlend(
                      palette.accentFill.withValues(
                        alpha: layer == 1 ? .16 : .08,
                      ),
                      palette.canvas,
                    ),
                  ),
                ),
              ),
            ),
          ),
        front,
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: !layered
          ? front
          : !AppMotion.enabled(context)
          ? stack(1)
          : TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) => stack(value),
            ),
    );
  }
}
