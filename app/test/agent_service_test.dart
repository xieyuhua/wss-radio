import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wss_radio/services/agent_service.dart';

/// Returns a canned JSON body for every request, recording the last path and
/// query so tests can assert the client builds the right URL.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.body, {this.statusCode = 200});
  final String body;
  final int statusCode;
  String lastPath = '';
  Map<String, dynamic> lastQuery = {};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastPath = options.path;
    lastQuery = Map<String, dynamic>.from(options.queryParameters);
    return ResponseBody.fromString(
      body,
      statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

AgentService _svcWith(_FakeAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: 'http://test'));
  dio.httpClientAdapter = adapter;
  final svc = AgentService(dio)..token = 't';
  return svc;
}

void main() {
  test('sessions parses paging fields and sends offset', () async {
    final adapter = _FakeAdapter(jsonEncode({
      'items': [
        {'id': 1, 'title': 'a'},
      ],
      'has_more': true,
      'next_offset': 20,
    }));
    final page = await _svcWith(adapter).sessions(offset: 20);
    expect(page.items.length, 1);
    expect(page.hasMore, isTrue);
    expect(page.nextOffset, 20);
    expect(adapter.lastQuery['offset'], 20);
    expect(adapter.lastQuery.containsKey('offset'), isTrue);
  });

  test('sessions omits offset on the first page', () async {
    final adapter = _FakeAdapter(jsonEncode({'items': <dynamic>[], 'next_offset': 0}));
    final page = await _svcWith(adapter).sessions();
    expect(page.items, isEmpty);
    expect(page.hasMore, isFalse);
    expect(adapter.lastQuery.containsKey('offset'), isFalse);
  });

  test('messages parses has_more and next_before_id', () async {
    final adapter = _FakeAdapter(jsonEncode({
      'messages': [
        {'id': 9, 'role': 'user', 'content': 'hi'},
      ],
      'has_more': true,
      'next_before_id': 5,
    }));
    final page = await _svcWith(adapter).messages(1, beforeId: 9);
    expect(page.messages.length, 1);
    expect(page.hasMore, isTrue);
    expect(page.nextBeforeId, 5);
    expect(adapter.lastQuery['before_id'], 9);
  });

  test('remoteModels returns [] on upstream error instead of throwing', () async {
    final adapter = _FakeAdapter('oops', statusCode: 502);
    final names = await _svcWith(adapter).remoteModels();
    expect(names, isEmpty);
  });

  test('remoteModels parses the item list', () async {
    final adapter = _FakeAdapter(jsonEncode({
      'items': ['m-a', 'm-b'],
    }));
    final names = await _svcWith(adapter).remoteModels();
    expect(names, ['m-a', 'm-b']);
    expect(adapter.lastPath, '/api/agent/models/remote');
  });
}
