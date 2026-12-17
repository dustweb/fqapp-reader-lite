import 'package:material_ui/material_ui.dart';

import '../services/cached_library.dart';
import 'library_cached_view.dart';

/// Unified inventory for offline novels, audio and video downloads.
class CachedLibraryPage extends StatefulWidget {
  const CachedLibraryPage({super.key, this.library});

  final CachedLibrary? library;

  @override
  State<CachedLibraryPage> createState() => _CachedLibraryPageState();
}

class _CachedLibraryPageState extends State<CachedLibraryPage> {
  late final CachedLibrary _library = widget.library ?? CachedLibrary();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('离线缓存')),
    body: LibraryCachedView(library: _library),
  );
}
