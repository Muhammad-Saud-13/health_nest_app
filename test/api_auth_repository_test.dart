import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:healtnest_app/core/errors/exceptions.dart';
import 'package:healtnest_app/data/repositories/api_auth_repository.dart';
import 'package:healtnest_app/features/auth/presentation/forgot_password_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class MemoryAuthTokenStore implements AuthTokenStore {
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

Map<String, dynamic> employeeJson({String role = 'EMPLOYEE'}) => {
  'id': 42,
  'employee_code': 'EMP-0042',
  'name': 'Example Employee',
  'email': 'worker@healthnest.com',
  'role': role,
  'department_id': 3,
  'plant_id': 2,
  'designation': 'Operator',
  'is_active': true,
};

void main() {
  group('ApiAuthRepository', () {
    test('login sends credentials and stores employee token', () async {
      final tokens = MemoryAuthTokenStore();
      late http.Request request;
      final repository = ApiAuthRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((incoming) async {
          request = incoming;
          return http.Response(
            jsonEncode({
              'access_token': 'employee-token',
              'token_type': 'bearer',
              'expires_at': '2026-12-03T20:00:00Z',
              'user': employeeJson(),
            }),
            200,
          );
        }),
      );

      final user = await repository.login(
        email: ' worker@healthnest.com ',
        password: 'secret',
      );

      expect(request.url.path, '/api/v1/auth/login');
      expect(request.headers['content-type'], 'application/json');
      expect(jsonDecode(request.body), {
        'email': 'worker@healthnest.com',
        'password': 'secret',
      });
      expect(user?.role, 'EMPLOYEE');
      expect(tokens.token, 'employee-token');
    });

    test('HR login is rejected without persisting its token', () async {
      final tokens = MemoryAuthTokenStore();
      final repository = ApiAuthRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((_) async {
          return http.Response(
            jsonEncode({
              'access_token': 'hr-token',
              'token_type': 'bearer',
              'expires_at': '2026-12-03T20:00:00Z',
              'user': employeeJson(role: 'HR'),
            }),
            200,
          );
        }),
      );

      await expectLater(
        repository.login(email: 'hr@healthnest.com', password: 'secret'),
        throwsA(
          isA<AuthException>().having(
            (error) => error.code,
            'code',
            'AUTH_ROLE_NOT_ALLOWED',
          ),
        ),
      );
      expect(tokens.token, isNull);
    });

    test(
      'current-user sends the bearer token and parses employee profile',
      () async {
        final tokens = MemoryAuthTokenStore()..token = 'saved-token';
        late http.Request request;
        final repository = ApiAuthRepository(
          baseUrl: 'https://api.example.test/api/v1',
          tokenStore: tokens,
          client: MockClient((incoming) async {
            request = incoming;
            return http.Response(jsonEncode(employeeJson()), 200);
          }),
        );

        final user = await repository.getCurrentUser();

        expect(request.url.path, '/api/v1/auth/me');
        expect(request.headers['authorization'], 'Bearer saved-token');
        expect(user?.id, 42);
        expect(user?.role, 'EMPLOYEE');
      },
    );

    test('expired current-user token is removed', () async {
      final tokens = MemoryAuthTokenStore()..token = 'expired-token';
      final repository = ApiAuthRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((_) async => http.Response('', 401)),
      );

      expect(await repository.getCurrentUser(), isNull);
      expect(tokens.token, isNull);
    });

    test('login honors Retry-After after a rate-limited response', () async {
      var requests = 0;
      final repository = ApiAuthRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: MemoryAuthTokenStore(),
        client: MockClient((_) async {
          requests++;
          return http.Response(
            jsonEncode({
              'error': {
                'code': 'RATE_LIMITED',
                'message': 'Too many requests.',
                'details': [],
                'request_id': 'request-1',
              },
            }),
            429,
            headers: {'retry-after': '30'},
          );
        }),
      );

      await expectLater(
        repository.login(email: 'worker@healthnest.com', password: 'secret'),
        throwsA(isA<AuthException>()),
      );
      await expectLater(
        repository.login(email: 'worker@healthnest.com', password: 'secret'),
        throwsA(
          isA<AuthException>().having(
            (error) => error.code,
            'code',
            'RATE_LIMITED',
          ),
        ),
      );
      expect(requests, 1);
    });

    test('logout deletes token after a 204 response', () async {
      final tokens = MemoryAuthTokenStore()..token = 'saved-token';
      final repository = ApiAuthRepository(
        baseUrl: 'https://api.example.test/api/v1',
        tokenStore: tokens,
        client: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api/v1/auth/logout');
          expect(request.headers['authorization'], 'Bearer saved-token');
          return http.Response('', 204);
        }),
      );

      await repository.logout();
      expect(tokens.token, isNull);
    });

    test(
      'logout retains token when backend does not confirm success',
      () async {
        final tokens = MemoryAuthTokenStore()..token = 'saved-token';
        final repository = ApiAuthRepository(
          baseUrl: 'https://api.example.test/api/v1',
          tokenStore: tokens,
          client: MockClient((_) async => http.Response('', 503)),
        );

        await expectLater(repository.logout(), throwsA(isA<AppException>()));
        expect(tokens.token, 'saved-token');
      },
    );
  });

  testWidgets('password help directs worker to Human Resources', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ForgotPasswordScreen()));

    expect(find.text('Contact Human Resources'), findsOneWidget);
    expect(
      find.textContaining('Please contact your Human Resource Department'),
      findsOneWidget,
    );
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('Back to Login'), findsOneWidget);
  });
}
