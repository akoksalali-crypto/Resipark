import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'config.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;
  ApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

/// Backend REST istemcisi.
class ApiClient {
  final http.Client _client = http.Client();
  static const _timeout = Duration(seconds: 15);

  String? adminToken;
  void Function()? onUnauthorized;

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    final q = <String, String>{};
    query?.forEach((k, v) {
      if (v != null && '$v'.isNotEmpty) q[k] = '$v';
    });
    final base = Uri.parse('${AppConfig.apiBase}$path');
    return q.isEmpty ? base : base.replace(queryParameters: q);
  }

  Map<String, String> _headers({bool json = false}) => {
        if (json) 'Content-Type': 'application/json; charset=utf-8',
        if (adminToken != null && adminToken!.isNotEmpty) 'X-Admin-Token': adminToken!,
      };

  dynamic _decode(http.Response res) {
    final body = res.bodyBytes.isEmpty ? '' : utf8.decode(res.bodyBytes);
    dynamic data;
    try {
      data = body.isEmpty ? null : jsonDecode(body);
    } catch (_) {
      data = body;
    }
    if (res.statusCode == 401 && adminToken != null) {
      adminToken = null;
      onUnauthorized?.call();
    }
    if (res.statusCode >= 400) {
      var msg = 'HTTP ${res.statusCode}';
      if (data is Map && data['detail'] != null) {
        final d = data['detail'];
        if (d is String) {
          msg = d;
        } else if (d is List) {
          msg = d
              .map((e) => e is Map ? (e['msg'] ?? e.toString()) : e.toString())
              .join('\n');
        } else {
          msg = d.toString();
        }
      } else if (data is String && data.isNotEmpty) {
        msg = data;
      }
      throw ApiException(res.statusCode, msg);
    }
    return data;
  }

  Future<T> _guard<T>(Future<T> Function() fn, [Duration? timeout]) async {
    try {
      return await fn().timeout(timeout ?? _timeout);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException(0, 'Backend yanıt vermedi (zaman aşımı).');
    } catch (e) {
      throw ApiException(0, 'Backend bağlantı hatası: $e');
    }
  }

  Future<dynamic> get(String path, {Map<String, dynamic>? query}) =>
      _guard(() async => _decode(await _client.get(_uri(path, query), headers: _headers())));

  Future<dynamic> post(String path, [Object? body, Duration? timeout]) => _guard(
      () async => _decode(
          await _client.post(_uri(path), headers: _headers(json: true), body: jsonEncode(body ?? {}))),
      timeout);

  Future<dynamic> put(String path, [Object? body]) => _guard(() async => _decode(
      await _client.put(_uri(path), headers: _headers(json: true), body: jsonEncode(body ?? {}))));

  Future<dynamic> patch(String path, [Object? body]) => _guard(() async => _decode(
      await _client.patch(_uri(path), headers: _headers(json: true), body: jsonEncode(body ?? {}))));

  Future<dynamic> delete(String path) =>
      _guard(() async => _decode(await _client.delete(_uri(path), headers: _headers())));

  /// Kamera anlık görüntüsü (204 ise null).
  Future<Uint8List?> getBytes(String path) async {
    try {
      final res = await _client.get(_uri(path)).timeout(const Duration(seconds: 4));
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) return res.bodyBytes;
    } catch (_) {}
    return null;
  }

  /// Kimlik doğrulamalı dosya indirme (CSV / yedek).
  Future<Uint8List> downloadBytes(String path, {Map<String, dynamic>? query}) =>
      _guard(() async {
        final res = await _client.get(_uri(path, query), headers: _headers());
        if (res.statusCode >= 400) {
          _decode(res);
        }
        return res.bodyBytes;
      });
}
