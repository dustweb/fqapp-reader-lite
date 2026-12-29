import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';

/// During a network interruption the list stays visible, but the interrupted
/// pass must resume before another one can replace its cursor.
class MissingTextChapters extends StatelessWidget {
  const MissingTextChapters({
    super.key,
    required this.chapters,
    this.fetchErrors = const {},
    this.onRetry,
    this.onRetryAll,
  });

  final List<Chapter> chapters;
  final Map<String, String> fetchErrors;
  final ValueChanged<Chapter>? onRetry;
  final VoidCallback? onRetryAll;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ExpansionTile(
          key: const PageStorageKey('missing-text-expanded'),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: EdgeInsets.zero,
          title: Text(
            '查看缺失章节（${chapters.length}）',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 192),
              child: ListView.builder(
                key: const PageStorageKey('missing-text-scroll'),
                shrinkWrap: true,
                primary: false,
                padding: EdgeInsets.zero,
                itemCount: chapters.length,
                itemBuilder: (context, index) {
                  final chapter = chapters[index];
                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(chapter.title),
                            if (fetchErrors.isNotEmpty)
                              Text(
                                fetchErrors[chapter.itemId] ?? '正文为空',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                      if (onRetry != null)
                        TextButton(
                          key: ValueKey('retry-missing-text-${chapter.itemId}'),
                          onPressed: () => onRetry!(chapter),
                          child: const Text('补下载'),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
        if (onRetryAll != null)
          OutlinedButton(onPressed: onRetryAll, child: const Text('补下载缺章')),
      ],
    ),
  );
}
