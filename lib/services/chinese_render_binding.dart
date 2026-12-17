import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'app_locale_service.dart';
import 'reader_content_config.dart';

/// Walks the Flutter render tree to convert [RenderParagraph] spans to
/// Traditional Chinese when [AppLocaleService.instance.isTraditionalChinese] is
/// active, and cleanly restores the original spans when switched back.
///
/// [RenderEditable] (editable text fields) is intentionally skipped so user
/// input, URLs, regular expressions, and API keys are never mutated.
class TraditionalChineseRenderConverter {
  TraditionalChineseRenderConverter._();

  static final TraditionalChineseRenderConverter instance =
      TraditionalChineseRenderConverter._();

  final Expando<InlineSpan> _convertedSpans = Expando<InlineSpan>(
    'tcConvertedSpan',
  );
  final Expando<InlineSpan> _originalSpans = Expando<InlineSpan>(
    'tcOriginalSpan',
  );

  bool _hasConvertedAny = false;

  bool get hasConvertedAny => _hasConvertedAny;

  /// Converts or restores all [RenderParagraph] nodes under [roots].
  /// Returns `true` if at least one [RenderParagraph] span was updated.
  bool syncRenderViews(Iterable<RenderObject> roots) {
    final isTraditional = AppLocaleService.instance.isTraditionalChinese;
    if (isTraditional) {
      if (!ReaderChineseConverter.isLoaded) return false;
      var changed = false;
      for (final root in roots) {
        if (_convertSubtree(root)) changed = true;
      }
      return changed;
    }

    if (!_hasConvertedAny) return false;
    var changed = false;
    for (final root in roots) {
      if (_restoreSubtree(root)) changed = true;
    }
    _hasConvertedAny = false;
    return changed;
  }

  /// Convenience wrapper for a single render tree root (used in tests).
  bool syncRenderTree(RenderObject root) => syncRenderViews([root]);

  bool _convertSubtree(RenderObject root) {
    var changed = false;
    void visit(RenderObject object) {
      if (!object.attached) return;
      if (object is RenderEditable) return;
      if (object is RenderParagraph) {
        final current = object.text;
        if (!identical(current, _convertedSpans[object])) {
          final converted = AppLocaleService.instance.convertSpan(current);
          if (!identical(converted, current)) {
            _originalSpans[object] = current;
            _convertedSpans[object] = converted;
            object.text = converted;
            _hasConvertedAny = true;
            changed = true;
          } else {
            _originalSpans[object] = null;
            _convertedSpans[object] = current;
          }
        }
      }
      object.visitChildren(visit);
    }

    visit(root);
    return changed;
  }

  bool _restoreSubtree(RenderObject root) {
    var changed = false;
    void visit(RenderObject object) {
      if (!object.attached) return;
      if (object is RenderEditable) return;
      if (object is RenderParagraph) {
        if (identical(object.text, _convertedSpans[object])) {
          final original = _originalSpans[object];
          if (original != null) {
            object.text = original;
            changed = true;
          }
        }
        _originalSpans[object] = null;
        _convertedSpans[object] = null;
      }
      object.visitChildren(visit);
    }

    visit(root);
    return changed;
  }
}

/// Root [PipelineOwner] that converts/restores [RenderParagraph] spans both
/// before the initial layout pass and immediately after layout (to catch
/// lazily-built [SliverList] / [LayoutBuilder] children before paint).
final class _TraditionalChineseRootPipelineOwner extends PipelineOwner {
  _TraditionalChineseRootPipelineOwner(this._syncRenderViews)
    : super(onSemanticsUpdate: _onSemanticsUpdate);

  final bool Function() _syncRenderViews;

  @override
  void flushLayout() {
    _syncRenderViews();
    super.flushLayout();
    if (_syncRenderViews()) {
      super.flushLayout();
    }
  }

  static void _onSemanticsUpdate(ui.SemanticsUpdate _) {
    assert(false);
  }
}

/// Production [WidgetsFlutterBinding] that runs
/// [TraditionalChineseRenderConverter] inside the layout phase before paint so
/// static, rebuilt, and lazily-built UI renders in Traditional Chinese on the
/// very first frame without flicker.
class AppWidgetsFlutterBinding extends WidgetsFlutterBinding {
  static WidgetsBinding ensureInitialized() {
    try {
      return WidgetsBinding.instance;
    } catch (_) {
      AppWidgetsFlutterBinding();
      return WidgetsBinding.instance;
    }
  }

  @override
  PipelineOwner createRootPipelineOwner() {
    return _TraditionalChineseRootPipelineOwner(
      () => TraditionalChineseRenderConverter.instance.syncRenderViews(
        renderViews,
      ),
    );
  }
}
