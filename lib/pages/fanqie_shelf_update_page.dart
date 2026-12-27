import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/backend_transport.dart';
import '../services/fanqie_history_import_service.dart';
import '../services/fanqie_library_capture_service.dart';
import '../services/shelf_store.dart';
import '../widgets/home/home_design.dart';

class FanqieShelfUpdatePage extends StatefulWidget {
  const FanqieShelfUpdatePage({super.key, this.collector});

  final FanqieLibraryCaptureService? collector;

  @override
  State<FanqieShelfUpdatePage> createState() => _FanqieShelfUpdatePageState();
}

class _FanqieShelfUpdatePageState extends State<FanqieShelfUpdatePage> {
  final _selected = <String>{};
  BackendRequest? _request;
  bool _saving = false;
  String _status = '等待在番茄官方页面登录';
  ({int total, List<MediaItem> missing})? _preview;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_read());
    });
  }

  void _cancel() {
    final request = _request;
    if (request == null) return;
    _request = null;
    request.cancel();
    unawaited(FanqieHistoryImportService().cancelLogin());
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  Future<void> _read() async {
    final request = BackendRequest();
    final store = ShelfStore.instance;
    setState(() {
      _request = request;
      _status = '等待在番茄官方页面登录';
      _selected.clear();
      _preview = null;
    });
    try {
      if (!store.isReady) throw StateError('书架尚未就绪');
      final result = await (widget.collector ?? FanqieLibraryCaptureService())
          .additions(
            request,
            (message) {
              if (mounted && !request.isCancelled) {
                setState(() => _status = message);
              }
            },
            contains: (id) => store.contains('book', id),
            dark: Theme.of(context).brightness == Brightness.dark,
            eink: HomePalette.of(context).eink,
          );
      if (!mounted || request.isCancelled) return;
      _preview = result;
      _status = result == null ? '已取消读取，本机书架未改动' : '';
    } catch (_) {
      if (!mounted || request.isCancelled) return;
      _status = '未能完整核对番茄书架，请检查网络和登录状态后重试。本机书架未改动。';
    } finally {
      if (mounted && _request == request) setState(() => _request = null);
    }
  }

  Future<void> _save() async {
    if (_saving || _selected.isEmpty) return;
    setState(() => _saving = true);
    try {
      final count = await ShelfStore.instance.addMissingFanqie(
        _preview!.missing.where((book) => _selected.contains(book.id)),
      );
      if (mounted) Navigator.pop(context, count);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('添加未完成，请重试。已有收藏会自动跳过。')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text('更新番茄书架', style: Theme.of(context).textTheme.titleLarge),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: preview == null || preview.missing.isEmpty
                  ? _message(preview?.total)
                  : _choices(preview.missing, preview.total),
            ),
          ),
        ),
      ),
    );
  }

  Widget _message(int? total) {
    final busy = _request != null;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy) const LinearProgressIndicator(),
          if (total != null)
            Icon(
              Icons.check_circle_outline,
              size: 40,
              color: Theme.of(context).colorScheme.primary,
            ),
          const SizedBox(height: 16),
          Text(switch (total) {
            null => _status,
            0 => '番茄书架中暂无小说',
            _ => '番茄书架中的 $total 本小说均已收藏',
          }, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          if (busy || total != null)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(busy ? '取消读取' : '完成'),
            )
          else
            TextButton(onPressed: _read, child: const Text('重新读取')),
        ],
      ),
    );
  }

  Widget _choices(List<MediaItem> books, int total) {
    final theme = Theme.of(context);
    final all = _selected.length == books.length;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('本机未收藏 ${books.length} 本', style: theme.textTheme.titleLarge),
          const SizedBox(height: 6),
          Text('番茄书架共 $total 本小说，本机已有 ${total - books.length} 本。'),
          const SizedBox(height: 8),
          Text(
            '可能包含曾从本机移除的书。只添加勾选的小说，保留原有收藏、分组和阅读进度。',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            itemCount: books.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) return header;
              final book = books[index - 1];
              return CheckboxListTile(
                key: ValueKey(book.id),
                controlAffinity: ListTileControlAffinity.leading,
                value: _selected.contains(book.id),
                title: Text(
                  book.title,
                  style: theme.textTheme.titleMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  book.author.isEmpty || book.title == '未知作品'
                      ? '作品 ID  ${book.id}'
                      : book.author,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                        if (value == true) {
                          _selected.add(book.id);
                        } else {
                          _selected.remove(book.id);
                        }
                      }),
              );
            },
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                        if (all) {
                          _selected.clear();
                        } else {
                          _selected.addAll(books.map((book) => book.id));
                        }
                      }),
                child: Text(all ? '取消全选' : '全选'),
              ),
              Flexible(
                child: FilledButton(
                  onPressed: _saving || _selected.isEmpty ? null : _save,
                  child: Text(_saving ? '正在添加…' : '添加所选（${_selected.length}）'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
