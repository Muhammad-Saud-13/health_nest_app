/// Shift type option returned by `GET /api/v1/me/shift-types`.
class ShiftType {
  final int id;
  final String name;
  final String startTime; // HH:MM:SS local wall-clock
  final String endTime; // HH:MM:SS local wall-clock
  final bool crossesMidnight;

  const ShiftType({
    required this.id,
    required this.name,
    required this.startTime,
    required this.endTime,
    required this.crossesMidnight,
  });

  factory ShiftType.fromJson(Map<String, dynamic> json) {
    return ShiftType(
      id: json['id'] as int,
      name: json['name'] as String,
      startTime: json['start_time'] as String,
      endTime: json['end_time'] as String,
      crossesMidnight: json['crosses_midnight'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'start_time': startTime,
      'end_time': endTime,
      'crosses_midnight': crossesMidnight,
    };
  }

  /// Human-readable time range, e.g. `08:00 - 16:00` or `22:00 - 06:00 (+1 day)`.
  String get formattedTimeRange {
    final start = _shortTime(startTime);
    final end = _shortTime(endTime);
    return crossesMidnight ? '$start - $end (+1 day)' : '$start - $end';
  }

  static String _shortTime(String raw) {
    final parts = raw.split(':');
    if (parts.length >= 2) {
      return '${parts[0].padLeft(2, '0')}:${parts[1].padLeft(2, '0')}';
    }
    return raw;
  }
}
