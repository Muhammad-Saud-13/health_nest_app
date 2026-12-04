/// Custom exception classes for HealthNest app errors.
class AppException implements Exception {
  final String message;
  final String? code;

  const AppException(this.message, [this.code]);

  @override
  String toString() =>
      'AppException: $message ${code != null ? "($code)" : ""}';
}

class AuthException extends AppException {
  const AuthException(super.message, [super.code]);
}

class BleException extends AppException {
  const BleException(super.message, [super.code]);
}

class NetworkException extends AppException {
  const NetworkException(super.message, [super.code]);
}

class LocalStoreException extends AppException {
  const LocalStoreException(super.message, [super.code]);
}

/// Structured HTTP / backend API exception preserving status code,
/// machine-readable `code`, `details`, and `request_id`.
class ApiException extends AppException {
  final int? statusCode;
  final List<dynamic> details;
  final String? requestId;

  const ApiException(
    String message, {
    String? code,
    this.statusCode,
    this.details = const [],
    this.requestId,
  }) : super(message, code);

  bool get isUnauthorized =>
      statusCode == 401 || (code?.startsWith('AUTH_TOKEN_') ?? false);

  bool get isRetryable =>
      statusCode == null ||
      statusCode! >= 500 ||
      statusCode == 429 ||
      code == 'NETWORK_TIMEOUT' ||
      code == 'NETWORK_UNAVAILABLE';

  @override
  String toString() =>
      'ApiException(statusCode: $statusCode, code: $code, requestId: $requestId): $message';
}
