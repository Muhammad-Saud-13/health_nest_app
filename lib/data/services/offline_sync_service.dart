import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/utils/uuid.dart';
import '../models/sensor_batch.dart';
import '../models/sensor_packet.dart';
import '../repositories/local_store.dart';
import '../repositories/packet_parser.dart';
import '../services/connectivity_service.dart';

/// Queue name constant for legacy packet-level offline tests.
const String kSensorBatchQueue = 'sensor_batches';

/// Queue name constant for check-in submissions.
const String kCheckInQueue = 'checkins';

/// Queue name constant for idempotent API sensor batches (`batch_id` + packets).
const String kApiSensorBatchQueue = 'api_sensor_batches';

/// Persisted batch item in [LocalStore] with its immutable `batch_id`.
class QueuedSensorBatch {
  final int queueItemId;
  final SensorBatchRequest batch;
  final int? sessionId;
  final int? userId;
  final DateTime createdAt;

  const QueuedSensorBatch({
    required this.queueItemId,
    required this.batch,
    required this.sessionId,
    this.userId,
    required this.createdAt,
  });
}

enum BatchUploadDisposition {
  uploaded,
  sessionRequired,
  retryableFailure,
  unauthorized,
  differentUser,
  permanentFailure,
}

class BatchUploadOutcome {
  final BatchUploadDisposition disposition;
  final int? sessionId;
  final List<SensorPacketRejection> rejected;
  final String? errorMessage;

  const BatchUploadOutcome._({
    required this.disposition,
    this.sessionId,
    this.rejected = const [],
    this.errorMessage,
  });

  const BatchUploadOutcome.uploaded({
    int? sessionId,
    List<SensorPacketRejection> rejected = const [],
  }) : this._(
         disposition: BatchUploadDisposition.uploaded,
         sessionId: sessionId,
         rejected: rejected,
       );

  const BatchUploadOutcome.sessionRequired([String? errorMessage])
    : this._(
        disposition: BatchUploadDisposition.sessionRequired,
        errorMessage: errorMessage,
      );

  const BatchUploadOutcome.retryableFailure([String? errorMessage])
    : this._(
        disposition: BatchUploadDisposition.retryableFailure,
        errorMessage: errorMessage,
      );

  const BatchUploadOutcome.unauthorized([String? errorMessage])
    : this._(
        disposition: BatchUploadDisposition.unauthorized,
        errorMessage: errorMessage,
      );

  const BatchUploadOutcome.differentUser()
    : this._(disposition: BatchUploadDisposition.differentUser);

  const BatchUploadOutcome.permanentFailure([String? errorMessage])
    : this._(
        disposition: BatchUploadDisposition.permanentFailure,
        errorMessage: errorMessage,
      );
}

/// Callback used by [OfflineSyncService] to upload one persisted sensor batch.
typedef BatchUploadHandler =
    Future<BatchUploadOutcome> Function(QueuedSensorBatch queuedBatch);

/// Offline Queue and Sync Service (FR-4.4, FR-4.5, NFR-2.2, NFR-2.4).
class OfflineSyncService extends ChangeNotifier {
  OfflineSyncService({
    required LocalStore localStore,
    required ConnectivityService connectivityService,
    this.batchSize = 50,
    this.syncIntervalMs = 5000,
    this.batchUploadHandler,
  }) : _localStore = localStore,
       _connectivityService = connectivityService;

  final LocalStore _localStore;
  final ConnectivityService _connectivityService;

  /// Maximum items to upload per sync cycle.
  final int batchSize;

  /// Delay (milliseconds) between sync attempts when online.
  final int syncIntervalMs;

  /// Handler invoked to upload persisted API sensor batches.
  BatchUploadHandler? batchUploadHandler;

  StreamSubscription<ConnectivityStatus>? _connectivitySub;
  Timer? _syncTimer;

  bool _isSyncing = false;
  bool get isSyncing => _isSyncing;

  int _pendingCount = 0;
  int get pendingCount => _pendingCount;

  int _pendingApiBatchCount = 0;
  int get pendingApiBatchCount => _pendingApiBatchCount;

  ConnectivityStatus _networkStatus = ConnectivityStatus.online;
  ConnectivityStatus get networkStatus => _networkStatus;
  bool get isOnline => _networkStatus == ConnectivityStatus.online;
  bool get isOffline => _networkStatus == ConnectivityStatus.offline;

  int _totalSynced = 0;
  int get totalSynced => _totalSynced;

  DateTime? _lastSyncTime;
  DateTime? get lastSyncTime => _lastSyncTime;

  String? _lastError;
  String? get lastError => _lastError;

  final List<SensorPacketRejection> _recentRejections = [];
  List<SensorPacketRejection> get recentRejections =>
      List.unmodifiable(_recentRejections);

  int _consecutiveFailures = 0;
  DateTime? _nextRetryAt;
  bool _isDisposed = false;

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  Future<void> init() async {
    await _localStore.init();
    await _refreshPendingCount();

    _networkStatus = _connectivityService.currentStatus;

    _connectivitySub = _connectivityService.statusStream.listen((status) {
      _networkStatus = status;
      if (status == ConnectivityStatus.online) {
        _consecutiveFailures = 0;
        _nextRetryAt = null;
        _startSyncLoop();
      } else {
        _stopSyncLoop();
      }
      _safeNotify();
    });

    if (_networkStatus == ConnectivityStatus.online) {
      _startSyncLoop();
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _stopSyncLoop();
    _connectivitySub?.cancel();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Enqueue (FR-4.4 — queue data when offline or awaiting manual session)
  // ---------------------------------------------------------------------------

  Future<void> enqueueSensorData(SensorPacket packet) async {
    try {
      final payload = packet.toJson();
      await _localStore.enqueue(kSensorBatchQueue, payload);
      await _refreshPendingCount();
      _safeNotify();
    } catch (e) {
      debugPrint('[OfflineSyncService] enqueue error: $e');
      _lastError = 'Failed to queue sensor data: $e';
      _safeNotify();
    }
  }

  Future<void> enqueueSensorBatch(List<SensorPacket> packets) async {
    for (final packet in packets) {
      try {
        await _localStore.enqueue(kSensorBatchQueue, packet.toJson());
      } catch (e) {
        debugPrint('[OfflineSyncService] batch enqueue error: $e');
      }
    }
    await _refreshPendingCount();
    _safeNotify();
  }

  /// Persist packets as one or more immutable [SensorBatchRequest] entries
  /// (each <= 50 packets and <= 1 MiB) with stable UUID `batch_id`s.
  Future<List<SensorBatchRequest>> enqueueApiSensorPackets(
    List<SensorPacket> packets, {
    int? sessionId,
    int? userId,
  }) async {
    if (packets.isEmpty) return const [];
    final createdBatches = _splitIntoContractBatches(packets);
    for (final batch in createdBatches) {
      await enqueueApiSensorBatch(
        batch,
        sessionId: sessionId,
        userId: userId,
      );
    }
    return createdBatches;
  }

  /// Persist an already-constructed [SensorBatchRequest] preserving its exact
  /// `batch_id` and packet list.
  Future<void> enqueueApiSensorBatch(
    SensorBatchRequest batch, {
    int? sessionId,
    int? userId,
  }) async {
    if (batch.packets.isEmpty) return;
    try {
      await _localStore.enqueue(kApiSensorBatchQueue, {
        'batch_id': batch.batchId,
        'session_id': sessionId,
        if (userId != null) 'user_id': userId,
        'packets': batch.packets.map((p) => p.toJson()).toList(),
      });
      await _refreshPendingCount();
      _safeNotify();
    } catch (e) {
      debugPrint('[OfflineSyncService] enqueueApiSensorBatch error: $e');
      _lastError = 'Failed to queue sensor batch: $e';
      _safeNotify();
    }
  }

  /// Clear queued API sensor batches (e.g., on explicit logout).
  Future<void> clearApiSensorQueue() async {
    await _localStore.clear(kApiSensorBatchQueue);
    _recentRejections.clear();
    _consecutiveFailures = 0;
    _nextRetryAt = null;
    await _refreshPendingCount();
    _safeNotify();
  }

  /// Peek pending API sensor batches in FIFO order without removing them.
  Future<List<QueuedSensorBatch>> peekApiSensorBatches({int limit = 50}) async {
    final items = await _localStore.peek(kApiSensorBatchQueue, limit: limit);
    return items.map(_decodeQueuedBatch).whereType<QueuedSensorBatch>().toList();
  }

  Future<void> enqueuePayload(
    String queueName,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _localStore.enqueue(queueName, payload);
      await _refreshPendingCount();
      _safeNotify();
    } catch (e) {
      debugPrint('[OfflineSyncService] enqueuePayload error: $e');
      _lastError = 'Failed to queue payload: $e';
      _safeNotify();
    }
  }

  void clearRejections() {
    _recentRejections.clear();
    _safeNotify();
  }

  void resetBackoff() {
    _consecutiveFailures = 0;
    _nextRetryAt = null;
  }

  // ---------------------------------------------------------------------------
  // Parse with malformed-packet safety (NFR-2.4)
  // ---------------------------------------------------------------------------

  static SensorPacket? safeParse(PacketParser parser, List<int> rawBytes) {
    try {
      if (rawBytes.isEmpty) {
        debugPrint('[OfflineSyncService] Discarded empty packet');
        return null;
      }

      return parser.parse(rawBytes);
    } on FormatException catch (e) {
      debugPrint('[OfflineSyncService] Discarded malformed packet: $e');
      return null;
    } catch (e) {
      debugPrint(
        '[OfflineSyncService] Unexpected parse error, discarding: $e',
      );
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Sync (FR-4.5 — upload when connectivity restored)
  // ---------------------------------------------------------------------------

  /// Attempt a single sync cycle across legacy queues and API sensor batches.
  Future<int> syncOnce({bool ignoreBackoff = false}) async {
    if (_isSyncing) return 0;
    if (!ignoreBackoff &&
        _nextRetryAt != null &&
        DateTime.now().isBefore(_nextRetryAt!)) {
      return 0;
    }

    _isSyncing = true;
    _safeNotify();

    int syncedThisCycle = 0;

    try {
      syncedThisCycle += await _syncQueue(kSensorBatchQueue);
      syncedThisCycle += await _syncQueue(kCheckInQueue);
      syncedThisCycle += await _syncApiBatches();

      if (syncedThisCycle > 0) {
        _totalSynced += syncedThisCycle;
        _lastSyncTime = DateTime.now();
        _lastError = null;
      }
    } catch (e) {
      _lastError = 'Sync failed: $e';
      debugPrint('[OfflineSyncService] sync error: $e');
    } finally {
      _isSyncing = false;
      await _refreshPendingCount();
      _safeNotify();
    }

    return syncedThisCycle;
  }

  Future<int> syncAll({bool ignoreBackoff = true}) async {
    int total = 0;
    int synced;
    do {
      synced = await syncOnce(ignoreBackoff: ignoreBackoff);
      total += synced;
    } while (synced > 0);
    return total;
  }

  Future<void> clearQueue() async {
    await _localStore.clear(kSensorBatchQueue);
    await _localStore.clear(kCheckInQueue);
    await _localStore.clear(kApiSensorBatchQueue);
    await _refreshPendingCount();
    _safeNotify();
  }

  // ---------------------------------------------------------------------------
  // Private helpers
  // ---------------------------------------------------------------------------

  List<SensorBatchRequest> _splitIntoContractBatches(
    List<SensorPacket> packets,
  ) {
    final batches = <SensorBatchRequest>[];
    var current = <SensorPacket>[];

    for (final packet in packets) {
      current.add(packet);
      final candidate = SensorBatchRequest(
        batchId: '00000000-0000-4000-8000-000000000000',
        packets: current,
      );
      if (current.length >= kMaxSensorBatchPackets ||
          candidate.encodedByteLength() > (kMaxSensorBatchBytes - 4096)) {
        if (current.length > 1 &&
            candidate.encodedByteLength() > kMaxSensorBatchBytes) {
          // Pop last packet so current batch stays safely under 1 MiB.
          final overflow = current.removeLast();
          batches.add(
            SensorBatchRequest(
              batchId: UuidGenerator.v4(),
              packets: List<SensorPacket>.from(current),
            ),
          );
          current = [overflow];
        } else {
          batches.add(
            SensorBatchRequest(
              batchId: UuidGenerator.v4(),
              packets: List<SensorPacket>.from(current),
            ),
          );
          current = [];
        }
      }
    }

    if (current.isNotEmpty) {
      batches.add(
        SensorBatchRequest(
          batchId: UuidGenerator.v4(),
          packets: List<SensorPacket>.from(current),
        ),
      );
    }

    return batches;
  }

  QueuedSensorBatch? _decodeQueuedBatch(QueuedItem item) {
    try {
      final batch = SensorBatchRequest.fromJson(item.payload);
      final sessionId = item.payload['session_id'] as int?;
      final userId = item.payload['user_id'] as int?;
      return QueuedSensorBatch(
        queueItemId: item.id,
        batch: batch,
        sessionId: sessionId,
        userId: userId,
        createdAt: item.createdAt,
      );
    } catch (e) {
      debugPrint(
        '[OfflineSyncService] Corrupt queued batch id=${item.id}, discarding: $e',
      );
      return null;
    }
  }

  Future<int> _syncApiBatches() async {
    final handler = batchUploadHandler;
    if (handler == null) return 0;

    final items = await _localStore.peek(kApiSensorBatchQueue, limit: batchSize);
    if (items.isEmpty) return 0;

    var processedCount = 0;

    for (final item in items) {
      final decoded = _decodeQueuedBatch(item);
      if (decoded == null) {
        await _localStore.dequeue(kApiSensorBatchQueue, [item.id]);
        continue;
      }

      final outcome = await handler(decoded);

      switch (outcome.disposition) {
        case BatchUploadDisposition.uploaded:
          _consecutiveFailures = 0;
          _nextRetryAt = null;
          if (outcome.rejected.isNotEmpty) {
            _recentRejections.addAll(outcome.rejected);
          }
          await _localStore.dequeue(kApiSensorBatchQueue, [item.id]);
          processedCount++;
        case BatchUploadDisposition.permanentFailure:
          // Do not retry permanent 4xx errors with unchanged payload.
          _consecutiveFailures = 0;
          _nextRetryAt = null;
          _lastError = outcome.errorMessage ?? 'Sensor batch was rejected.';
          await _localStore.dequeue(kApiSensorBatchQueue, [item.id]);
        case BatchUploadDisposition.sessionRequired:
          // Retain batch with its original batch_id until manual start resolves a session.
          _lastError = outcome.errorMessage;
          return processedCount;
        case BatchUploadDisposition.unauthorized:
          _lastError = outcome.errorMessage;
          return processedCount;
        case BatchUploadDisposition.differentUser:
          // Leave another employee's batch queued without blocking current user.
          continue;
        case BatchUploadDisposition.retryableFailure:
          // Retain exact batch_id and payload; schedule bounded backoff.
          _consecutiveFailures++;
          final delaySeconds = math.min(
            60,
            math.pow(2, math.min(_consecutiveFailures, 6)).toInt(),
          );
          _nextRetryAt = DateTime.now().add(Duration(seconds: delaySeconds));
          _lastError = outcome.errorMessage;
          return processedCount;
      }
    }

    return processedCount;
  }

  Future<int> _syncQueue(String queueName) async {
    final items = await _localStore.peek(queueName, limit: batchSize);
    if (items.isEmpty) return 0;

    await Future<void>.delayed(const Duration(milliseconds: 150));

    final ids = items.map((item) => item.id).toList();
    await _localStore.dequeue(queueName, ids);

    debugPrint(
      '[OfflineSyncService] Synced ${items.length} items from $queueName',
    );

    return items.length;
  }

  Future<void> _refreshPendingCount() async {
    final sensorCount = await _localStore.getQueueCount(kSensorBatchQueue);
    final checkinCount = await _localStore.getQueueCount(kCheckInQueue);
    _pendingApiBatchCount = await _localStore.getQueueCount(
      kApiSensorBatchQueue,
    );
    _pendingCount = sensorCount + checkinCount + _pendingApiBatchCount;
  }

  void _startSyncLoop() {
    _stopSyncLoop();
    syncOnce();
    _syncTimer = Timer.periodic(
      Duration(milliseconds: syncIntervalMs),
      (_) => syncOnce(),
    );
  }

  void _stopSyncLoop() {
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }
}
