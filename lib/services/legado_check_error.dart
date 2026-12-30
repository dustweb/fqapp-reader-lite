import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/legado_book_source.dart';
import 'legado_http_client.dart';
import 'legado_webview_client.dart';

// js_interpreter rejects a host call with a string that includes the request
// URL and a Dart stack trace. Recognize the callback's exception type only.
final _hostNetworkError = RegExp(
  r'Error in onMessage callback for channel "legado_\w+": '
  r'(ClientException|HttpException|SocketException|TimeoutException|'
  r'HandshakeException|TlsException|CertificateException)\b',
);

({LegadoCheckIssue issue, String message})? _scriptRequestError(String reason) {
  final match = _hostNetworkError.firstMatch(reason);
  if (match == null) return null;
  if (reason.startsWith(': Request aborted by `abortTrigger`', match.end)) {
    return (issue: LegadoCheckIssue.cancelled, message: '请求已取消');
  }
  final message = switch (match[1]) {
    'TimeoutException' => '书源脚本请求超时，请稍后重试',
    'HandshakeException' ||
    'TlsException' ||
    'CertificateException' => '书源脚本安全连接失败，请检查站点证书或网络',
    _ => '书源脚本请求失败，请检查网络或稍后重试',
  };
  return (issue: LegadoCheckIssue.network, message: message);
}

/// A refused request, an unavailable site or an interactive challenge gives
/// no evidence about whether the source's extraction rules still work.
LegadoCheckIssue classifyLegadoCheckError(Object error) {
  switch (error) {
    case LegadoWebViewUnavailableException(cancelled: true):
    case http.RequestAbortedException():
      return LegadoCheckIssue.cancelled;
    case LegadoWebViewUnavailableException():
    case LegadoHttpStatusError(statusCode: 401):
      return LegadoCheckIssue.verification;
    case LegadoHttpStatusError():
    case TimeoutException():
    case IOException():
    case http.ClientException():
      return LegadoCheckIssue.network;
  }
  // Script errors can wrap a host exception or request input explicitly.
  final reason = error is StateError ? error.message : error.toString();
  final wrapped = _scriptRequestError(reason);
  if (wrapped != null) return wrapped.issue;
  if (reason.contains('已禁用或移除') ||
      reason.contains('登录状态已清除') ||
      reason.contains('用户取消了 WebView')) {
    return LegadoCheckIssue.cancelled;
  }
  if (reason.contains('请先登录') ||
      reason.contains('需要登录') ||
      reason.contains('人机验证') ||
      reason.contains('getVerificationCode')) {
    return LegadoCheckIssue.verification;
  }
  if (reason.contains('失败（HTTP ') ||
      reason.contains('SocketException') ||
      reason.contains('HandshakeException') ||
      reason.contains('TimeoutException')) {
    return LegadoCheckIssue.network;
  }
  return LegadoCheckIssue.rule;
}

String legadoCheckErrorMessage(Object error) {
  final reason = switch (error) {
    TimeoutException() => '请求超时，请稍后重试',
    TlsException() => '安全连接失败，请检查站点证书或网络',
    http.ClientException(:final message) => message,
    StateError(:final message) => message,
    _ => error.toString(),
  };
  return _scriptRequestError(reason)?.message ?? reason;
}
