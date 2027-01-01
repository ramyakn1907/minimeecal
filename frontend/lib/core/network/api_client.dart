import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../config/api_config.dart';

class ApiClient {
  static const Duration _timeout = Duration(seconds: 30);

  Uri _buildUri(String path, [Map<String, dynamic>? queryParams]) {
    final base = ApiConfig.baseUrl.endsWith('/')
        ? ApiConfig.baseUrl.substring(0, ApiConfig.baseUrl.length - 1)
        : ApiConfig.baseUrl;
    final fullUrl = '$base$path';

    if (queryParams != null && queryParams.isNotEmpty) {
      final strParams = queryParams.map((k, v) => MapEntry(k, v.toString()));
      return Uri.parse(fullUrl).replace(queryParameters: strParams);
    }
    return Uri.parse(fullUrl);
  }

  Map<String, String> _headers({String? token}) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  Future<dynamic> get(
    String path, {
    Map<String, dynamic>? queryParams,
    String? token,
  }) async {
    final uri = _buildUri(path, queryParams);
    final response = await http
        .get(uri, headers: _headers(token: token))
        .timeout(_timeout);
    return _handleResponse(response);
  }

  Future<dynamic> post(
    String path,
    dynamic body, {
    String? token,
  }) async {
    final uri = _buildUri(path);
    final encoded = body is String ? body : jsonEncode(body);
    final response = await http
        .post(uri, headers: _headers(token: token), body: encoded)
        .timeout(_timeout);
    return _handleResponse(response);
  }

  Future<dynamic> put(
    String path,
    dynamic body, {
    String? token,
  }) async {
    final uri = _buildUri(path);
    final encoded = body is String ? body : jsonEncode(body);
    final response = await http
        .put(uri, headers: _headers(token: token), body: encoded)
        .timeout(_timeout);
    return _handleResponse(response);
  }

  Future<dynamic> delete(
    String path, {
    String? token,
  }) async {
    final uri = _buildUri(path);
    final response = await http
        .delete(uri, headers: _headers(token: token))
        .timeout(_timeout);
    return _handleResponse(response);
  }

  dynamic _handleResponse(http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (response.body.isEmpty) return {};
      return jsonDecode(utf8.decode(response.bodyBytes));
    }
    String errorMessage = 'Request failed (${response.statusCode})';
    try {
      final errorJson = jsonDecode(utf8.decode(response.bodyBytes));
      if (errorJson is Map && errorJson.containsKey('detail')) {
        errorMessage = errorJson['detail'].toString();
      }
    } catch (_) {}
    throw Exception(errorMessage);
  }
}
