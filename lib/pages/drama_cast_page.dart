import 'package:flutter_lucide/flutter_lucide.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/drama_browse.dart';
import 'package:material_ui/material_ui.dart';
import '../widgets/drama_artwork.dart';
import '../widgets/home/home_design.dart';
import '../models/drama_cast_index.dart';
import '../models/series_detail.dart';
import '../services/api_client.dart';
import '../services/backend_transport.dart';
import '../services/drama_feature_preferences.dart';
import 'series_detail_page.dart';

class DramaCastPage extends StatefulWidget {
  const DramaCastPage({super.key, this.person});
  final CastMember? person;

  static void open(BuildContext context, [CastMember? actor]) {
    if (!DramaFeaturePreferences.visible) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => DramaCastPage(person: actor)),
    );
  }

  @override
  State<DramaCastPage> createState() => _DramaCastPageState();
}

class _DramaCastPageState extends State<DramaCastPage> {
  final _request = BackendRequest();
  final _index = DramaCastIndex.session;
  final _candidates = DramaCastCandidates();
  bool _loading = false;
  String? _notice;
  @override
  void dispose() {
    _request.cancel();
    super.dispose();
  }

  Future<void> _find(CastMember actor) async {
    if (_loading || !DramaFeaturePreferences.visible) return;
    setState(() {
      _loading = true;
      _notice = null;
    });
    final api = ApiClient.instance;
    final before = _index.works(actor).map((w) => w.id).toSet();
    try {
      await api.withCancellation(_request, () async {
        final tabs = await api.searchTabs(actor.actor, tabType: 11);
        final ids = {
          for (final tab in tabs)
            for (final item in tab.items)
              if (item.isLiveActionDrama) item.seriesId ?? item.id,
        }..removeAll(before);
        if (!mounted || !DramaFeaturePreferences.visible) return;
        await _candidates.check(ids, api.seriesDetailBatch);
      });
      if (!mounted) return;
      final found = _index
          .works(actor)
          .where((w) => !before.contains(w.id))
          .length;
      _notice = found == 0 ? '本次未找到更多可核实的作品' : '新增 $found 部作品';
    } catch (_) {
      _notice = '查询失败，请稍后重试';
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final person = widget.person;
    final p = HomePalette.of(context);
    return DramaBrowsePage(
      title: person == null ? '演员榜' : '演员主页',
      action: person == null
          ? null
          : DramaAction(
              '演员榜',
              LucideIcons.trophy,
              () => DramaCastPage.open(context),
            ),
      body: person == null ? _ranking(p) : _profile(person, p),
    );
  }

  Widget _ranking(HomePalette p) {
    final ranking = _index.ranking;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
      itemCount: ranking.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Text(
              ranking.isEmpty ? '暂无演员资料' : '按本次使用中已加载的参演作品数排序，同一部剧只计一次。',
              style: TextStyle(color: p.muted),
            ),
          );
        }
        final row = ranking[i - 1];
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            vertical: 5,
            horizontal: 6,
          ),
          leading: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 40,
                child: Text(
                  i.toString().padLeft(2, '0'),
                  style: TextStyle(
                    fontSize: 17,
                    fontFamily: 'Home Mono',
                    color: i <= 3 ? p.accentText : p.muted,
                  ),
                ),
              ),
              DramaPortrait(
                url: row.actor.avatar,
                initial: row.actor.initial,
                size: 44,
              ),
            ],
          ),
          title: Text(
            row.actor.actor,
            style: TextStyle(fontWeight: FontWeight.w600, color: p.ink),
          ),
          trailing: Text('${row.count} 部', style: TextStyle(color: p.muted)),
          onTap: () => DramaCastPage.open(context, row.actor),
        );
      },
    );
  }

  Widget _profile(CastMember person, HomePalette p) {
    final works = _index.works(person);
    final verified = DramaCastIndex.identifiable(person);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      itemCount: verified ? works.length + 2 : 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SurfacePanel(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        DramaPortrait(
                          url: person.avatar,
                          initial: person.initial,
                          size: 60,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                person.actor.isEmpty ? '演职人员' : person.actor,
                                style: TextStyle(
                                  color: p.ink,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w600,
                                  height: 1.35,
                                ),
                              ),
                              if (person.role.isNotEmpty) ...[
                                const SizedBox(height: 5),
                                Text(
                                  '饰演 ${person.role}',
                                  style: TextStyle(
                                    color: p.muted,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (person.intro.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        person.intro,
                        style: TextStyle(
                          color: p.muted,
                          fontSize: 13,
                          height: 1.6,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (!verified)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    '暂无可核实的演员编号，无法关联其他作品。',
                    style: TextStyle(color: p.muted),
                  ),
                )
              else
                DramaGroupTitle(
                  '参演作品',
                  caption: '${works.length} 部',
                  action: person.actor.isEmpty
                      ? null
                      : DramaAction(
                          _loading ? '正在核对演员…' : '搜索更多作品',
                          LucideIcons.search,
                          _loading ? null : () => _find(person),
                        ),
                ),
            ],
          );
        }
        if (i == works.length + 1) {
          return Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              _notice ?? '仅显示演员编号一致的已加载作品',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: p.muted, height: 1.6),
            ),
          );
        }
        final work = works[i - 1];
        final detail = work.detail;
        final role = work.member.role;
        return DramaListRow(
          key: ValueKey(work.id),
          first: i == 1,
          last: i == works.length,
          id: work.id,
          title: detail.title,
          cover: detail.cover,
          subtitle: [
            role.isEmpty ? '参演' : '饰 $role',
            if (detail.episodeCount > 0) '共 ${detail.episodeCount} 集',
          ].join('  ·  '),
          onTap: () {
            if (!DramaFeaturePreferences.visible) return;
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SeriesDetailPage(
                  seriesId: work.id,
                  title: detail.title,
                  cover: detail.cover,
                ),
              ),
            );
          },
        );
      },
    );
  }
}
