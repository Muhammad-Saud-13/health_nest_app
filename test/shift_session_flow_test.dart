import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:healtnest_app/core/errors/exceptions.dart';
import 'package:healtnest_app/core/theme.dart';
import 'package:healtnest_app/data/models/alert.dart';
import 'package:healtnest_app/data/models/check_in.dart';
import 'package:healtnest_app/data/models/classification.dart';
import 'package:healtnest_app/data/models/sensor_batch.dart';
import 'package:healtnest_app/data/models/sensor_packet.dart';
import 'package:healtnest_app/data/models/shift_session.dart';
import 'package:healtnest_app/data/models/shift_type.dart';
import 'package:healtnest_app/data/models/spo2_reading.dart';
import 'package:healtnest_app/data/repositories/data_repository.dart';
import 'package:healtnest_app/data/repositories/local_store.dart';
import 'package:healtnest_app/data/repositories/mock_auth_repository.dart';
import 'package:healtnest_app/data/services/connectivity_service.dart';
import 'package:healtnest_app/data/services/offline_sync_service.dart';
import 'package:healtnest_app/data/sources/wearable_source.dart';
import 'package:healtnest_app/features/auth/state/auth_provider.dart';
import 'package:healtnest_app/features/home/presentation/home_screen.dart';
import 'package:healtnest_app/features/home/state/home_provider.dart';
import 'package:healtnest_app/features/session/state/shift_session_provider.dart';
import 'package:healtnest_app/features/settings/presentation/settings_screen.dart';
import 'package:provider/provider.dart';

class FakeWearableSource implements WearableSource {
  final _sensorController = StreamController<SensorPacket>.broadcast();
  final _connectionController =
      StreamController<WearableConnectionState>.broadcast();
  WearableConnectionState _state = WearableConnectionState.disconnected;

  @override
  Stream<SensorPacket> get sensorStream => _sensorController.stream;

  @override
  Stream<WearableConnectionState> get connectionStateStream =>
      _connectionController.stream;

  @override
  WearableConnectionState get currentState => _state;

  @override
  Future<void> connect({String? deviceId}) async {
    _state = WearableConnectionState.connected;
    _connectionController.add(_state);
  }

  @override
  Future<void> disconnect() async {
    _state = WearableConnectionState.disconnected;
    _connectionController.add(_state);
  }

  void emitPacket(SensorPacket packet) {
    _sensorController.add(packet);
  }

  @override
  void dispose() {
    _sensorController.close();
    _connectionController.close();
  }
}

class FakeDataRepository implements DataRepository {
  ShiftSession? serverActiveSession;
  List<ShiftType> serverShiftTypes = const [
    ShiftType(
      id: 1,
      name: 'Morning Shift',
      startTime: '08:00:00',
      endTime: '16:00:00',
      crossesMidnight: false,
    ),
    ShiftType(
      id: 2,
      name: 'Night Shift',
      startTime: '22:00:00',
      endTime: '06:00:00',
      crossesMidnight: true,
    ),
  ];

  Future<ShiftSession?> Function()? onGetActive;
  Future<ShiftSession> Function(int? shiftTypeId)? onStartSession;
  Future<ShiftSession> Function(int sessionId)? onEndSession;
  Future<BootstrapSensorBatchResult> Function(SensorBatchRequest batch)?
  onBootstrapUpload;
  Future<SensorBatchResult> Function(int sessionId, SensorBatchRequest batch)?
  onSessionUpload;

  int getActiveCalls = 0;
  int startCalls = 0;
  int endCalls = 0;
  int bootstrapCalls = 0;
  final List<({int sessionId, SensorBatchRequest batch})> sessionUploads = [];
  final List<SensorBatchRequest> bootstrapUploads = [];

  @override
  Future<ShiftSession?> getActiveShiftSession({required int userId}) async {
    getActiveCalls++;
    if (onGetActive != null) return onGetActive!();
    return serverActiveSession;
  }

  @override
  Future<ShiftSession> startShiftSession({
    required int userId,
    String startMethod = 'MANUAL',
    int? shiftTypeId,
  }) async {
    startCalls++;
    if (onStartSession != null) return onStartSession!(shiftTypeId);
    final created = ShiftSession(
      id: 201,
      userId: userId,
      shiftTypeId: shiftTypeId ?? 1,
      shiftDate: '2026-12-04',
      startedAt: DateTime.utc(2026, 12, 4, 8, 0),
      status: 'ACTIVE',
      startMethod: startMethod,
    );
    serverActiveSession = created;
    return created;
  }

  @override
  Future<ShiftSession> endShiftSession({required int sessionId}) async {
    endCalls++;
    if (onEndSession != null) return onEndSession!(sessionId);
    final closed = (serverActiveSession ??
            ShiftSession(
              id: sessionId,
              userId: 1,
              shiftDate: '2026-12-04',
              startedAt: DateTime.utc(2026, 12, 4, 8, 0),
            ))
        .copyWith(status: 'CLOSED', endedAt: DateTime.utc(2026, 12, 4, 16, 0));
    serverActiveSession = null;
    return closed;
  }

  @override
  Future<List<ShiftType>> getShiftTypes() async => serverShiftTypes;

  @override
  Future<BootstrapSensorBatchResult> uploadBootstrapSensorBatch(
    SensorBatchRequest batch,
  ) async {
    bootstrapCalls++;
    bootstrapUploads.add(batch);
    if (onBootstrapUpload != null) return onBootstrapUpload!(batch);
    serverActiveSession = ShiftSession(
      id: 321,
      userId: 1,
      shiftTypeId: 1,
      assignmentId: 22,
      shiftDate: '2026-12-04',
      startedAt: batch.packets.first.timestamp.toUtc(),
      status: 'ACTIVE',
      startMethod: 'AUTO',
    );
    return BootstrapSensorBatchResult(
      sessionId: 321,
      batchId: batch.batchId,
      accepted: batch.packets.length,
      duplicates: 0,
      rejected: const [],
    );
  }

  @override
  Future<SensorBatchResult> uploadSessionSensorBatch({
    required int sessionId,
    required SensorBatchRequest batch,
  }) async {
    sessionUploads.add((sessionId: sessionId, batch: batch));
    if (onSessionUpload != null) return onSessionUpload!(sessionId, batch);
    return SensorBatchResult(
      batchId: batch.batchId,
      accepted: batch.packets.length,
      duplicates: 0,
      rejected: const [],
    );
  }

  @override
  Future<void> acknowledgeAlert({required int alertId}) async {}

  @override
  Future<List<Alert>> getActiveAlerts({required int userId}) async => const [];

  @override
  Future<Classification?> getLatestClassification({
    required int userId,
  }) async => null;

  @override
  Future<List<Classification>> getRecentClassifications({
    required int userId,
    Duration window = const Duration(hours: 24),
  }) async => const [];

  @override
  Future<List<Spo2Reading>> getRecentSpo2Readings({
    required int sessionId,
  }) async => const [];

  @override
  Future<void> submitCheckIn(CheckIn checkIn) async {}
}

SensorPacket makePacket([int secOffset = 0]) => SensorPacket(
  timestamp: DateTime.utc(2026, 12, 4, 8, 15, secOffset),
  ppgRaw: const [10, 20, 30],
  accelX: 0.1,
  accelY: 0.2,
  accelZ: 0.9,
  temperature: 36.5,
  spo2: 98.0,
  localHeartRate: 72.0,
);

Future<void> pumpMicrotasks() async {
  await Future<void>.delayed(const Duration(milliseconds: 20));
}

void main() {
  group('ShiftSessionProvider & UI Integration Flows', () {
    late FakeDataRepository repo;
    late FakeWearableSource wearable;
    late InMemoryLocalStore localStore;
    late MockConnectivityService connectivity;
    late OfflineSyncService syncService;

    setUp(() async {
      repo = FakeDataRepository();
      wearable = FakeWearableSource();
      localStore = InMemoryLocalStore();
      connectivity = MockConnectivityService(
        initialStatus: ConnectivityStatus.online,
      );
      syncService = OfflineSyncService(
        localStore: localStore,
        connectivityService: connectivity,
        syncIntervalMs: 60000,
      );
      await syncService.init();
    });

    tearDown(() {
      syncService.dispose();
      connectivity.dispose();
      wearable.dispose();
    });

    ShiftSessionProvider buildProvider({
      int flushThreshold = 1,
      bool isAuthenticated = true,
    }) {
      return ShiftSessionProvider(
        dataRepository: repo,
        wearableSource: wearable,
        offlineSyncService: syncService,
        connectivityService: connectivity,
        isAuthenticated: isAuthenticated,
        sensorBatchFlushThreshold: flushThreshold,
        sensorBatchFlushInterval: const Duration(seconds: 60),
      );
    }

    test('1. Band connection alone does not start a session; first bootstrap batch creates AUTO session and subsequent data uses session route', () async {
      final provider = buildProvider();
      await pumpMicrotasks();

      await wearable.connect();
      await pumpMicrotasks();
      expect(provider.hasActiveSession, isFalse);
      expect(repo.bootstrapCalls, 0);

      // First valid packet triggers bootstrap POST /me/sensor-data
      wearable.emitPacket(makePacket(1));
      await pumpMicrotasks();

      expect(repo.bootstrapCalls, 1);
      expect(provider.hasActiveSession, isTrue);
      expect(provider.activeSession!.id, 321);
      expect(provider.activeSession!.isAuto, isTrue);

      // Subsequent packet routes to /me/shift-sessions/321/sensor-data
      wearable.emitPacket(makePacket(2));
      await pumpMicrotasks();

      expect(repo.bootstrapCalls, 1);
      expect(repo.sessionUploads, hasLength(1));
      expect(repo.sessionUploads.first.sessionId, 321);

      provider.dispose();
    });

    test('2. 409 SESSION_REQUIRED sets manual-start CTA and does not infinitely retry bootstrap', () async {
      repo.onBootstrapUpload = (_) async {
        throw const ApiException(
          'No unique shift assignment was available.',
          code: 'SESSION_REQUIRED',
          statusCode: 409,
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();
      await wearable.connect();
      await pumpMicrotasks();

      wearable.emitPacket(makePacket(1));
      await pumpMicrotasks();
      expect(repo.bootstrapCalls, 1);
      expect(provider.requiresManualStart, isTrue);
      expect(provider.hasActiveSession, isFalse);

      // Additional packets must NOT keep retrying bootstrap
      wearable.emitPacket(makePacket(2));
      wearable.emitPacket(makePacket(3));
      await pumpMicrotasks();
      expect(repo.bootstrapCalls, 1);

      provider.dispose();
    });

    test('3. Manual start succeeds without a type when backend accepts it', () async {
      final provider = buildProvider();
      await pumpMicrotasks();

      final ok = await provider.startManualSession();
      expect(ok, isTrue);
      expect(repo.startCalls, 1);
      expect(provider.hasActiveSession, isTrue);
      expect(provider.activeSession!.isManual, isTrue);
      expect(provider.state, ShiftSessionUiState.active);

      provider.dispose();
    });

    test('4. SHIFT_TYPE_SELECTION_REQUIRED loads shift types, requires selection, and retries with selected shift_type_id', () async {
      int? retriedTypeId;
      repo.onStartSession = (shiftTypeId) async {
        if (shiftTypeId == null) {
          throw const ApiException(
            'Shift type selection required.',
            code: 'SHIFT_TYPE_SELECTION_REQUIRED',
            statusCode: 409,
          );
        }
        retriedTypeId = shiftTypeId;
        return ShiftSession(
          id: 405,
          userId: 1,
          shiftTypeId: shiftTypeId,
          shiftDate: '2026-12-04',
          startedAt: DateTime.utc(2026, 12, 4, 8, 0),
          status: 'ACTIVE',
          startMethod: 'MANUAL',
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();

      final firstAttempt = await provider.startManualSession();
      expect(firstAttempt, isFalse);
      expect(provider.state, ShiftSessionUiState.selectingShiftType);
      expect(provider.availableShiftTypes, hasLength(2));

      final secondAttempt = await provider.startManualSession(shiftTypeId: 2);
      expect(secondAttempt, isTrue);
      expect(retriedTypeId, 2);
      expect(provider.activeSession?.id, 405);
      expect(provider.state, ShiftSessionUiState.active);

      provider.dispose();
    });

    test('5a. Empty shift-type list shows recoverable error without fabricating a shift type', () async {
      repo.serverShiftTypes = const [];
      repo.onStartSession = (_) async {
        throw const ApiException(
          'Shift type selection required.',
          code: 'SHIFT_TYPE_SELECTION_REQUIRED',
          statusCode: 409,
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();

      final ok = await provider.startManualSession();
      expect(ok, isFalse);
      expect(repo.startCalls, 1);
      expect(provider.state, ShiftSessionUiState.noActive);
      expect(provider.availableShiftTypes, isEmpty);
      expect(provider.errorMessage, contains('No shift types are available'));

      provider.dispose();
    });

    test('5b. Repeated SHIFT_TYPE_SELECTION_REQUIRED stops retrying without looping', () async {
      repo.onStartSession = (_) async {
        throw const ApiException(
          'Shift type selection required.',
          code: 'SHIFT_TYPE_SELECTION_REQUIRED',
          statusCode: 409,
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();

      await provider.startManualSession();
      expect(provider.state, ShiftSessionUiState.selectingShiftType);

      final retryOk = await provider.startManualSession(shiftTypeId: 1);
      expect(retryOk, isFalse);
      expect(repo.startCalls, 2); // Initial + single retry only, no loop
      expect(provider.state, ShiftSessionUiState.noActive);
      expect(provider.errorMessage, contains('cannot be identified unambiguously'));

      provider.dispose();
    });

    test('6. Ending session stops uploads and does not auto-create another session while band remains connected', () async {
      repo.serverActiveSession = ShiftSession(
        id: 601,
        userId: 1,
        shiftTypeId: 1,
        shiftDate: '2026-12-04',
        startedAt: DateTime.utc(2026, 12, 4, 8, 0),
        status: 'ACTIVE',
        startMethod: 'MANUAL',
      );
      repo.onEndSession = (sessionId) async {
        repo.serverActiveSession = null;
        return ShiftSession(
          id: sessionId,
          userId: 1,
          shiftTypeId: 1,
          shiftDate: '2026-12-04',
          startedAt: DateTime.utc(2026, 12, 4, 8, 0),
          endedAt: DateTime.utc(2026, 12, 4, 16, 0),
          status: 'AUTO_CLOSED',
          startMethod: 'MANUAL',
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();
      await wearable.connect();
      await pumpMicrotasks();

      expect(provider.hasActiveSession, isTrue);

      final ended = await provider.endActiveSession();
      expect(ended, isTrue);
      expect(provider.hasActiveSession, isFalse);
      expect(provider.lastEndedSession?.isAutoClosed, isTrue);
      expect(provider.statusLabel, 'Session auto-closed');

      // Emit new sensor data while band stays connected
      wearable.emitPacket(makePacket(10));
      wearable.emitPacket(makePacket(11));
      await pumpMicrotasks();

      expect(repo.bootstrapCalls, 0);
      expect(repo.sessionUploads, isEmpty);

      provider.dispose();
    });

    test('7. SESSION_ALREADY_ACTIVE and uncertain network outcome refresh server state instead of duplicating', () async {
      final serverSession = ShiftSession(
        id: 707,
        userId: 1,
        shiftTypeId: 1,
        shiftDate: '2026-12-04',
        startedAt: DateTime.utc(2026, 12, 4, 8, 0),
        status: 'ACTIVE',
        startMethod: 'MANUAL',
      );

      // 7a. SESSION_ALREADY_ACTIVE recovers server's active session
      repo.onStartSession = (_) async {
        repo.serverActiveSession = serverSession;
        throw const ApiException(
          'Already active.',
          code: 'SESSION_ALREADY_ACTIVE',
          statusCode: 409,
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();

      final ok = await provider.startManualSession();
      expect(ok, isTrue);
      expect(provider.activeSession?.id, 707);

      // 7b. Uncertain network timeout on end refreshes server state; leaves active if still active on server
      repo.onEndSession = (_) async {
        throw const NetworkException('Timeout', 'NETWORK_TIMEOUT');
      };
      final endOk = await provider.endActiveSession();
      expect(endOk, isFalse);
      expect(provider.hasActiveSession, isTrue);
      expect(provider.activeSession?.id, 707);

      provider.dispose();
    });

    test('8. Active session restored on resume and AUTO_CLOSED reflected when server returns null', () async {
      final provider = buildProvider();
      await pumpMicrotasks();
      expect(provider.hasActiveSession, isFalse);

      // Server starts an active session remotely / before resume
      repo.serverActiveSession = ShiftSession(
        id: 808,
        userId: 1,
        shiftTypeId: 1,
        shiftDate: '2026-12-04',
        startedAt: DateTime.utc(2026, 12, 4, 8, 0),
        status: 'ACTIVE',
        startMethod: 'AUTO',
      );

      await provider.onAppResumed();
      expect(provider.hasActiveSession, isTrue);
      expect(provider.activeSession?.id, 808);

      // Server applies lazy auto-close -> GET /active returns null
      repo.serverActiveSession = null;
      await provider.onAppResumed();
      expect(provider.hasActiveSession, isFalse);
      expect(provider.lastEndedSession?.isAutoClosed, isTrue);

      provider.dispose();
    });

    test('9. Queued sensor batches retain batch_id and upload to session endpoint after manual start', () async {
      repo.onBootstrapUpload = (_) async {
        throw const ApiException(
          'No unique assignment.',
          code: 'SESSION_REQUIRED',
          statusCode: 409,
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();
      await wearable.connect();
      await pumpMicrotasks();

      // Emit packet -> bootstrap gets 409 SESSION_REQUIRED -> batch stays queued with original batch_id
      wearable.emitPacket(makePacket(5));
      await pumpMicrotasks();

      expect(repo.bootstrapUploads, hasLength(1));
      final originalBatchId = repo.bootstrapUploads.first.batchId;
      expect(syncService.pendingApiBatchCount, 1);

      // User starts manual session -> queued batch uploads to /shift-sessions/201/sensor-data with SAME batch_id
      final started = await provider.startManualSession();
      expect(started, isTrue);
      await pumpMicrotasks();

      expect(syncService.pendingApiBatchCount, 0);
      expect(repo.sessionUploads, hasLength(1));
      expect(repo.sessionUploads.first.sessionId, 201);
      expect(repo.sessionUploads.first.batch.batchId, originalBatchId);

      provider.dispose();
    });

    test('9b. 5xx retry preserves exact same batch_id and payload', () async {
      repo.serverActiveSession = ShiftSession(
        id: 909,
        userId: 1,
        shiftTypeId: 1,
        shiftDate: '2026-12-04',
        startedAt: DateTime.utc(2026, 12, 4, 8, 0),
        status: 'ACTIVE',
        startMethod: 'MANUAL',
      );
      var attempts = 0;
      repo.onSessionUpload = (sessionId, batch) async {
        attempts++;
        if (attempts == 1) {
          throw const ApiException(
            'Storage unavailable',
            code: 'INGEST_STORAGE_UNAVAILABLE',
            statusCode: 503,
          );
        }
        return SensorBatchResult(
          batchId: batch.batchId,
          accepted: batch.packets.length,
          duplicates: 0,
          rejected: const [],
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();
      await wearable.connect();
      await pumpMicrotasks();

      wearable.emitPacket(makePacket(7));
      await pumpMicrotasks();
      expect(syncService.pendingApiBatchCount, 1);

      await syncService.syncOnce(ignoreBackoff: true);
      expect(syncService.pendingApiBatchCount, 0);
      expect(repo.sessionUploads, hasLength(2));
      expect(
        repo.sessionUploads[0].batch.batchId,
        repo.sessionUploads[1].batch.batchId,
      );

      provider.dispose();
    });

    test('10. Logout disconnects band and resets SESSION_REQUIRED; leftover unassigned batches do not trigger bootstrap while disconnected', () async {
      repo.onBootstrapUpload = (_) async {
        throw const ApiException(
          'No unique assignment.',
          code: 'SESSION_REQUIRED',
          statusCode: 409,
        );
      };

      final provider = buildProvider();
      await pumpMicrotasks();
      await wearable.connect();
      await pumpMicrotasks();

      wearable.emitPacket(makePacket(1));
      await pumpMicrotasks();

      expect(wearable.currentState, WearableConnectionState.connected);
      expect(provider.requiresManualStart, isTrue);
      expect(repo.bootstrapCalls, 1);

      // Logout employee 1 -> disconnects band and clears SESSION_REQUIRED banner
      await provider.onAuthChanged(isAuthenticated: false);
      await pumpMicrotasks();
      expect(wearable.currentState, WearableConnectionState.disconnected);
      expect(provider.requiresManualStart, isFalse);

      // Login employee 2 -> band remains disconnected, and leftover queued batch
      // from employee 1 does NOT call bootstrap or show SESSION_REQUIRED
      await provider.onAuthChanged(isAuthenticated: true, userId: 2);
      await syncService.syncOnce(ignoreBackoff: true);
      await pumpMicrotasks();

      expect(wearable.currentState, WearableConnectionState.disconnected);
      expect(provider.requiresManualStart, isFalse);
      expect(repo.bootstrapCalls, 1);

      provider.dispose();
    });
  });

  group('SettingsScreen & HomeScreen Session UI Tests', () {
    testWidgets('SettingsScreen Start/End button, End confirmation cancel vs confirm, and ShiftType picker', (tester) async {
      final repo = FakeDataRepository();
      repo.onStartSession = (shiftTypeId) async {
        if (shiftTypeId == null) {
          throw const ApiException(
            'Select shift type',
            code: 'SHIFT_TYPE_SELECTION_REQUIRED',
            statusCode: 409,
          );
        }
        final session = ShiftSession(
          id: 555,
          userId: 1,
          shiftTypeId: shiftTypeId,
          shiftDate: '2026-12-04',
          startedAt: DateTime.utc(2026, 12, 4, 8, 0),
          status: 'ACTIVE',
          startMethod: 'MANUAL',
        );
        repo.serverActiveSession = session;
        return session;
      };

      final wearable = FakeWearableSource();
      final authProvider = AuthProvider(authRepository: MockAuthRepository());
      final sessionProvider = ShiftSessionProvider(
        dataRepository: repo,
        wearableSource: wearable,
      );
      await tester.runAsync(pumpMicrotasks);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: authProvider),
            ChangeNotifierProvider<ShiftSessionProvider>.value(
              value: sessionProvider,
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Start session'), findsOneWidget);
      expect(find.text('End session'), findsNothing);

      // Tap Start session -> triggers SHIFT_TYPE_SELECTION_REQUIRED -> opens picker
      await tester.tap(find.text('Start session'));
      await tester.runAsync(pumpMicrotasks);
      await tester.pump();

      expect(find.text('Select Shift Type'), findsOneWidget);
      expect(find.text('Morning Shift'), findsOneWidget);

      await tester.tap(find.text('Morning Shift'));
      await tester.runAsync(pumpMicrotasks);
      await tester.pump();

      expect(sessionProvider.hasActiveSession, isTrue);
      expect(find.text('End session'), findsOneWidget);

      // Tap End session -> confirmation dialog appears; Cancel makes no API call
      await tester.tap(find.text('End session'));
      await tester.pump();
      expect(find.text('End session?'), findsOneWidget);
      expect(
        find.textContaining('stop uploading new sensor data'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(repo.endCalls, 0);
      expect(sessionProvider.hasActiveSession, isTrue);

      // Tap End session -> Confirm ends the session
      await tester.tap(find.text('End session'));
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'End session'),
        ),
      );
      await tester.runAsync(pumpMicrotasks);
      await tester.pump();

      expect(repo.endCalls, 1);
      expect(sessionProvider.hasActiveSession, isFalse);
      expect(find.text('Start session'), findsOneWidget);

      sessionProvider.dispose();
      wearable.dispose();
      authProvider.dispose();
    });

    testWidgets('HomeScreen displays manual-start CTA with neutral copy on SESSION_REQUIRED', (tester) async {
      final repo = FakeDataRepository();
      repo.onBootstrapUpload = (_) async {
        throw const ApiException(
          'No unique assignment.',
          code: 'SESSION_REQUIRED',
          statusCode: 409,
        );
      };

      final wearable = FakeWearableSource();
      final homeProvider = HomeProvider(
        wearableSource: wearable,
        dataRepository: repo,
        userId: 1,
      );
      final sessionProvider = ShiftSessionProvider(
        dataRepository: repo,
        wearableSource: wearable,
        sensorBatchFlushThreshold: 1,
      );

      await tester.runAsync(() async {
        await pumpMicrotasks();
        await wearable.connect();
        await pumpMicrotasks();
      });
      await tester.pump();
      await tester.runAsync(() async {
        wearable.emitPacket(makePacket(1));
        await pumpMicrotasks();
      });
      await tester.pump();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<HomeProvider>.value(value: homeProvider),
            ChangeNotifierProvider<ShiftSessionProvider>.value(
              value: sessionProvider,
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const HomeScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        find.text('No unique shift assignment was available'),
        findsOneWidget,
      );
      expect(find.text('Start session'), findsOneWidget);

      // Tapping Start session starts manual session and removes CTA
      await tester.tap(find.text('Start session'));
      await tester.runAsync(pumpMicrotasks);
      await tester.pump();

      expect(sessionProvider.hasActiveSession, isTrue);
      expect(
        find.text('No unique shift assignment was available'),
        findsNothing,
      );

      homeProvider.dispose();
      sessionProvider.dispose();
      wearable.dispose();
    });
  });
}
