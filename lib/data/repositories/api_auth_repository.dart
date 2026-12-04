import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../../core/config.dart';
import '../../core/constants.dart';
import '../../core/errors/exceptions.dart';
import '../models/user.dart';
import 'auth_repository.dart';

abstract interface class AuthTokenStore {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> delete();
}

class SecureAuthTokenStore implements AuthTokenStore {
  SecureAuthTokenStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() async {
    try {
      return await _storage.read(key: AppConstants.authTokenKey);
    } on PlatformException {
      throw const AuthException(
        'Could not access your saved sign-in. Please try again.',
        'AUTH_STORAGE_ERROR',
      );
    }
  }

  @override
  Future<void> write(String token) async {
    try {
      await _storage.write(key: AppConstants.authTokenKey, value: token);
    } on PlatformException {
      throw const AuthException(
        'Could not securely save your sign-in. Please try again.',
        'AUTH_STORAGE_ERROR',
      );
    }
  }

  @override
  Future<void> delete() async {
    try {
      await _storage.delete(key: AppConstants.authTokenKey);
    } on PlatformException {
      throw const AuthException(
        'Could not clear your saved sign-in. Please try again.',
        'AUTH_STORAGE_ERROR',
      );
    }
  }
}

class ApiAuthRepository implements AuthRepository {
  ApiAuthRepository({
    http.Client? client,
    AuthTokenStore? tokenStore,
    String? baseUrl,
  }) : _client = client ?? http.Client(),
       _tokenStore = tokenStore ?? SecureAuthTokenStore(),
       _baseUrl = (baseUrl ?? AppConfig.apiBaseUrl).replaceFirst(
         RegExp(r'/$'),
         '',
       );

  static const _requestTimeout = Duration(seconds: 15);

  final http.Client _client;
  final AuthTokenStore _tokenStore;
  final String _baseUrl;
  DateTime? _loginRetryAllowedAt;

  @override
  Future<User?> login({required String email, required String password}) async {
    final retryAllowedAt = _loginRetryAllowedAt;
    if (retryAllowedAt != null && DateTime.now().isBefore(retryAllowedAt)) {
      final seconds = retryAllowedAt.difference(DateTime.now()).inSeconds + 1;
      throw AuthException(
        'Too many sign-in attempts. Please wait $seconds seconds and try again.',
        'RATE_LIMITED',
      );
    }

    final response = await _send(
      () => _client
          .post(
            _uri('/auth/login'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email.trim(), 'password': password}),
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 429) {
      _loginRetryAllowedAt = _retryTime(response.headers['retry-after']);
      throw _loginError(response);
    }
    if (response.statusCode != 200) {
      throw _loginError(response);
    }

    final payload = _decodeObject(response);
    if (payload['token_type'] != 'bearer' ||
        payload['access_token'] is! String ||
        (payload['access_token'] as String).isEmpty ||
        payload['user'] is! Map<String, dynamic>) {
      throw const AuthException(
        'The sign-in response was not valid. Please try again.',
        'AUTH_RESPONSE_INVALID',
      );
    }

    final user = _parseUser(payload['user'] as Map<String, dynamic>);
    if (user.role != 'EMPLOYEE') {
      throw const AuthException(
        'This app is for employee accounts only.',
        'AUTH_ROLE_NOT_ALLOWED',
      );
    }
    if (!user.isActive) {
      throw const AuthException(
        'This account is inactive. Please contact Human Resources.',
        'AUTH_ACCOUNT_INACTIVE',
      );
    }

    await _tokenStore.write(payload['access_token'] as String);
    _loginRetryAllowedAt = null;
    return user;
  }

  @override
  Future<User?> getCurrentUser() async {
    final token = await _tokenStore.read();
    if (token == null || token.isEmpty) return null;

    final response = await _send(
      () => _client
          .get(_uri('/auth/me'), headers: _bearerHeaders(token))
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 401) {
      await _tokenStore.delete();
      return null;
    }
    if (response.statusCode != 200) {
      throw _responseError(response);
    }

    final user = _parseUser(_decodeObject(response));
    if (user.role != 'EMPLOYEE' || !user.isActive) {
      await _tokenStore.delete();
      return null;
    }
    return user;
  }

  @override
  Future<void> logout() async {
    final token = await _tokenStore.read();
    if (token == null || token.isEmpty) return;

    final response = await _send(
      () => _client
          .post(_uri('/auth/logout'), headers: _bearerHeaders(token))
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 204 || response.statusCode == 401) {
      await _tokenStore.delete();
      return;
    }
    throw _responseError(response);
  }

  @override
  Future<bool> isAuthenticated() async {
    final token = await _tokenStore.read();
    return token != null && token.isNotEmpty;
  }

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  Map<String, String> _bearerHeaders(String token) => {
    'Authorization': 'Bearer $token',
  };

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request();
    } on TimeoutException {
      throw const NetworkException(
        'The sign-in service took too long to respond. Please try again.',
        'NETWORK_TIMEOUT',
      );
    } on SocketException {
      throw const NetworkException(
        'Could not connect to the sign-in service. Check your internet connection.',
        'NETWORK_UNAVAILABLE',
      );
    } on http.ClientException {
      throw const NetworkException(
        'Could not connect to the sign-in service. Check your internet connection.',
        'NETWORK_UNAVAILABLE',
      );
    }
  }

  AuthException _loginError(http.Response response) {
    final code = _errorCode(response);
    final message = switch (code) {
      'AUTH_INVALID_CREDENTIALS' =>
        'Invalid email or password. Please try again.',
      'AUTH_ACCOUNT_INACTIVE' =>
        'This account is inactive. Please contact Human Resources.',
      'RATE_LIMITED' => _rateLimitedMessage(response),
      _ when response.statusCode == 401 =>
        'Invalid email or password. Please try again.',
      _ => 'We could not sign you in. Please try again later.',
    };
    return AuthException(message, code);
  }

  AppException _responseError(http.Response response) {
    final code = _errorCode(response);
    final message = switch (code) {
      'AUTH_TOKEN_EXPIRED' ||
      'AUTH_TOKEN_INVALID' ||
      'AUTH_TOKEN_REVOKED' ||
      'AUTH_TOKEN_MISSING' => 'Your sign-in has expired. Please sign in again.',
      'AUTH_FORBIDDEN' => 'You do not have access to this account.',
      _ => 'We could not complete the sign-in request. Please try again.',
    };
    if (response.statusCode >= 500 || response.statusCode == 429) {
      return NetworkException(message, code);
    }
    return AuthException(message, code);
  }

  String _errorCode(http.Response response) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic> &&
          decoded['error'] is Map<String, dynamic>) {
        final code = (decoded['error'] as Map<String, dynamic>)['code'];
        if (code is String) return code;
      }
    } on FormatException {
      return 'HTTP_${response.statusCode}';
    }
    return 'HTTP_${response.statusCode}';
  }

  String _rateLimitedMessage(http.Response response) {
    final retryAt = _retryTime(response.headers['retry-after']);
    if (retryAt == null) {
      return 'Too many sign-in attempts. Please wait before trying again.';
    }
    final seconds = retryAt.difference(DateTime.now()).inSeconds;
    return 'Too many sign-in attempts. Please wait ${seconds > 0 ? seconds : 1} seconds and try again.';
  }

  DateTime? _retryTime(String? value) {
    if (value == null) return null;
    final seconds = int.tryParse(value);
    if (seconds != null) {
      return DateTime.now().add(Duration(seconds: seconds));
    }
    try {
      return HttpDate.parse(value);
    } on FormatException {
      return null;
    }
  }

  Map<String, dynamic> _decodeObject(http.Response response) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      throw const AuthException(
        'The sign-in service returned an invalid response. Please try again.',
        'AUTH_RESPONSE_INVALID',
      );
    }
    throw const AuthException(
      'The sign-in service returned an invalid response. Please try again.',
      'AUTH_RESPONSE_INVALID',
    );
  }

  User _parseUser(Map<String, dynamic> json) {
    try {
      return User.fromJson(json);
    } on TypeError {
      throw const AuthException(
        'The sign-in service returned an invalid user profile. Please try again.',
        'AUTH_RESPONSE_INVALID',
      );
    }
  }
}
