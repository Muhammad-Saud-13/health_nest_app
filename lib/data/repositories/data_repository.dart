import '../models/alert.dart';
import '../models/check_in.dart';
import '../models/classification.dart';
import '../models/sensor_batch.dart';
import '../models/shift_session.dart';
import '../models/shift_type.dart';
import '../models/spo2_reading.dart';

/// Repository interface for shift data, sensor ingestion, ML classifications,
/// alerts, and check-ins.
abstract class DataRepository {
  /// Fetch the current active shift session for a worker, if one exists.
  Future<ShiftSession?> getActiveShiftSession({required int userId});

  /// Manually start a shift session, optionally specifying [shiftTypeId].
  Future<ShiftSession> startShiftSession({
    required int userId,
    String startMethod = 'MANUAL',
    int? shiftTypeId,
  });

  /// End an ongoing shift session.
  Future<ShiftSession> endShiftSession({required int sessionId});

  /// Fetch shift types available for the employee's plant.
  Future<List<ShiftType>> getShiftTypes();

  /// Upload a sensor batch when no session ID exists yet (bootstrap route).
  Future<BootstrapSensorBatchResult> uploadBootstrapSensorBatch(
    SensorBatchRequest batch,
  );

  /// Upload a sensor batch to a specific session.
  Future<SensorBatchResult> uploadSessionSensorBatch({
    required int sessionId,
    required SensorBatchRequest batch,
  });

  /// Retrieve the last 24 hours of feature classifications for timeline history.
  Future<List<Classification>> getRecentClassifications({
    required int userId,
    Duration window = const Duration(hours: 24),
  });

  /// Retrieve the most recent classification window.
  Future<Classification?> getLatestClassification({required int userId});

  /// Retrieve all open alerts for the user.
  Future<List<Alert>> getActiveAlerts({required int userId});

  /// Acknowledge an alert.
  Future<void> acknowledgeAlert({required int alertId});

  /// Submit a worker self-report check-in.
  Future<void> submitCheckIn(CheckIn checkIn);

  /// Fetch recent SpO2 readings for the session.
  Future<List<Spo2Reading>> getRecentSpo2Readings({required int sessionId});
}
