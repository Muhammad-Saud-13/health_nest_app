class Classification {
  final int? id;
  final int? sessionId;
  final int? userId;
  final DateTime windowStart;
  final DateTime windowEnd;
  final double hrMean;
  final double? rmssd;
  final double? sma;
  final double? tempMean;
  final double? tempDelta;
  final String label; // CALM or STRESSED
  final double stressProb;
  final bool isCalibrating;
  final String? modelVersion;

  const Classification({
    this.id,
    this.sessionId,
    this.userId,
    required this.windowStart,
    required this.windowEnd,
    required this.hrMean,
    this.rmssd,
    this.sma,
    this.tempMean,
    this.tempDelta,
    required this.label,
    required this.stressProb,
    this.isCalibrating = false,
    this.modelVersion,
  });

  bool get isStressed => label.toUpperCase() == 'STRESSED';
  bool get isCalm => label.toUpperCase() == 'CALM';

  factory Classification.fromJson(Map<String, dynamic> json) {
    return Classification(
      id: json['id'] as int?,
      sessionId: json['session_id'] as int?,
      userId: json['user_id'] as int?,
      windowStart: DateTime.parse(json['window_start'] as String),
      windowEnd: DateTime.parse(json['window_end'] as String),
      hrMean: (json['hr_mean'] as num).toDouble(),
      rmssd: (json['rmssd'] as num?)?.toDouble(),
      sma: (json['sma'] as num?)?.toDouble(),
      tempMean: (json['temp_mean'] as num?)?.toDouble(),
      tempDelta: (json['temp_delta'] as num?)?.toDouble(),
      label: json['label'] as String,
      stressProb: (json['stress_prob'] as num).toDouble(),
      isCalibrating:
          json['is_calibrating'] == 1 || json['is_calibrating'] == true,
      modelVersion: json['model_version'] as String?,
    );
  }

  factory Classification.fromLatestApiJson(Map<String, dynamic> json) {
    final label = json['label'] as String;
    if (label != 'CALM' && label != 'STRESSED') {
      throw const FormatException('Unknown classification label.');
    }

    return Classification(
      windowStart: DateTime.parse(json['window_start'] as String),
      windowEnd: DateTime.parse(json['window_end'] as String),
      hrMean: (json['hr_mean'] as num).toDouble(),
      label: label,
      stressProb: (json['stress_prob'] as num).toDouble(),
      isCalibrating: json['is_calibrating'] as bool,
      modelVersion: json['model_version'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'session_id': sessionId,
      'user_id': userId,
      'window_start': windowStart.toIso8601String(),
      'window_end': windowEnd.toIso8601String(),
      'hr_mean': hrMean,
      'rmssd': rmssd,
      'sma': sma,
      'temp_mean': tempMean,
      'temp_delta': tempDelta,
      'label': label,
      'stress_prob': stressProb,
      'is_calibrating': isCalibrating ? 1 : 0,
      'model_version': modelVersion,
    };
  }
}
