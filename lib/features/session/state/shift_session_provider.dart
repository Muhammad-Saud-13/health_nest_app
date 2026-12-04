import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/exceptions.dart';
import '../../../core/utils/uuid.dart';
import '../../../data/models/sensor_batch.dart';
import '../../../data/models/sensor_packet.dart';
import '../../../data/models/shift_session.dart';
import '../../../data/models/shift_type.dart';
import '../../../data/repositories/data_repository.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/offline_sync_service.dart';
import '../../../data/sources/wearable_source.dart';

/// Explicit UI states for the shift session lifecycle.
enum ShiftSessionUiState {
  loading,
  noActive,
  active,
  starting,
  selectingShiftType,
  ending,
}

/// Coordinates shift-session lifecycle (AUTO & MANUAL), shift-type selection,
/// end confirmation flow, and sensor-batch routing/queuing.
class ShiftSessionProvider extends ChangeNotifier {
  ShiftSessionProvider({
    required DataRepository dataRepository,
    required WearableSource wearableSource,
    OfflineSyncService? offlineSyncService,
    ConnectivityService? connectivityService,
    int userId = 1,
    bool isAuthenticated = true,
    this.sensorBatchFlushThreshold = 5,
    this.sensorBatchFlushInterval = const Duration(seconds: 5),
    this.onUnauthorized,
  }) : _dataRepo = dataRepository,
       _wearableSource = wearableSource,
       _offlineSyncService = offlineSyncService,
       _connectivityService = connectivityService,
       _userId = userId,
       _isAuthenticated = isAuthenticated {
    _init();
  }

  final DataRepository _dataRepo;
  final WearableSource _wearableSource;
  final OfflineSyncService? _offlineSyncService;
  final ConnectivityService? _connectivityService;
  final int sensorBatchFlushThreshold;
  final Duration sensorBatchFlushInterval;
  final void Function(String? message)? onUnauthorized;

  int _userId;
  bool _isAuthenticated;

  StreamSubscription<WearableConnectionState>? _connectionSub;
  StreamSubscription<SensorPacket>? _sensorSub;
  StreamSubscription<ConnectivityStatus>? _connectivitySub;
  Timer? _flushTimer;

  // ---------------------------------------------------------------------------
  // Session State
  // ---------------------------------------------------------------------------

  ShiftSessionUiState _state = ShiftSessionUiState.noActive;
  ShiftSessionUiState get state => _state;

  ShiftSession? _activeSession;
  ShiftSession? get activeSession => _activeSession;

  ShiftSession? _lastEndedSession;
  ShiftSession? get lastEndedSession => _lastEndedSession;

  List<ShiftType> _availableShiftTypes = const [];
  List<ShiftType> get availableShiftTypes =>
      List.unmodifiable(_availableShiftTypes);

  bool _requiresManualStart = false;
  bool get requiresManualStart => _requiresManualStart;

  bool _suppressAutoStart = false;
  bool get suppressAutoStart => _suppressAutoStart;

  bool _isOffline = false;
  bool get isOffline => _isOffline;

  bool _isUncertainOutcome = false;
  bool get isUncertainOutcome => _isUncertainOutcome;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  final List<SensorPacketRejection> _rejectedPackets = [];
  List<SensorPacketRejection> get rejectedPackets =>
      List.unmodifiable(_rejectedPackets);

  final List<SensorPacket> _pendingPackets = [];
  int get bufferedPacketCount => _pendingPackets.length;
  int get queuedBatchCount => _offlineSyncService?.pendingApiBatchCount ?? 0;

  bool _wasDisconnected = false;
  bool _isDisposed = false;
  bool _isRefreshing = false;
  bool _isFlushing = false;

  bool get hasActiveSession =>
      _activeSession != null && _activeSession!.isActive;

  bool get isBusy =>
      _state == ShiftSessionUiState.loading ||
      _state == ShiftSessionUiState.starting ||
      _state == ShiftSessionUiState.ending;

  String get statusLabel {
    switch (_state) {
      case ShiftSessionUiState.loading:
        return 'Checking session...';
      case ShiftSessionUiState.starting:
        return 'Starting session...';
      case ShiftSessionUiState.selectingShiftType:
        return 'Select shift type';
      case ShiftSessionUiState.ending:
        return 'Ending session...';
      case ShiftSessionUiState.active:
        final method = _activeSession?.isAuto == true ? 'Auto' : 'Manual';
        return 'Active ($method)';
      case ShiftSessionUiState.noActive:
        if (_isOffline && _isUncertainOutcome) {
          return 'Offline (status unconfirmed)';
        }
        if (_lastEndedSession?.isAutoClosed == true) {
          return 'Session auto-closed';
        }
        if (_lastEndedSession?.isClosed == true) {
          return 'Session closed';
        }
        return 'No active session';
    }
  }

  /// Formatted start time for UI display, e.g. `8:00 AM`.
  String? get formattedStartTime {
    final startedAt = _activeSession?.startedAt.toLocal();
    if (startedAt == null) return null;
    final hour = startedAt.hour;
    final minute = startedAt.minute.toString().padLeft(2, '0');
    final period = hour >= 12 ? 'PM' : 'AM';
    final displayHour = hour == 0 ? 12 : (hour > 12 ? hour - 12 : hour);
    return '$displayHour:$minute $period';
  }

  // ---------------------------------------------------------------------------
  // Lifecycle & Auth / App / Band Synchronization
  // ---------------------------------------------------------------------------

  void _init() {
    _offlineSyncService?.batchUploadHandler = _uploadQueuedBatch;
    _isOffline =
        _connectivityService?.currentStatus == ConnectivityStatus.offline;

    _connectivitySub = _connectivityService?.statusStream.listen((status) {
      _isOffline = status == ConnectivityStatus.offline;
      if (status == ConnectivityStatus.online &&
          _isAuthenticated &&
          _isUncertainOutcome) {
        refreshActiveSession();
      }
      _safeNotify();
    });

    _wasDisconnected =
        _wearableSource.currentState != WearableConnectionState.connected;

    _connectionSub = _wearableSource.connectionStateStream.listen((connState) {
      if (connState == WearableConnectionState.disconnected) {
        _wasDisconnected = true;
        _requiresManualStart = false;
        _pendingPackets.clear();
        _safeNotify();
      } else if (connState == WearableConnectionState.reconnecting) {
        _wasDisconnected = true;
      } else if (connState == WearableConnectionState.connected) {
        if (_wasDisconnected) {
          _wasDisconnected = false;
          _suppressAutoStart = false;
          _requiresManualStart = false;
        }
        if (_isAuthenticated) {
          refreshActiveSession();
        }
      }
    });

    _sensorSub = _wearableSource.sensorStream.listen(_onSensorPacket);

    _flushTimer = Timer.periodic(sensorBatchFlushInterval, (_) {
      if (_pendingPackets.isNotEmpty && _isAuthenticated) {
        flushSensorBuffer();
      }
    });

    if (_isAuthenticated) {
      refreshActiveSession();
    }
  }

  /// Update authentication state (called when user logs in, restores, or logs out).
  Future<void> onAuthChanged({
    required bool isAuthenticated,
    int? userId,
  }) async {
    final authChanged =
        _isAuthenticated != isAuthenticated ||
        (userId != null && userId != _userId);
    _isAuthenticated = isAuthenticated;
    if (userId != null) {
      _userId = userId;
    }

    if (!isAuthenticated) {
      _activeSession = null;
      _lastEndedSession = null;
      _availableShiftTypes = const [];
      _requiresManualStart = false;
      _suppressAutoStart = false;
      _isUncertainOutcome = false;
      _errorMessage = null;
      _rejectedPackets.clear();
      _pendingPackets.clear();
      _wasDisconnected = true;
      _state = ShiftSessionUiState.noActive;
      if (_wearableSource.currentState != WearableConnectionState.disconnected) {
        unawaited(_wearableSource.disconnect());
      }
      _safeNotify();
      return;
    }

    if (authChanged) {
      _requiresManualStart = false;
      _suppressAutoStart = false;
      _lastEndedSession = null;
      _errorMessage = null;
      _rejectedPackets.clear();
      _pendingPackets.clear();
      await refreshActiveSession();
    }
  }

  /// Call when app returns to foreground (`AppLifecycleState.resumed`).
  Future<void> onAppResumed() async {
    if (!_isAuthenticated) return;
    await refreshActiveSession();
  }

  /// Refresh active session from the authoritative server endpoint.
  Future<void> refreshActiveSession() async {
    if (!_isAuthenticated || _isRefreshing) return;
    _isRefreshing = true;

    final previousSession = _activeSession;
    final canUpdateLoadingState =
        _state != ShiftSessionUiState.starting &&
        _state != ShiftSessionUiState.ending &&
        _state != ShiftSessionUiState.selectingShiftType;

    if (canUpdateLoadingState && previousSession == null) {
      _state = ShiftSessionUiState.loading;
      _safeNotify();
    }

    try {
      final serverSession = await _dataRepo.getActiveShiftSession(
        userId: _userId,
      );

      _isOffline = false;
      _isUncertainOutcome = false;

      if (serverSession != null && serverSession.isActive) {
        _activeSession = serverSession;
        _lastEndedSession = null;
        _requiresManualStart = false;
        _suppressAutoStart = false;
        _errorMessage = null;
        _state = ShiftSessionUiState.active;
        _safeNotify();
        await _flushAndSyncAfterSessionReady();
      } else {
        if (serverSession != null && !serverSession.isActive) {
          _lastEndedSession = serverSession;
        } else if (previousSession != null) {
          // Server applied lazy auto-close or closed the previous session.
          _lastEndedSession = previousSession.copyWith(
            status: 'AUTO_CLOSED',
            endedAt: DateTime.now().toUtc(),
          );
        }

        if (previousSession != null) {
          // Stop uploading new sensor data and do not silently recreate a session
          // just because the band stays connected.
          _suppressAutoStart = true;
          _pendingPackets.clear();
        }

        _activeSession = null;
        if (canUpdateLoadingState) {
          _state = ShiftSessionUiState.noActive;
        }
        _safeNotify();
      }
    } on AuthException catch (e) {
      _handleAuthError(e);
    } on NetworkException {
      _isOffline = true;
      _isUncertainOutcome = true;
      _errorMessage =
          'Offline or unable to reach server. Session state is unconfirmed.';
      if (canUpdateLoadingState) {
        _state = previousSession != null
            ? ShiftSessionUiState.active
            : ShiftSessionUiState.noActive;
      }
      _safeNotify();
    } on AppException catch (e) {
      _errorMessage = e.message;
      if (canUpdateLoadingState) {
        _state = previousSession != null
            ? ShiftSessionUiState.active
            : ShiftSessionUiState.noActive;
      }
      _safeNotify();
    } finally {
      _isRefreshing = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Manual Start Flow
  // ---------------------------------------------------------------------------

  /// Start a manual shift session.
  ///
  /// When [shiftTypeId] is null, follows the race-safe contract flow:
  /// 1. Check `GET /api/v1/me/shift-sessions/active` first.
  /// 2. Call `POST /api/v1/me/shift-sessions` with `{"start_method":"MANUAL"}`.
  /// 3. On `409 SHIFT_TYPE_SELECTION_REQUIRED`, load `GET /api/v1/me/shift-types`
  ///    and enter [ShiftSessionUiState.selectingShiftType] (or error if empty).
  /// 4. When retried with [shiftTypeId], never loops if `SHIFT_TYPE_SELECTION_REQUIRED`
  ///    is returned again.
  Future<bool> startManualSession({int? shiftTypeId}) async {
    if (!_isAuthenticated) return false;
    if (isBusy) return false;
    if (shiftTypeId == null &&
        _state == ShiftSessionUiState.selectingShiftType) {
      return false;
    }

    if (_connectivityService?.currentStatus == ConnectivityStatus.offline) {
      _isOffline = true;
      _isUncertainOutcome = true;
      _errorMessage =
          'You are offline. Connect to the internet to start a session.';
      _safeNotify();
      return false;
    }

    _errorMessage = null;
    _isUncertainOutcome = false;
    _isOffline = false;
    _state = ShiftSessionUiState.starting;
    _safeNotify();

    // Race-safe initial check before creating a new manual session.
    if (shiftTypeId == null) {
      try {
        final existing = await _dataRepo.getActiveShiftSession(userId: _userId);
        if (existing != null && existing.isActive) {
          _adoptActiveSession(existing);
          await _flushAndSyncAfterSessionReady();
          return true;
        }
      } on AuthException catch (e) {
        _handleAuthError(e);
        return false;
      } on NetworkException {
        _isOffline = true;
        _isUncertainOutcome = true;
        _state = ShiftSessionUiState.noActive;
        _errorMessage =
            'Unable to confirm current session status. Check your connection and try again.';
        _safeNotify();
        return false;
      } on AppException catch (e) {
        _state = ShiftSessionUiState.noActive;
        _errorMessage = e.message;
        _safeNotify();
        return false;
      }
    }

    try {
      final created = await _dataRepo.startShiftSession(
        userId: _userId,
        startMethod: 'MANUAL',
        shiftTypeId: shiftTypeId,
      );
      _adoptActiveSession(created);
      await _flushAndSyncAfterSessionReady();
      return true;
    } on ApiException catch (e) {
      if (e.code == 'SESSION_ALREADY_ACTIVE') {
        return await _recoverActiveSessionOnConflict();
      }

      if (e.code == 'SHIFT_TYPE_SELECTION_REQUIRED') {
        if (shiftTypeId != null) {
          // Stop retrying; do not loop or silently choose another type.
          _availableShiftTypes = const [];
          _state = ShiftSessionUiState.noActive;
          _errorMessage =
              'Your shift cannot be identified unambiguously. Please contact your supervisor or Human Resources.';
          _safeNotify();
          return false;
        }
        return await _loadShiftTypesForPicker();
      }

      _availableShiftTypes = const [];
      _state = ShiftSessionUiState.noActive;
      _errorMessage = e.message;
      _safeNotify();
      return false;
    } on AuthException catch (e) {
      _handleAuthError(e);
      return false;
    } on NetworkException {
      return await _reconcileUncertainStart();
    } on AppException catch (e) {
      _availableShiftTypes = const [];
      _state = ShiftSessionUiState.noActive;
      _errorMessage = e.message;
      _safeNotify();
      return false;
    }
  }

  void cancelShiftTypeSelection() {
    if (_state != ShiftSessionUiState.selectingShiftType) return;
    _availableShiftTypes = const [];
    _state = _activeSession != null
        ? ShiftSessionUiState.active
        : ShiftSessionUiState.noActive;
    _safeNotify();
  }

  Future<bool> _loadShiftTypesForPicker() async {
    try {
      final types = await _dataRepo.getShiftTypes();
      if (types.isEmpty) {
        _availableShiftTypes = const [];
        _state = ShiftSessionUiState.noActive;
        _errorMessage =
            'No shift types are available for your account, so a manual session cannot be started. Please contact Human Resources or your shift supervisor.';
        _safeNotify();
        return false;
      }
      _availableShiftTypes = types;
      _state = ShiftSessionUiState.selectingShiftType;
      _safeNotify();
      return false;
    } on AuthException catch (e) {
      _handleAuthError(e);
      return false;
    } on NetworkException {
      _isOffline = true;
      _isUncertainOutcome = true;
      _state = ShiftSessionUiState.noActive;
      _errorMessage =
          'Could not load shift types while offline. Check your connection and try again.';
      _safeNotify();
      return false;
    } on AppException catch (e) {
      _state = ShiftSessionUiState.noActive;
      _errorMessage = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<bool> _recoverActiveSessionOnConflict() async {
    try {
      final serverSession = await _dataRepo.getActiveShiftSession(
        userId: _userId,
      );
      if (serverSession != null && serverSession.isActive) {
        _adoptActiveSession(serverSession);
        await _flushAndSyncAfterSessionReady();
        return true;
      }
      _activeSession = null;
      _state = ShiftSessionUiState.noActive;
      _errorMessage =
          'Session state changed on the server. Please try starting again.';
      _safeNotify();
      return false;
    } on AuthException catch (e) {
      _handleAuthError(e);
      return false;
    } on NetworkException {
      _isOffline = true;
      _isUncertainOutcome = true;
      _state = ShiftSessionUiState.noActive;
      _errorMessage =
          'Could not confirm the active session on the server. Please refresh when online.';
      _safeNotify();
      return false;
    } on AppException catch (e) {
      _state = ShiftSessionUiState.noActive;
      _errorMessage = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<bool> _reconcileUncertainStart() async {
    try {
      final serverSession = await _dataRepo.getActiveShiftSession(
        userId: _userId,
      );
      if (serverSession != null && serverSession.isActive) {
        _adoptActiveSession(serverSession);
        await _flushAndSyncAfterSessionReady();
        return true;
      }
      _activeSession = null;
      _state = ShiftSessionUiState.noActive;
      _isUncertainOutcome = true;
      _errorMessage =
          'Connection was interrupted while starting the session. Confirmed no active session on server.';
      _safeNotify();
      return false;
    } on AuthException catch (e) {
      _handleAuthError(e);
      return false;
    } on AppException {
      _activeSession = null;
      _state = ShiftSessionUiState.noActive;
      _isOffline = true;
      _isUncertainOutcome = true;
      _errorMessage =
          'Connection dropped while starting the session and outcome is unknown. Refresh when online before retrying.';
      _safeNotify();
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // End Session Flow (Online only; never optimistic)
  // ---------------------------------------------------------------------------

  Future<bool> endActiveSession() async {
    if (!_isAuthenticated) return false;
    final current = _activeSession;
    if (current == null || isBusy) return false;

    if (_connectivityService?.currentStatus == ConnectivityStatus.offline) {
      _isOffline = true;
      _isUncertainOutcome = true;
      _errorMessage =
          'You are offline. Ending a session requires an internet connection.';
      _safeNotify();
      return false;
    }

    _errorMessage = null;
    _isUncertainOutcome = false;
    _isOffline = false;
    _state = ShiftSessionUiState.ending;
    _safeNotify();

    try {
      final ended = await _dataRepo.endShiftSession(sessionId: current.id);
      _lastEndedSession = ended;
      _activeSession = null;
      _suppressAutoStart = true;
      _pendingPackets.clear();
      _state = ShiftSessionUiState.noActive;
      _safeNotify();

      // Confirm authoritative server state after end.
      await _confirmAfterEnd();
      return true;
    } on ApiException catch (e) {
      if (e.code == 'SESSION_NOT_FOUND') {
        _activeSession = null;
        _state = ShiftSessionUiState.noActive;
        _errorMessage = e.message;
        _safeNotify();
        await refreshActiveSession();
        return false;
      }
      _state = ShiftSessionUiState.active;
      _errorMessage = e.message;
      _safeNotify();
      return false;
    } on AuthException catch (e) {
      _handleAuthError(e);
      return false;
    } on NetworkException {
      return await _reconcileUncertainEnd(current);
    } on AppException catch (e) {
      _state = ShiftSessionUiState.active;
      _errorMessage = e.message;
      _safeNotify();
      return false;
    }
  }

  Future<void> _confirmAfterEnd() async {
    try {
      final serverSession = await _dataRepo.getActiveShiftSession(
        userId: _userId,
      );
      if (serverSession != null && serverSession.isActive) {
        _activeSession = serverSession;
        _state = ShiftSessionUiState.active;
        _suppressAutoStart = false;
      } else {
        _activeSession = null;
        _state = ShiftSessionUiState.noActive;
      }
      _safeNotify();
    } on AuthException catch (e) {
      _handleAuthError(e);
    } on AppException {
      // End response itself succeeded; keep ended state if follow-up read drops.
    }
  }

  Future<bool> _reconcileUncertainEnd(ShiftSession previous) async {
    try {
      final serverSession = await _dataRepo.getActiveShiftSession(
        userId: _userId,
      );
      if (serverSession == null || !serverSession.isActive) {
        _lastEndedSession =
            serverSession ?? previous.copyWith(status: 'CLOSED');
        _activeSession = null;
        _suppressAutoStart = true;
        _pendingPackets.clear();
        _state = ShiftSessionUiState.noActive;
        _safeNotify();
        return true;
      }
      _activeSession = serverSession;
      _state = ShiftSessionUiState.active;
      _isUncertainOutcome = true;
      _errorMessage =
          'Connection dropped while ending the session. The session is still active.';
      _safeNotify();
      return false;
    } on AuthException catch (e) {
      _handleAuthError(e);
      return false;
    } on AppException {
      // Never mark ended optimistically when confirmation is unreachable.
      _activeSession = previous;
      _state = ShiftSessionUiState.active;
      _isOffline = true;
      _isUncertainOutcome = true;
      _errorMessage =
          'Connection lost while ending the session. Outcome is unknown — refresh once online.';
      _safeNotify();
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Sensor Stream Batching, Bootstrap & Queued Uploads
  // ---------------------------------------------------------------------------

  void _onSensorPacket(SensorPacket packet) {
    if (!_isAuthenticated) return;
    if (_wearableSource.currentState != WearableConnectionState.connected) {
      return;
    }
    if (_suppressAutoStart && !hasActiveSession) {
      // Stop uploading new sensor data after a session has ended while the
      // wristband stays connected.
      return;
    }

    _pendingPackets.add(packet);

    final shouldBootstrapImmediately =
        !hasActiveSession &&
        !_requiresManualStart &&
        _state != ShiftSessionUiState.loading &&
        _pendingPackets.length == 1;

    if (shouldBootstrapImmediately ||
        _pendingPackets.length >= sensorBatchFlushThreshold) {
      flushSensorBuffer();
    }
  }

  /// Flush buffered sensor packets into persisted idempotent batch(es) and
  /// trigger upload when online and permitted.
  Future<void> flushSensorBuffer() async {
    if (_isFlushing || _pendingPackets.isEmpty || !_isAuthenticated) return;
    if (_state == ShiftSessionUiState.loading) return;

    _isFlushing = true;
    try {
      while (_pendingPackets.isNotEmpty) {
        if (_suppressAutoStart && !hasActiveSession) {
          _pendingPackets.clear();
          break;
        }

        final count = _pendingPackets.length > kMaxSensorBatchPackets
            ? kMaxSensorBatchPackets
            : _pendingPackets.length;
        final chunk = _pendingPackets.sublist(0, count);
        _pendingPackets.removeRange(0, count);

        final batch = SensorBatchRequest(
          batchId: UuidGenerator.v4(),
          packets: List<SensorPacket>.from(chunk),
        );

        final syncService = _offlineSyncService;
        if (syncService != null) {
          await syncService.enqueueApiSensorBatch(
            batch,
            sessionId: _activeSession?.id,
            userId: _userId,
          );
        } else {
          final outcome = await _uploadQueuedBatch(
            QueuedSensorBatch(
              queueItemId: 0,
              batch: batch,
              sessionId: _activeSession?.id,
              userId: _userId,
              createdAt: DateTime.now(),
            ),
          );
          if (outcome.disposition == BatchUploadDisposition.sessionRequired ||
              outcome.disposition == BatchUploadDisposition.retryableFailure) {
            break;
          }
        }
      }

      if (_offlineSyncService != null &&
          _connectivityService?.currentStatus != ConnectivityStatus.offline &&
          !( !hasActiveSession && _requiresManualStart)) {
        await _offlineSyncService.syncAll(ignoreBackoff: true);
      }
    } finally {
      _isFlushing = false;
      _safeNotify();
    }
  }

  Future<BatchUploadOutcome> _uploadQueuedBatch(
    QueuedSensorBatch queued,
  ) async {
    if (!_isAuthenticated) {
      return const BatchUploadOutcome.unauthorized('Authentication required.');
    }

    if (queued.userId != null && queued.userId != _userId) {
      return const BatchUploadOutcome.differentUser();
    }

    if (_connectivityService?.currentStatus == ConnectivityStatus.offline) {
      return const BatchUploadOutcome.retryableFailure(
        'Device is offline; sensor batch queued.',
      );
    }

    final targetSessionId = queued.sessionId ?? _activeSession?.id;

    if (targetSessionId == null &&
        _wearableSource.currentState != WearableConnectionState.connected) {
      // Do not hit bootstrap or set SESSION_REQUIRED while no band is connected.
      return const BatchUploadOutcome.retryableFailure(
        'Wristband is disconnected.',
      );
    }

    if (targetSessionId != null) {
      try {
        final result = await _dataRepo.uploadSessionSensorBatch(
          sessionId: targetSessionId,
          batch: queued.batch,
        );
        if (result.hasRejections) {
          _recordRejections(result.rejected);
        }
        _isOffline = false;
        _safeNotify();
        return BatchUploadOutcome.uploaded(
          sessionId: targetSessionId,
          rejected: result.rejected,
        );
      } on ApiException catch (e) {
        return await _mapApiUploadError(e);
      } on AuthException catch (e) {
        _handleAuthError(e);
        return BatchUploadOutcome.unauthorized(e.message);
      } on NetworkException catch (e) {
        _isOffline = true;
        _safeNotify();
        return BatchUploadOutcome.retryableFailure(e.message);
      } on AppException catch (e) {
        return BatchUploadOutcome.permanentFailure(e.message);
      }
    }

    // No session ID yet: do not call bootstrap if suppressed or already blocked.
    if (_suppressAutoStart) {
      return const BatchUploadOutcome.sessionRequired(
        'Session ended; automatic restart is suppressed.',
      );
    }
    if (_requiresManualStart) {
      return const BatchUploadOutcome.sessionRequired(
        'No unique shift assignment was available.',
      );
    }

    try {
      final result = await _dataRepo.uploadBootstrapSensorBatch(queued.batch);
      _isOffline = false;

      if (result.hasRejections) {
        _recordRejections(result.rejected);
      }

      if (result.sessionId != null) {
        // Bootstrap created or reused an active session; switch subsequent
        // uploads to the session-scoped route immediately.
        _requiresManualStart = false;
        _suppressAutoStart = false;
        if (_activeSession == null || _activeSession!.id != result.sessionId) {
          final firstTs = queued.batch.packets.first.timestamp.toUtc();
          _activeSession = ShiftSession(
            id: result.sessionId!,
            userId: _userId,
            shiftDate:
                '${firstTs.year}-${firstTs.month.toString().padLeft(2, '0')}-${firstTs.day.toString().padLeft(2, '0')}',
            startedAt: firstTs,
            status: 'ACTIVE',
            startMethod: 'AUTO',
          );
          _state = ShiftSessionUiState.active;
          _safeNotify();
          // Fetch full authoritative session details in background.
          unawaited(refreshActiveSession());
        }
      }

      _safeNotify();
      return BatchUploadOutcome.uploaded(
        sessionId: result.sessionId,
        rejected: result.rejected,
      );
    } on ApiException catch (e) {
      return await _mapApiUploadError(e);
    } on AuthException catch (e) {
      _handleAuthError(e);
      return BatchUploadOutcome.unauthorized(e.message);
    } on NetworkException catch (e) {
      _isOffline = true;
      _safeNotify();
      return BatchUploadOutcome.retryableFailure(e.message);
    } on AppException catch (e) {
      return BatchUploadOutcome.permanentFailure(e.message);
    }
  }

  Future<BatchUploadOutcome> _mapApiUploadError(ApiException e) async {
    if (e.code == 'SESSION_REQUIRED') {
      _requiresManualStart = true;
      _safeNotify();
      return BatchUploadOutcome.sessionRequired(e.message);
    }
    if (e.code == 'SESSION_NOT_FOUND' ||
        e.code == 'SESSION_NOT_ACCEPTING_DATA') {
      _errorMessage = e.message;
      _safeNotify();
      return BatchUploadOutcome.permanentFailure(e.message);
    }
    if (e.code == 'INVALID_SENSOR_BATCH' ||
        e.code == 'VALIDATION_JSON_INVALID' ||
        e.code == 'INGEST_BATCH_TOO_LARGE' ||
        e.code == 'VALIDATION_ERROR' ||
        e.code == 'AUTH_FORBIDDEN') {
      _errorMessage = e.message;
      _safeNotify();
      return BatchUploadOutcome.permanentFailure(e.message);
    }
    if (e.isRetryable) {
      return BatchUploadOutcome.retryableFailure(e.message);
    }
    return BatchUploadOutcome.permanentFailure(e.message);
  }

  Future<void> _flushAndSyncAfterSessionReady() async {
    if (_pendingPackets.isNotEmpty) {
      await flushSensorBuffer();
    } else if (_offlineSyncService != null &&
        _connectivityService?.currentStatus != ConnectivityStatus.offline) {
      await _offlineSyncService.syncAll(ignoreBackoff: true);
    }
  }

  void _adoptActiveSession(ShiftSession session) {
    _activeSession = session;
    _lastEndedSession = null;
    _availableShiftTypes = const [];
    _requiresManualStart = false;
    _suppressAutoStart = false;
    _isUncertainOutcome = false;
    _isOffline = false;
    _errorMessage = null;
    _state = ShiftSessionUiState.active;
    _safeNotify();
  }

  void _recordRejections(List<SensorPacketRejection> rejections) {
    _rejectedPackets.addAll(rejections);
    _safeNotify();
  }

  void clearError() {
    _errorMessage = null;
    _safeNotify();
  }

  void clearRejections() {
    _rejectedPackets.clear();
    _offlineSyncService?.clearRejections();
    _safeNotify();
  }

  void _handleAuthError(AuthException e) {
    _activeSession = null;
    _availableShiftTypes = const [];
    _state = ShiftSessionUiState.noActive;
    _errorMessage = e.message;
    _safeNotify();
    onUnauthorized?.call(e.message);
  }

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _flushTimer?.cancel();
    _connectionSub?.cancel();
    _sensorSub?.cancel();
    _connectivitySub?.cancel();
    if (_offlineSyncService?.batchUploadHandler == _uploadQueuedBatch) {
      _offlineSyncService?.batchUploadHandler = null;
    }
    super.dispose();
  }
}
