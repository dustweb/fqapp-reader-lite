import 'package:fqapp/models/series_detail.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/drama_contract.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('详情字段检查不受书籍数据排列顺序影响', () {
    final payload = <String, dynamic>{
      'code': 0,
      'data': {
        'book-id': {
          'book_info': {'book_id': '44', 'book_name': '原著'},
        },
        'another': {
          'series_id_str': '13',
          'series_title': '其他',
          'celebrities': false,
        },
        'video-id': {'series_id_str': '22', 'series_title': '作品'},
      },
    };
    expect(
      SeriesDetail.fromPayload(payload, requestedSeriesId: '22').title,
      '作品',
    );
    expect(
      dramaDrift(DramaEndpoint.detail, payload, requestedSeriesId: '22'),
      isNull,
    );
  });

  test('optional fields and empty lists remain valid', () {
    expect(
      dramaDrift(DramaEndpoint.video, {'main_url': 'https://example.test'}),
      isNull,
    );
    expect(
      dramaDrift(DramaEndpoint.detail, {
        'data': {
          '123': {
            'video_data': {'series_title': '剧'},
          },
        },
      }),
      isNull,
    );
    for (final e in [
      DramaEndpoint.comments,
      DramaEndpoint.danmaku,
      DramaEndpoint.hotComments,
    ]) {
      expect(
        dramaDrift(e, {
          'data': {'data_list': []},
        }),
        isNull,
      );
      expect(
        dramaDrift(e, {
          'data': {
            'data_list': {'private': 'token'},
          },
        }),
        '${e.name} data_list=map',
      );
    }
  });
  test('drift only contains constant keys and types', () {
    expect(
      dramaDrift(DramaEndpoint.video, {
        'main_url': 'private',
        'variants': 'secret',
      }),
      'video variants=string',
    );
    expect(
      dramaDrift(DramaEndpoint.detail, {
        'data': {
          'private': {'series_title': 'title', 'celebrities': 'secret'},
        },
      }),
      'detail celebrities=string',
    );
  });
  test('malformed and HTTP responses have distinct categories', () async {
    for (final (status, failure) in [
      (200, ApiFailure.malformed),
      (429, ApiFailure.limited),
      (403, ApiFailure.denied),
      (404, ApiFailure.missing),
      (503, ApiFailure.server),
    ]) {
      final client = MockClient((_) async => http.Response('private', status));
      addTearDown(client.close);
      final api = ApiClient(client: client, baseUrl: 'http://localhost:9000');
      await expectLater(
        api.content('x', tab: '短剧'),
        throwsA(
          isA<ApiException>().having((e) => e.failure, 'category', failure),
        ),
      );
    }
  });
}
