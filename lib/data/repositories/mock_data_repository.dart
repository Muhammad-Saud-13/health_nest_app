import 'dart:math';

import '../../core/errors/exceptions.dart';
import '../models/alert.dart';
import '../models/check_in.dart';
import '../models/classification.dart';
import '../models/sensor_batch.dart';
import '../models/shift_session.dart';
import '../models/shift_type.dart';
import '../models/spo2_reading.dart';
import 'data_repository.dart';

/// Mock implementation of [DataRepository] providing canned history and
/// scripted current-shift classification states for the FYP demo.
class MockDataRepository implements DataRepository {
  static const Duration _demoCalibrationDuration = Duration(seconds: 15);
  static const Duration _demoStressDelay = Duration(seconds: 45);

  ShiftSession? _activeSession;
  int? _scriptedSessionId;
  final List<CheckIn> _checkIns = [];
  final List<Alert> _alerts = [];
  final List<Classification> _classifications = [];
  final List<Spo2Reading> _spo2Readings = [];
  final Map<String, SensorBatchResult> _processedBatches = {};

  bool autoStartEligible;
  bool requireShiftTypeSelection;
  bool simulateAutoClosedOnEnd;
  List<ShiftType> mockShiftTypes;

  MockDataRepository({
    bool initialActiveSession = true,
    this.autoStartEligible = true,
    this.requireShiftTypeSelection = false,
    this.simulateAutoClosedOnEnd = false,
    List<ShiftType>? shiftTypes,
  }) : mockShiftTypes = shiftTypes ?? _defaultShiftTypes() {
    _initializeCannedData(initialActiveSession: initialActiveSession);
  }

  static List<ShiftType> _defaultShiftTypes() => const [
    ShiftType(
      id: 1,
      name: 'Morning Shift',
      startTime: '08:00:00',
      endTime: '16:00:00',
      crossesMidnight: false,
    ),
    ShiftType(
      id: 2,
      name: 'Afternoon Shift',
      startTime: '16:00:00',
      endTime: '00:00:00',
      crossesMidnight: true,
    ),
    ShiftType(
      id: 3,
      name: 'Night Shift',
      startTime: '00:00:00',
      endTime: '08:00:00',
      crossesMidnight: false,
    ),
  ];

  void _initializeCannedData({required bool initialActiveSession}) {
    final now = DateTime.now();

    if (initialActiveSession) {
      _activeSession = ShiftSession(
        id: 101,
        userId: 1,
        shiftTypeId: 1,
        assignmentId: 22,
        departmentId: 101,
        shiftDate:
            '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}',
        startedAt: now.subtract(const Duration(hours: 2)),
        status: 'ACTIVE',
        startMethod: 'MANUAL',
        baselineTemp: 36.4,
        baselineStatus: 'DONE',
        baselineWindowCount: 12,
      );
    }

    final random = Random(42);
    for (int i = 24; i >= 0; i--) {
      final windowStart = now.subtract(Duration(hours: i));
      final windowEnd = windowStart.add(const Duration(minutes: 5));

      final isStressWindow = (i == 3 || i == 4 || i == 14);

      final double hr = isStressWindow
          ? 104.0 + random.nextDouble() * 8.0
          : 70.0 + random.nextDouble() * 8.0;

      final double rmssd = isStressWindow
          ? 22.0 + random.nextDouble() * 6.0
          : 54.0 + random.nextDouble() * 12.0;

      final double stressProb = isStressWindow
          ? 0.88 + random.nextDouble() * 0.08
          : 0.15 + random.nextDouble() * 0.20;

      final classification = Classification(
        id: 1000 + i,
        sessionId: 101,
        userId: 1,
        windowStart: windowStart,
        windowEnd: windowEnd,
        hrMean: double.parse(hr.toStringAsFixed(1)),
        rmssd: double.parse(rmssd.toStringAsFixed(1)),
        sma: isStressWindow ? 1.4 : 0.8,
        tempMean: 36.5,
        tempDelta: isStressWindow ? 0.3 : 0.0,
        label: isStressWindow ? 'STRESSED' : 'CALM',
        stressProb: double.parse(stressProb.toStringAsFixed(2)),
        isCalibrating: false,
      );

      _classifications.add(classification);

      final spo2Val = (i == 3) ? 94.0 : 97.0 + (random.nextDouble() * 2.0);
      _spo2Readings.add(
        Spo2Reading(
          id: 500 + i,
          sessionId: 101,
          value: double.parse(spo2Val.toStringAsFixed(1)),
          recordedAt: windowStart,
        ),
      );
    }

    _alerts.add(
      Alert(
        id: 1,
        sessionId: 101,
        userId: 1,
        type: 'STRESS_SUSTAINED',
        createdAt: now.subtract(const Duration(minutes: 45)),
        status: 'OPEN',
      ),
    );

    _alerts.add(
      Alert(
        id: 2,
        sessionId: 101,
        userId: 1,
        type: 'SPO2_LOW',
        createdAt: now.subtract(const Duration(hours: 3)),
        status: 'ACK',
      ),
    );
  }

  /// Helper for mock testing to replace or clear the active session.
  void setMockActiveSession(ShiftSession? session) {
    _activeSession = session;
  }

  @override
  Future<ShiftSession?> getActiveShiftSession({required int userId}) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return _activeSession;
  }

  @override
  Future<ShiftSession> startShiftSession({
    required int userId,
    String startMethod = 'MANUAL',
    int? shiftTypeId,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));

    if (_activeSession != null && _activeSession!.isActive) {
      throw const ApiException(
        'A shift session is already active.',
        code: 'SESSION_ALREADY_ACTIVE',
        statusCode: 409,
      );
    }

    if (requireShiftTypeSelection && shiftTypeId == null) {
      throw const ApiException(
        'Please select a shift type to start this session.',
        code: 'SHIFT_TYPE_SELECTION_REQUIRED',
        statusCode: 409,
      );
    }

    final now = DateTime.now().toUtc();
    _activeSession = ShiftSession(
      id: Random().nextInt(10000) + 200,
      userId: userId,
      shiftTypeId: shiftTypeId ?? 1,
      assignmentId: shiftTypeId == null ? 22 : null,
      departmentId: 101,
      shiftDate:
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}',
      startedAt: now,
      status: 'ACTIVE',
      startMethod: startMethod,
      baselineStatus: 'PENDING',
      baselineWindowCount: 0,
    );
    _scriptedSessionId = _activeSession!.id;
    return _activeSession!;
  }

  @override
  Future<ShiftSession> endShiftSession({required int sessionId}) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final endStatus = simulateAutoClosedOnEnd ? 'AUTO_CLOSED' : 'CLOSED';
    if (_activeSession != null && _activeSession!.id == sessionId) {
      final closed = _activeSession!.copyWith(
        status: endStatus,
        endedAt: DateTime.now().toUtc(),
      );
      _activeSession = null;
      return closed;
    }

    return ShiftSession(
      id: sessionId,
      userId: 1,
      shiftDate: '2026-10-09',
      startedAt: DateTime.now().toUtc().subtract(const Duration(hours: 8)),
      endedAt: DateTime.now().toUtc(),
      status: endStatus,
    );
  }

  @override
  Future<List<ShiftType>> getShiftTypes() async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return List.unmodifiable(mockShiftTypes);
  }

  @override
  Future<BootstrapSensorBatchResult> uploadBootstrapSensorBatch(
    SensorBatchRequest batch,
  ) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    if (batch.packets.isEmpty) {
      throw const ApiException(
        'Sensor batch cannot be empty.',
        code: 'INVALID_SENSOR_BATCH',
        statusCode: 400,
      );
    }

    if (_activeSession == null || !_activeSession!.isActive) {
      if (!autoStartEligible) {
        throw const ApiException(
          'No unique eligible shift assignment matched this packet.',
          code: 'SESSION_REQUIRED',
          statusCode: 409,
        );
      }

      final captureTime = batch.packets.first.timestamp.toUtc();
      _activeSession = ShiftSession(
        id: Random().nextInt(10000) + 300,
        userId: 1,
        shiftTypeId: 1,
        assignmentId: 22,
        departmentId: 101,
        shiftDate:
            '${captureTime.year}-${captureTime.month.toString().padLeft(2, '0')}-${captureTime.day.toString().padLeft(2, '0')}',
        startedAt: captureTime,
        status: 'ACTIVE',
        startMethod: 'AUTO',
        baselineStatus: 'PENDING',
        baselineWindowCount: 0,
      );
      _scriptedSessionId = _activeSession!.id;
    }

    final previous = _processedBatches[batch.batchId];
    if (previous != null) {
      return BootstrapSensorBatchResult(
        sessionId: _activeSession!.id,
        batchId: batch.batchId,
        accepted: 0,
        duplicates: batch.packets.length,
        rejected: previous.rejected,
      );
    }

    final result = BootstrapSensorBatchResult(
      sessionId: _activeSession!.id,
      batchId: batch.batchId,
      accepted: batch.packets.length,
      duplicates: 0,
      rejected: const [],
    );
    _processedBatches[batch.batchId] = result;
    return result;
  }

  @override
  Future<SensorBatchResult> uploadSessionSensorBatch({
    required int sessionId,
    required SensorBatchRequest batch,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    if (batch.packets.isEmpty) {
      throw const ApiException(
        'Sensor batch cannot be empty.',
        code: 'INVALID_SENSOR_BATCH',
        statusCode: 400,
      );
    }

    final previous = _processedBatches[batch.batchId];
    if (previous != null) {
      return SensorBatchResult(
        batchId: batch.batchId,
        accepted: 0,
        duplicates: batch.packets.length,
        rejected: previous.rejected,
      );
    }

    final result = SensorBatchResult(
      batchId: batch.batchId,
      accepted: batch.packets.length,
      duplicates: 0,
      rejected: const [],
    );
    _processedBatches[batch.batchId] = result;
    return result;
  }

  @override
  Future<List<Classification>> getRecentClassifications({
    required int userId,
    Duration window = const Duration(hours: 24),
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final cutoff = DateTime.now().subtract(window);
    return _classifications
        .where((c) => c.userId == userId && c.windowStart.isAfter(cutoff))
        .toList()
      ..sort((a, b) => b.windowStart.compareTo(a.windowStart));
  }

  @override
  Future<Classification?> getLatestClassification({required int userId}) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final activeSession = _activeSession;
    if (activeSession == null ||
        !activeSession.isActive ||
        activeSession.userId != userId) {
      return null;
    }

    if (_scriptedSessionId == activeSession.id) {
      final elapsed = DateTime.now().toUtc().difference(activeSession.startedAt);
      if (elapsed < _demoCalibrationDuration) {
        return _buildDemoClassification(activeSession, isCalibrating: true);
      }
      if (elapsed < _demoStressDelay) {
        return _buildDemoClassification(activeSession);
      }

      generateSustainedStressAlert(
        userId: activeSession.userId,
        sessionId: activeSession.id,
      );
      return _buildDemoClassification(activeSession, isStressed: true);
    }

    final userItems = _classifications
        .where((c) => c.userId == userId && c.sessionId == activeSession.id)
        .toList();
    if (userItems.isEmpty) return null;
    userItems.sort((a, b) => b.windowStart.compareTo(a.windowStart));
    return userItems.first;
  }

  @override
  Future<List<Alert>> getActiveAlerts({required int userId}) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final activeSession = _activeSession;
    if (activeSession == null || !activeSession.isActive) return const [];
    return _alerts
        .where(
          (alert) =>
              alert.userId == userId &&
              alert.sessionId == activeSession.id &&
              alert.isOpen,
        )
        .toList();
  }

  @override
  Future<void> acknowledgeAlert({required int alertId}) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final index = _alerts.indexWhere((a) => a.id == alertId);
    if (index != -1) {
      _alerts[index] = _alerts[index].copyWith(status: 'ACK');
    }
  }

  @override
  Future<void> submitCheckIn(CheckIn checkIn) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    _checkIns.add(checkIn);
  }

  @override
  Future<List<Spo2Reading>> getRecentSpo2Readings({
    required int sessionId,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return _spo2Readings.where((r) => r.sessionId == sessionId).toList()
      ..sort((a, b) => b.recordedAt.compareTo(a.recordedAt));
  }

  void addClassification(Classification classification) {
    _classifications.add(classification);
  }

  Classification _buildDemoClassification(
    ShiftSession session, {
    bool isCalibrating = false,
    bool isStressed = false,
  }) {
    final now = DateTime.now().toUtc();
    return Classification(
      id: session.id * 100 + (isStressed ? 2 : isCalibrating ? 0 : 1),
      sessionId: session.id,
      userId: session.userId,
      windowStart: now.subtract(const Duration(minutes: 1)),
      windowEnd: now,
      hrMean: isStressed ? 106.0 : 73.0,
      rmssd: isStressed ? 22.0 : 56.0,
      sma: isStressed ? 1.4 : 0.8,
      tempMean: 36.5,
      tempDelta: isStressed ? 0.3 : 0.0,
      label: isStressed ? 'STRESSED' : 'CALM',
      stressProb: isStressed ? 0.9 : 0.18,
      isCalibrating: isCalibrating,
      modelVersion: 'mock-fyp-demo',
    );
  }

  void addAlert(Alert alert) {
    _alerts.add(alert);
  }

  void generateSustainedStressAlert({
    required int userId,
    required int sessionId,
  }) {
    final existingOpen = _alerts.any(
      (a) =>
          a.type == 'STRESS_SUSTAINED' &&
          a.userId == userId &&
          a.sessionId == sessionId &&
          a.isOpen,
    );
    if (!existingOpen) {
      _alerts.add(
        Alert(
          id: DateTime.now().millisecondsSinceEpoch,
          sessionId: sessionId,
          userId: userId,
          type: 'STRESS_SUSTAINED',
          createdAt: DateTime.now(),
          status: 'OPEN',
        ),
      );
    }
  }

  void generateLowSpo2Alert({required int userId, required int sessionId}) {
    final existingOpen = _alerts.any(
      (a) => a.type == 'SPO2_LOW' && a.userId == userId && a.isOpen,
    );
    if (!existingOpen) {
      _alerts.add(
        Alert(
          id: DateTime.now().millisecondsSinceEpoch + 1,
          sessionId: sessionId,
          userId: userId,
          type: 'SPO2_LOW',
          createdAt: DateTime.now(),
          status: 'OPEN',
        ),
      );
    }
  }
}
