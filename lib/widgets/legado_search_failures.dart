import 'package:material_ui/material_ui.dart';

import '../services/aggregated_novel_search.dart';
import '../services/legado_source_store.dart';

String? _failureHost(NovelSearchTarget? target) {
  final id = target?.id;
  if (id == null || target?.provider != NovelSearchProvider.legado) return null;
  return legadoSourceHost(id);
}

/// Distinguish sources with the same display name without exposing URL paths.
String? legadoSourceHost(String id) {
  final host = Uri.tryParse(id)?.host;
  if (host != null && host.isNotEmpty) return host;
  // A locally retained sibling uses an opaque ID instead of a URL.
  final source = LegadoSourceStore.instance.findByUrl(id);
  return source == null ? null : Uri.tryParse(source.bookSourceUrl)?.host;
}

/// Keep the provider and source ID on the selected failure. Two sources may
/// have the same name, and a catalogue failure may have no source ID.
Future<AggregatedNovelSearchFailure?> showNovelSearchFailures(
  BuildContext context,
  List<AggregatedNovelSearchFailure> failures,
) => showModalBottomSheet<AggregatedNovelSearchFailure>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (context) => SafeArea(
    top: false,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text('搜索失败的来源（${failures.length}）'),
            trailing: IconButton(
              tooltip: '关闭',
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: failures.length,
              itemBuilder: (context, index) {
                final failure = failures[index];
                final target = failure.target;
                final host = _failureHost(target);
                final showHost = host != null && host.isNotEmpty;
                return ListTile(
                  title: Text(failure.sourceLabel),
                  subtitle: Text(
                    [if (showHost) host, failure.message].join('\n'),
                  ),
                  trailing: target == null
                      ? null
                      : IconButton(
                          tooltip:
                              '重试${failure.sourceLabel}${showHost ? "（$host）" : ""}',
                          onPressed: () => Navigator.pop(context, failure),
                          icon: const Icon(Icons.refresh),
                        ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  ),
);
