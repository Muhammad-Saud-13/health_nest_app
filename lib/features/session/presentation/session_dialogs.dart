import 'package:flutter/material.dart';

import '../../../core/theme.dart';
import '../../../data/models/shift_session.dart';
import '../../../data/models/shift_type.dart';
import '../state/shift_session_provider.dart';

/// Shared helper to start a manual session and prompt for shift type when
/// the backend returns `SHIFT_TYPE_SELECTION_REQUIRED`.
Future<void> handleManualStartWithPicker(
  BuildContext context,
  ShiftSessionProvider sessionProvider,
) async {
  await sessionProvider.startManualSession();
  if (!context.mounted) return;

  if (sessionProvider.state == ShiftSessionUiState.selectingShiftType &&
      sessionProvider.availableShiftTypes.isNotEmpty) {
    final selected = await showShiftTypePickerDialog(
      context,
      shiftTypes: sessionProvider.availableShiftTypes,
    );
    if (!context.mounted) return;
    if (selected != null) {
      await sessionProvider.startManualSession(shiftTypeId: selected.id);
    } else {
      sessionProvider.cancelShiftTypeSelection();
    }
  }
}

/// Modal dialog presenting backend-provided shift types for manual selection.
Future<ShiftType?> showShiftTypePickerDialog(
  BuildContext context, {
  required List<ShiftType> shiftTypes,
}) {
  return showDialog<ShiftType>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('Select Shift Type'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Choose the shift you are working so your session can start.',
              style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 300),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: shiftTypes.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final type = shiftTypes[index];
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => Navigator.pop(ctx, type),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primarySoft,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.borderSubtle),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.schedule_rounded,
                            color: AppColors.primary,
                            size: 22,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  type.name,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  type.formattedTimeRange,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right_rounded,
                            color: AppColors.primary,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
}

/// Confirmation dialog before ending an active session.
///
/// Clearly states that ending stops sensor uploads to that session.
Future<bool> showEndSessionConfirmDialog(
  BuildContext context, {
  required ShiftSession session,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('End session?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Ending this session will stop uploading new sensor data to it.',
            style: TextStyle(fontSize: 15, color: AppColors.textPrimary),
          ),
          const SizedBox(height: 10),
          Text(
            'Method: ${session.isAuto ? 'Automatic' : 'Manual'}',
            style: const TextStyle(
              fontSize: 13,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.error,
            foregroundColor: Colors.white,
            minimumSize: const Size(116, 46),
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('End session'),
        ),
      ],
    ),
  );
  return result == true;
}
