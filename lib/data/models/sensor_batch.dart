import 'dart:convert';

import 'sensor_packet.dart';

/// Maximum packets accepted per backend sensor batch request.
const int kMaxSensorBatchPackets = 50;

/// Maximum request body size (1 MiB) accepted by backend sensor ingestion.
const int kMaxSensorBatchBytes = 1024 * 1024;

/// Idempotent sensor batch request (`SensorBatchRequest`).
class SensorBatchRequest {
  final String batchId;
  final List<SensorPacket> packets;

  const SensorBatchRequest({
    required this.batchId,
    required this.packets,
  });

  Map<String, dynamic> toJson() {
    return {
      'batch_id': batchId,
      'packets': packets.map((p) => p.toJson()).toList(),
    };
  }

  factory SensorBatchRequest.fromJson(Map<String, dynamic> json) {
    final rawPackets = json['packets'] as List<dynamic>? ?? const [];
    return SensorBatchRequest(
      batchId: json['batch_id'] as String,
      packets: rawPackets
          .map((e) => SensorPacket.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// Byte length of UTF-8 encoded JSON payload.
  int encodedByteLength() => utf8.encode(jsonEncode(toJson())).length;

  /// Checks contract limits: 1-50 packets and <= 1 MiB body size.
  bool get isWithinContractLimits =>
      packets.isNotEmpty &&
      packets.length <= kMaxSensorBatchPackets &&
      encodedByteLength() <= kMaxSensorBatchBytes;
}

/// Per-packet permanent validation failure (`SensorPacketRejection`).
class SensorPacketRejection {
  final int index;
  final String code;
  final String message;

  const SensorPacketRejection({
    required this.index,
    required this.code,
    required this.message,
  });

  factory SensorPacketRejection.fromJson(Map<String, dynamic> json) {
    return SensorPacketRejection(
      index: json['index'] as int,
      code: json['code'] as String,
      message: json['message'] as String,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'index': index,
      'code': code,
      'message': message,
    };
  }
}

/// Response from `POST /api/v1/me/shift-sessions/{session_id}/sensor-data`.
class SensorBatchResult {
  final String batchId;
  final int accepted;
  final int duplicates;
  final List<SensorPacketRejection> rejected;

  const SensorBatchResult({
    required this.batchId,
    required this.accepted,
    required this.duplicates,
    required this.rejected,
  });

  bool get hasRejections => rejected.isNotEmpty;

  factory SensorBatchResult.fromJson(Map<String, dynamic> json) {
    final rawRejected = json['rejected'] as List<dynamic>? ?? const [];
    return SensorBatchResult(
      batchId: json['batch_id'] as String,
      accepted: json['accepted'] as int? ?? 0,
      duplicates: json['duplicates'] as int? ?? 0,
      rejected: rawRejected
          .map((e) => SensorPacketRejection.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'batch_id': batchId,
      'accepted': accepted,
      'duplicates': duplicates,
      'rejected': rejected.map((r) => r.toJson()).toList(),
    };
  }
}

/// Response from `POST /api/v1/me/sensor-data` (bootstrap ingestion).
class BootstrapSensorBatchResult extends SensorBatchResult {
  final int? sessionId;

  const BootstrapSensorBatchResult({
    required this.sessionId,
    required super.batchId,
    required super.accepted,
    required super.duplicates,
    required super.rejected,
  });

  factory BootstrapSensorBatchResult.fromJson(Map<String, dynamic> json) {
    final rawRejected = json['rejected'] as List<dynamic>? ?? const [];
    return BootstrapSensorBatchResult(
      sessionId: json['session_id'] as int?,
      batchId: json['batch_id'] as String,
      accepted: json['accepted'] as int? ?? 0,
      duplicates: json['duplicates'] as int? ?? 0,
      rejected: rawRejected
          .map((e) => SensorPacketRejection.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  @override
  Map<String, dynamic> toJson() {
    return {
      'session_id': sessionId,
      ...super.toJson(),
    };
  }
}
