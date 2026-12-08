import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/config.dart';
import '../../core/errors/exceptions.dart';
import '../models/alert.dart';
import '../models/check_in.dart';
import '../models/classification.dart';
import '../models/sensor_batch.dart';
import '../models/shift_session.dart';
import '../models/shift_type.dart';
import '../models/spo2_reading.dart';
import 'api_auth_repository.dart';
import 'data_repository.dart';
import 'mock_data_repository.dart';

/// Real HTTP implementation of [DataRepository] for implemented shift-session,
/// shift-type, sensor-ingestion, and latest-classification routes in
/// `05_API_CONTRACT.md`.
///
/// Unsupported backend capabilities (classification history, 24h history,
/// alerts, self-report check-ins, SpO2 history) delegate to
/// [fallbackMockRepository] when provided, or return safe empty defaults
/// without inventing HTTP routes.
class ApiDataRepository implements DataRepository {
  ApiDataRepository({
    http.Client? client,
    AuthTokenStore? tokenStore,
    String? baseUrl,
    DataRepository? fallbackMockRepository,
    void Function(String code)? onUnauthorized,
  }) : _client = client ?? http.Client(),
       _tokenStore = tokenStore ?? SecureAuthTokenStore(),
       _baseUrl = (baseUrl ?? AppConfig.apiBaseUrl).replaceFirst(
         RegExp(r'/$'),
         '',
       ),
       _fallbackMockRepository = fallbackMockRepository,
       _onUnauthorized = onUnauthorized;

  static const Duration _requestTimeout = Duration(seconds: 15);

  final http.Client _client;
  final AuthTokenStore _tokenStore;
  final String _baseUrl;
  final DataRepository? _fallbackMockRepository;
  final void Function(String code)? _onUnauthorized;

  @override
  Future<ShiftSession?> getActiveShiftSession({required int userId}) async {
    final token = await _requireToken();
    final response = await _send(
      () => _client
          .get(
            _uri('/me/shift-sessions/active'),
            headers: _bearerHeaders(token),
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 200) {
      final decoded = _decodeJson(response);
      if (decoded == null) return null;
      if (decoded is Map<String, dynamic>) {
        return _parseSession(decoded);
      }
      throw const ApiException(
        'Received an unexpected active session response.',
        code: 'RESPONSE_INVALID',
        statusCode: 200,
      );
    }

    throw await _handleError(response);
  }

  @override
  Future<ShiftSession> startShiftSession({
    required int userId,
    String startMethod = 'MANUAL',
    int? shiftTypeId,
  }) async {
    if (shiftTypeId != null && shiftTypeId <= 0) {
      throw const ApiException(
        'Selected shift type is invalid.',
        code: 'VALIDATION_ERROR',
        statusCode: 422,
      );
    }

    final token = await _requireToken();
    final body = <String, dynamic>{
      'start_method': 'MANUAL',
      if (shiftTypeId != null) 'shift_type_id': shiftTypeId,
    };

    final response = await _send(
      () => _client
          .post(
            _uri('/me/shift-sessions'),
            headers: _jsonBearerHeaders(token),
            body: jsonEncode(body),
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 201 || response.statusCode == 200) {
      return _parseSession(_decodeObject(response));
    }

    throw await _handleError(response);
  }

  @override
  Future<ShiftSession> endShiftSession({required int sessionId}) async {
    if (sessionId <= 0) {
      throw const ApiException(
        'Invalid shift session identifier.',
        code: 'VALIDATION_ERROR',
        statusCode: 422,
      );
    }

    final token = await _requireToken();
    final response = await _send(
      () => _client
          .post(
            _uri('/me/shift-sessions/$sessionId/end'),
            headers: _bearerHeaders(token),
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 200) {
      return _parseSession(_decodeObject(response));
    }

    throw await _handleError(response);
  }

  @override
  Future<List<ShiftType>> getShiftTypes() async {
    final token = await _requireToken();
    final response = await _send(
      () => _client
          .get(_uri('/me/shift-types'), headers: _bearerHeaders(token))
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 200) {
      final decoded = _decodeJson(response);
      if (decoded is! List<dynamic>) {
        throw const ApiException(
          'Received an unexpected shift types response.',
          code: 'RESPONSE_INVALID',
          statusCode: 200,
        );
      }
      try {
        return decoded
            .map((item) => ShiftType.fromJson(item as Map<String, dynamic>))
            .toList();
      } on TypeError {
        throw const ApiException(
          'Received invalid shift type data.',
          code: 'RESPONSE_INVALID',
          statusCode: 200,
        );
      }
    }

    throw await _handleError(response);
  }

  @override
  Future<BootstrapSensorBatchResult> uploadBootstrapSensorBatch(
    SensorBatchRequest batch,
  ) async {
    _validateBatchLimits(batch);
    final token = await _requireToken();
    final encodedBody = jsonEncode(batch.toJson());
    _validateEncodedSize(encodedBody);

    final response = await _send(
      () => _client
          .post(
            _uri('/me/sensor-data'),
            headers: _jsonBearerHeaders(token),
            body: encodedBody,
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 200) {
      try {
        return BootstrapSensorBatchResult.fromJson(_decodeObject(response));
      } on TypeError {
        throw const ApiException(
          'Received an unexpected sensor upload response.',
          code: 'RESPONSE_INVALID',
          statusCode: 200,
        );
      }
    }

    throw await _handleError(response);
  }

  @override
  Future<SensorBatchResult> uploadSessionSensorBatch({
    required int sessionId,
    required SensorBatchRequest batch,
  }) async {
    if (sessionId <= 0) {
      throw const ApiException(
        'Invalid shift session identifier.',
        code: 'VALIDATION_ERROR',
        statusCode: 422,
      );
    }
    _validateBatchLimits(batch);
    final token = await _requireToken();
    final encodedBody = jsonEncode(batch.toJson());
    _validateEncodedSize(encodedBody);

    final response = await _send(
      () => _client
          .post(
            _uri('/me/shift-sessions/$sessionId/sensor-data'),
            headers: _jsonBearerHeaders(token),
            body: encodedBody,
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 200) {
      try {
        return SensorBatchResult.fromJson(_decodeObject(response));
      } on TypeError {
        throw const ApiException(
          'Received an unexpected sensor upload response.',
          code: 'RESPONSE_INVALID',
          statusCode: 200,
        );
      }
    }

    throw await _handleError(response);
  }

  // ---------------------------------------------------------------------------
  // Latest classification is provided by the backend. Other unsupported
  // capabilities remain mock-only until their routes exist.
  // ---------------------------------------------------------------------------

  @override
  Future<List<Classification>> getRecentClassifications({
    required int userId,
    Duration window = const Duration(hours: 24),
  }) async {
    return _fallbackMockRepository?.getRecentClassifications(
          userId: userId,
          window: window,
        ) ??
        const [];
  }

  @override
  Future<Classification?> getLatestClassification({required int userId}) async {
    final token = await _requireToken();
    final response = await _send(
      () => _client
          .get(
            _uri('/me/classifications/latest'),
            headers: _bearerHeaders(token),
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode == 200) {
      if (response.body.trim().isEmpty) {
        throw ApiException(
          'Received an unexpected classification response.',
          code: 'RESPONSE_INVALID',
          statusCode: 200,
          requestId: response.headers['x-request-id'],
        );
      }
      final decoded = _decodeJson(response);
      if (decoded == null) return null;
      if (decoded is Map<String, dynamic>) {
        try {
          return Classification.fromLatestApiJson(decoded);
        } on TypeError {
          throw ApiException(
            'Received invalid classification data.',
            code: 'RESPONSE_INVALID',
            statusCode: 200,
            requestId: response.headers['x-request-id'],
          );
        } on FormatException {
          throw ApiException(
            'Received invalid classification data.',
            code: 'RESPONSE_INVALID',
            statusCode: 200,
            requestId: response.headers['x-request-id'],
          );
        }
      }
      throw ApiException(
        'Received an unexpected classification response.',
        code: 'RESPONSE_INVALID',
        statusCode: 200,
        requestId: response.headers['x-request-id'],
      );
    }

    throw await _handleError(response);
  }

  @override
  Future<List<Alert>> getActiveAlerts({required int userId}) async {
    return _fallbackMockRepository?.getActiveAlerts(userId: userId) ?? const [];
  }

  @override
  Future<void> acknowledgeAlert({required int alertId}) async {
    await _fallbackMockRepository?.acknowledgeAlert(alertId: alertId);
  }

  @override
  Future<void> submitCheckIn(CheckIn checkIn) async {
    await _fallbackMockRepository?.submitCheckIn(checkIn);
  }

  @override
  Future<List<Spo2Reading>> getRecentSpo2Readings({
    required int sessionId,
  }) async {
    return _fallbackMockRepository?.getRecentSpo2Readings(
          sessionId: sessionId,
        ) ??
        const [];
  }

  /// Helper to expose fallback mock repository when scenarios are triggered in UI.
  MockDataRepository? get mockFallback =>
      _fallbackMockRepository is MockDataRepository
      ? _fallbackMockRepository
      : null;

  // ---------------------------------------------------------------------------
  // Request / Response / Error Helpers
  // ---------------------------------------------------------------------------

  void _validateBatchLimits(SensorBatchRequest batch) {
    if (batch.packets.isEmpty) {
      throw const ApiException(
        'Sensor batch must contain at least one packet.',
        code: 'INVALID_SENSOR_BATCH',
        statusCode: 400,
      );
    }
    if (batch.packets.length > kMaxSensorBatchPackets) {
      throw const ApiException(
        'Sensor batch exceeds the maximum of 50 packets.',
        code: 'INGEST_BATCH_TOO_LARGE',
        statusCode: 413,
      );
    }
  }

  void _validateEncodedSize(String encodedBody) {
    if (utf8.encode(encodedBody).length > kMaxSensorBatchBytes) {
      throw const ApiException(
        'Sensor batch exceeds the 1 MiB request size limit.',
        code: 'INGEST_BATCH_TOO_LARGE',
        statusCode: 413,
      );
    }
  }

  Future<String> _requireToken() async {
    final token = await _tokenStore.read();
    if (token == null || token.isEmpty) {
      _onUnauthorized?.call('AUTH_TOKEN_MISSING');
      throw const AuthException(
        'Your sign-in has expired. Please sign in again.',
        'AUTH_TOKEN_MISSING',
      );
    }
    return token;
  }

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  Map<String, String> _bearerHeaders(String token) => {
    'Authorization': 'Bearer $token',
  };

  Map<String, String> _jsonBearerHeaders(String token) => {
    'Authorization': 'Bearer $token',
    'Content-Type': 'application/json',
  };

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request();
    } on TimeoutException {
      throw const NetworkException(
        'The server took too long to respond. Please try again.',
        'NETWORK_TIMEOUT',
      );
    } on SocketException {
      throw const NetworkException(
        'Could not connect to the server. Check your internet connection.',
        'NETWORK_UNAVAILABLE',
      );
    } on http.ClientException {
      throw const NetworkException(
        'Could not connect to the server. Check your internet connection.',
        'NETWORK_UNAVAILABLE',
      );
    }
  }

  dynamic _decodeJson(http.Response response) {
    final trimmed = response.body.trim();
    if (trimmed.isEmpty) return null;
    try {
      return jsonDecode(trimmed);
    } on FormatException {
      throw ApiException(
        'The server returned an invalid response.',
        code: 'RESPONSE_INVALID',
        statusCode: response.statusCode,
        requestId: response.headers['x-request-id'],
      );
    }
  }

  Map<String, dynamic> _decodeObject(http.Response response) {
    final decoded = _decodeJson(response);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    throw ApiException(
      'The server returned an invalid response.',
      code: 'RESPONSE_INVALID',
      statusCode: response.statusCode,
      requestId: response.headers['x-request-id'],
    );
  }

  ShiftSession _parseSession(Map<String, dynamic> json) {
    try {
      return ShiftSession.fromJson(json);
    } on TypeError {
      throw const ApiException(
        'The server returned invalid shift session data.',
        code: 'RESPONSE_INVALID',
        statusCode: 200,
      );
    } on FormatException {
      throw const ApiException(
        'The server returned invalid shift session timestamps.',
        code: 'RESPONSE_INVALID',
        statusCode: 200,
      );
    }
  }

  Future<AppException> _handleError(http.Response response) async {
    String code = 'HTTP_${response.statusCode}';
    List<dynamic> details = const [];
    String? requestId = response.headers['x-request-id'];

    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic> &&
          decoded['error'] is Map<String, dynamic>) {
        final error = decoded['error'] as Map<String, dynamic>;
        if (error['code'] is String && (error['code'] as String).isNotEmpty) {
          code = error['code'] as String;
        }
        if (error['details'] is List<dynamic>) {
          details = error['details'] as List<dynamic>;
        }
        if (error['request_id'] is String &&
            (error['request_id'] as String).isNotEmpty) {
          requestId = error['request_id'] as String;
        }
      }
    } on FormatException {
      // Keep default HTTP status code when body is not JSON.
    }

    if (response.statusCode == 401) {
      await _tokenStore.delete();
      _onUnauthorized?.call(code);
      return AuthException(
        'Your sign-in has expired. Please sign in again.',
        code,
      );
    }

    final message = _safeMessageForCode(
      code: code,
      statusCode: response.statusCode,
    );

    return ApiException(
      message,
      code: code,
      statusCode: response.statusCode,
      details: details,
      requestId: requestId,
    );
  }

  String _safeMessageForCode({required String code, required int statusCode}) {
    switch (code) {
      case 'AUTH_FORBIDDEN':
        return 'You do not have permission to perform this action.';
      case 'SESSION_NOT_FOUND':
        return 'The shift session could not be found.';
      case 'SESSION_ALREADY_ACTIVE':
        return 'A shift session is already active.';
      case 'SHIFT_TYPE_SELECTION_REQUIRED':
        return 'Please select a shift type to start this session.';
      case 'SESSION_REQUIRED':
        return 'No unique shift assignment was available.';
      case 'SESSION_NOT_ACCEPTING_DATA':
        return 'This session is no longer accepting sensor data.';
      case 'INVALID_SENSOR_BATCH':
      case 'VALIDATION_JSON_INVALID':
        return 'The sensor data batch could not be accepted.';
      case 'INGEST_BATCH_TOO_LARGE':
        return 'Sensor data batch exceeded the upload size limit.';
      case 'VALIDATION_ERROR':
        return 'Your account or shift selection is missing required details. Please contact Human Resources.';
      case 'RATE_LIMITED':
        return 'Too many requests. Please wait a moment and try again.';
      case 'INGEST_STORAGE_UNAVAILABLE':
      case 'INTERNAL_SERVICE_UNAVAILABLE':
        return 'The service is temporarily unavailable. Your data will retry shortly.';
      case 'INTERNAL_DATABASE_ERROR':
      case 'INTERNAL_CONFIGURATION_ERROR':
      case 'INTERNAL_ERROR':
        return 'A server error occurred. Please try again shortly.';
      default:
        if (statusCode >= 500) {
          return 'The server is temporarily unavailable. Please try again.';
        }
        return 'Could not complete the request. Please try again.';
    }
  }
}
