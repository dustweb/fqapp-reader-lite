import 'package:material_ui/material_ui.dart';

import '../services/legado_source_store.dart';

/// Take one snapshot when opened. A search progress update never builds a
/// menu item for each installed source.
class LegadoSearchScopeButton extends StatelessWidget {
  const LegadoSearchScopeButton({
    super.key,
    required this.child,
    required this.current,
    required this.onSelected,
  });

  final Widget child;
  final String current;
  final ValueChanged<String> onSelected;

  Future<void> _open(BuildContext context) async {
    FocusScope.of(context).unfocus();
    final store = LegadoSourceStore.instance;
    final options = <({String value, String label, String domain})>[
      (value: 'all', label: '聚合搜索', domain: ''),
      (value: 'fanqie', label: '番茄', domain: ''),
      (value: 'shuqi', label: '书旗', domain: ''),
      for (final group in store.allGroups)
        (value: 'group:$group', label: '分组 · $group', domain: ''),
      for (final source in store.enabledSources)
        if (source.bookSourceType == 0 && source.supportsSearch)
          (
            value: 'source:${source.sourceId}',
            label: source.bookSourceName,
            domain: Uri.tryParse(source.bookSourceUrl)?.host ?? '',
          ),
    ];
    var visible = options;
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          top: false,
          child: FractionallySizedBox(
            heightFactor: .8,
            child: StatefulBuilder(
              builder: (context, setSheetState) => Column(
                children: [
                  if (options.length > 10)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                      child: TextField(
                        decoration: const InputDecoration(
                          hintText: '搜索书源、分组或域名',
                          prefixIcon: Icon(Icons.search),
                        ),
                        onChanged: (text) {
                          final query = text.trim().toLowerCase();
                          setSheetState(() {
                            visible = query.isEmpty
                                ? options
                                : options
                                      .where(
                                        (option) =>
                                            option.label.toLowerCase().contains(
                                              query,
                                            ) ||
                                            option.domain.contains(query),
                                      )
                                      .toList(growable: false);
                          });
                        },
                      ),
                    )
                  else
                    const ListTile(title: Text('选择搜索范围')),
                  Expanded(
                    child: visible.isEmpty
                        ? const Center(child: Text('没有符合条件的书源或分组'))
                        : ListView.builder(
                            key: ObjectKey(visible),
                            itemCount: visible.length,
                            itemBuilder: (context, index) {
                              final option = visible[index];
                              final active = option.value == current;
                              return ListTile(
                                title: Text(option.label),
                                subtitle: option.domain.isEmpty
                                    ? null
                                    : Text(option.domain),
                                selected: active,
                                trailing: active
                                    ? const Icon(Icons.check)
                                    : null,
                                onTap: () =>
                                    Navigator.pop(context, option.value),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (context.mounted && selected != null) onSelected(selected);
  }

  @override
  Widget build(BuildContext context) => Tooltip(
    message: '选择搜索范围',
    child: InkWell(onTap: () => _open(context), child: child),
  );
}
