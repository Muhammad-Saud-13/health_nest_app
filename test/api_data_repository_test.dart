import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:healtnest_app/core/errors/exceptions.dart';
import 'package:healtnest_app/data/models/sensor_batch.dart';
import 'package:healtnest_app/data/models/sensor_packet.dart';
import 'package:healtnest_app/data/repositories/api_auth_repository.dart';
import 'package:healtnest_app/data/repositories/api_data_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class MemoryTokenStore implements AuthTokenStore {
  String? token;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String value) async {
    token = value;
  }

  @override
  Future<void> delete() async {
    token = null;
  }
}

Map<String, dynamic> sessionJson({
  int id = 101,
  String status = 'ACTIVE',
  String startMethod = 'MANUAL',
  int? assignmentId = 22,
  String? endedAt,
}) => {
  'id': id,
  'user_id': 42,
  'shift_type_id': 1,
  'assignment_id': assignmentId,
  'department_id': 3,
  'shift_date': '2026-12-04',
  'started_at': '2026-12-04T08:00:00Z',
  'ended_at': endedAt,
  'status': status,
  'start_method': startMethod,
  'baseline_temp': null,
  'baseline_status': 'PENDING',
  'baseline_window_count': 0,
};

SensorPacket samplePacket({double? localHeartRate = 74.0}) => SensorPacket(
  timestamp: DateTime.utc(2026, 12, 4, 8, 15, 0, 123),
  ppgRaw: const [10, 20, 30],
  accelX: 0.12,
  accelY: -0.04,
  accelZ: 0.98,
  temperature: 36.5,
  spo2: 98.0,
  localHeartRate: localHeartRate,
);

void main() {
  group('ApiDataRepository', () {
    test('getActiveShiftSession returns null when response body is null', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      late http.Request captured;
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((req) async {
          captured = req;
          return http.Response('null', 200);
        }),
      );

      final result = await repo.getActiveShiftSession(userId: 42);
      expect(captured.method, 'GET');
      expect(captured.url.path, '/api/v1/me/shift-sessions/active');
      expect(captured.headers['authorization'], 'Bearer jwt-token');
      expect(result, isNull);
    });

    test('getLatestClassification parses backend response and bearer auth', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      late http.Request captured;
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((req) async {
          captured = req;
          return http.Response(
            jsonEncode({
              'window_start': '2026-12-04T08:15:00Z',
              'window_end': '2026-12-04T08:16:00Z',
              'label': 'STRESSED',
              'stress_prob': 0.91,
              'hr_mean': 104.2,
              'is_calibrating': false,
              'model_version': 'v1',
            }),
            200,
          );
        }),
      );

      final result = await repo.getLatestClassification(userId: 42);
      expect(captured.method, 'GET');
      expect(captured.url.path, '/api/v1/me/classifications/latest');
      expect(captured.headers['authorization'], 'Bearer jwt-token');
      expect(result?.label, 'STRESSED');
      expect(result?.stressProb, 0.91);
      expect(result?.hrMean, 104.2);
      expect(result?.modelVersion, 'v1');
      expect(result?.sessionId, isNull);
    });

    test('getLatestClassification returns null when no result is ready', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((_) async => http.Response('null', 200)),
      );

      expect(await repo.getLatestClassification(userId: 42), isNull);
    });

    test('getLatestClassification rejects malformed response data', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((_) async => http.Response(jsonEncode({'label': 'UNKNOWN'}), 200)),
      );

      await expectLater(
        repo.getLatestClassification(userId: 42),
        throwsA(isA<ApiException>().having((error) => error.code, 'code', 'RESPONSE_INVALID')),
      );
    });

    test('getActiveShiftSession parses active session with assignment_id', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient(
          (_) async => http.Response(jsonEncode(sessionJson(id: 303)), 200),
        ),
      );

      final result = await repo.getActiveShiftSession(userId: 42);
      expect(result, isNotNull);
      expect(result!.id, 303);
      expect(result.assignmentId, 22);
      expect(result.isActive, isTrue);
    });

    test('getLatestClassification rejects an empty response body', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((_) async => http.Response('', 200)),
      );

      await expectLater(
        repo.getLatestClassification(userId: 42),
        throwsA(isA<ApiException>().having((error) => error.code, 'code', 'RESPONSE_INVALID')),
      );
    });

    test('startShiftSession sends MANUAL body without shift_type_id when omitted', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      late http.Request captured;
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((req) async {
          captured = req;
          return http.Response(jsonEncode(sessionJson(id: 501)), 201);
        }),
      );

      final session = await repo.startShiftSession(userId: 42);
      expect(captured.method, 'POST');
      expect(captured.url.path, '/api/v1/me/shift-sessions');
      expect(jsonDecode(captured.body), {'start_method': 'MANUAL'});
      expect(session.id, 501);
    });

    test('startShiftSession includes shift_type_id when selected', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      late http.Request captured;
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((req) async {
          captured = req;
          return http.Response(
            jsonEncode(sessionJson(id: 502, assignmentId: null)),
            201,
          );
        }),
      );

      final session = await repo.startShiftSession(userId: 42, shiftTypeId: 2);
      expect(jsonDecode(captured.body), {
        'start_method': 'MANUAL',
        'shift_type_id': 2,
      });
      expect(session.assignmentId, isNull);
    });

    test('startShiftSession throws ApiException with code on 409 SHIFT_TYPE_SELECTION_REQUIRED', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'code': 'SHIFT_TYPE_SELECTION_REQUIRED',
                'message': 'Select shift type.',
                'details': [],
                'request_id': 'req-409',
              },
            }),
            409,
          ),
        ),
      );

      await expectLater(
        repo.startShiftSession(userId: 42),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'code', 'SHIFT_TYPE_SELECTION_REQUIRED')
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.requestId, 'requestId', 'req-409'),
        ),
      );
    });

    test('getShiftTypes parses list including empty list', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode([
              {
                'id': 1,
                'name': 'Morning Shift',
                'start_time': '08:00:00',
                'end_time': '16:00:00',
                'crosses_midnight': false,
              },
              {
                'id': 2,
                'name': 'Night Shift',
                'start_time': '22:00:00',
                'end_time': '06:00:00',
                'crosses_midnight': true,
              },
            ]),
            200,
          ),
        ),
      );

      final types = await repo.getShiftTypes();
      expect(types, hasLength(2));
      expect(types.first.name, 'Morning Shift');
      expect(types.last.crossesMidnight, isTrue);
      expect(types.last.formattedTimeRange, '22:00 - 06:00 (+1 day)');
    });

    test('endShiftSession posts with no body and preserves AUTO_CLOSED status', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      late http.Request captured;
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((req) async {
          captured = req;
          return http.Response(
            jsonEncode(
              sessionJson(
                id: 77,
                status: 'AUTO_CLOSED',
                endedAt: '2026-12-04T16:00:00Z',
              ),
            ),
            200,
          );
        }),
      );

      final ended = await repo.endShiftSession(sessionId: 77);
      expect(captured.method, 'POST');
      expect(captured.url.path, '/api/v1/me/shift-sessions/77/end');
      expect(captured.body, isEmpty);
      expect(ended.isAutoClosed, isTrue);
      expect(ended.endedAt, isNotNull);
    });

    test('uploadBootstrapSensorBatch sends UTC timestamp and omits null local_heart_rate', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      late http.Request captured;
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((req) async {
          captured = req;
          return http.Response(
            jsonEncode({
              'session_id': 321,
              'batch_id': '550e8400-e29b-41d4-a716-446655440000',
              'accepted': 1,
              'duplicates': 0,
              'rejected': [],
            }),
            200,
          );
        }),
      );

      final batch = SensorBatchRequest(
        batchId: '550e8400-e29b-41d4-a716-446655440000',
        packets: [samplePacket(localHeartRate: null)],
      );
      final result = await repo.uploadBootstrapSensorBatch(batch);

      expect(captured.url.path, '/api/v1/me/sensor-data');
      final decodedBody = jsonDecode(captured.body) as Map<String, dynamic>;
      final packetMap =
          (decodedBody['packets'] as List<dynamic>).first as Map<String, dynamic>;
      expect((packetMap['timestamp'] as String).endsWith('Z'), isTrue);
      expect(packetMap.containsKey('local_heart_rate'), isFalse);
      expect(result.sessionId, 321);
      expect(result.accepted, 1);
    });

    test('uploadSessionSensorBatch handles per-packet rejections and 409 SESSION_NOT_ACCEPTING_DATA', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      var callCount = 0;
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((req) async {
          callCount++;
          if (callCount == 1) {
            return http.Response(
              jsonEncode({
                'batch_id': '550e8400-e29b-41d4-a716-446655440001',
                'accepted': 0,
                'duplicates': 0,
                'rejected': [
                  {
                    'index': 0,
                    'code': 'PACKET_TIMESTAMP_FUTURE',
                    'message': 'Timestamp exceeds limit.',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'error': {
                'code': 'SESSION_NOT_ACCEPTING_DATA',
                'message': 'Write window expired.',
                'details': [],
                'request_id': 'req-closed',
              },
            }),
            409,
          );
        }),
      );

      final batch = SensorBatchRequest(
        batchId: '550e8400-e29b-41d4-a716-446655440001',
        packets: [samplePacket()],
      );
      final res = await repo.uploadSessionSensorBatch(
        sessionId: 101,
        batch: batch,
      );
      expect(res.hasRejections, isTrue);
      expect(res.rejected.first.code, 'PACKET_TIMESTAMP_FUTURE');

      await expectLater(
        repo.uploadSessionSensorBatch(sessionId: 101, batch: batch),
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'SESSION_NOT_ACCEPTING_DATA',
          ),
        ),
      );
    });

    test('401 response deletes stored token and triggers onUnauthorized', () async {
      final tokens = MemoryTokenStore()..token = 'expired-token';
      String? unauthorizedCode;
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        onUnauthorized: (code) => unauthorizedCode = code,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'code': 'AUTH_TOKEN_EXPIRED',
                'message': 'Token expired.',
                'details': [],
                'request_id': 'req-401',
              },
            }),
            401,
          ),
        ),
      );

      await expectLater(
        repo.getActiveShiftSession(userId: 42),
        throwsA(
          isA<AuthException>().having(
            (e) => e.code,
            'code',
            'AUTH_TOKEN_EXPIRED',
          ),
        ),
      );
      expect(tokens.token, isNull);
      expect(unauthorizedCode, 'AUTH_TOKEN_EXPIRED');
    });

    test('rejects locally when batch exceeds 50 packets', () async {
      final tokens = MemoryTokenStore()..token = 'jwt-token';
      final repo = ApiDataRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((_) async => throw StateError('Should not send')),
      );

      final oversized = SensorBatchRequest(
        batchId: '550e8400-e29b-41d4-a716-446655440002',
        packets: List.generate(51, (_) => samplePacket()),
      );
      await expectLater(
        repo.uploadBootstrapSensorBatch(oversized),
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'INGEST_BATCH_TOO_LARGE',
          ),
        ),
      );
    });
  });
}
