import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/constants.dart';
import '../../../core/theme.dart';
import '../../../data/services/offline_sync_service.dart';
import '../../auth/state/auth_provider.dart';
import '../../session/presentation/session_dialogs.dart';
import '../../session/state/shift_session_provider.dart';

/// Settings / Menu screen with Shift Session Start/End control and logout action.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  Future<void> _handleEndSession(
    BuildContext context,
    ShiftSessionProvider sessionProvider,
  ) async {
    final active = sessionProvider.activeSession;
    if (active == null || sessionProvider.isBusy) return;

    final confirmed = await showEndSessionConfirmDialog(
      context,
      session: active,
    );
    if (confirmed && context.mounted) {
      await sessionProvider.endActiveSession();
    }
  }

  Future<void> _handleLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log Out'),
        content: const Text('Are you sure you want to log out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.error,
              minimumSize: const Size(100, 44),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Log Out'),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      final syncService = Provider.of<OfflineSyncService?>(
        context,
        listen: false,
      );
      final loggedOut = await context.read<AuthProvider>().logout();
      if (context.mounted && loggedOut) {
        await syncService?.clearApiSensorQueue();
        if (!context.mounted) return;
        await Navigator.pushNamedAndRemoveUntil(
          context,
          AppConstants.routeLogin,
          (route) => false,
        );
      } else if (context.mounted) {
        final message =
            context.read<AuthProvider>().errorMessage ?? 'Could not log out.';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final session = Provider.of<ShiftSessionProvider?>(context);
    final user = auth.currentUser;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // ── User info card ──────────────────────────────────────
          if (user != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: AppColors.primarySoft,
                      child: Text(
                        user.name.isNotEmpty ? user.name[0].toUpperCase() : '?',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            user.name,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            user.email,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          if (user.designation != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              user.designation!,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (user != null) const SizedBox(height: 16),

          // ── Shift Session Status & Action Card ──────────────────
          if (session != null) ...[
            _ShiftSessionCard(
              session: session,
              onStartTap: () => handleManualStartWithPicker(context, session),
              onEndTap: () => _handleEndSession(context, session),
            ),
            const SizedBox(height: 16),
          ],

          // ── Actions List (07_UI_GUIDE.md) ───────────────────────
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(
                    Icons.fact_check_rounded,
                    color: AppColors.primary,
                  ),
                  title: const Text(
                    'Self Report',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('Complete quick 3-question report'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () =>
                      Navigator.pushNamed(context, AppConstants.routeCheckIn),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(
                    Icons.watch_rounded,
                    color: AppColors.primary,
                  ),
                  title: const Text(
                    'Wristband Status',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('View connection and battery'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () =>
                      Navigator.pushNamed(context, AppConstants.routeBand),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(
                    Icons.history_rounded,
                    color: AppColors.primary,
                  ),
                  title: const Text(
                    '24-Hour State History',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text('View Calm and Stressed timeline'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () =>
                      Navigator.pushNamed(context, AppConstants.routeHistory),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(
                    Icons.logout_rounded,
                    color: AppColors.error,
                  ),
                  title: const Text(
                    'Log Out',
                    style: TextStyle(
                      color: AppColors.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () => _handleLogout(context),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ShiftSessionCard extends StatelessWidget {
  const _ShiftSessionCard({
    required this.session,
    required this.onStartTap,
    required this.onEndTap,
  });

  final ShiftSessionProvider session;
  final VoidCallback onStartTap;
  final VoidCallback onEndTap;

  @override
  Widget build(BuildContext context) {
    final isActive = session.hasActiveSession;
    final isLoading = session.state == ShiftSessionUiState.loading;
    final isStarting = session.state == ShiftSessionUiState.starting;
    final isEnding = session.state == ShiftSessionUiState.ending;
    final isAutoClosed = session.lastEndedSession?.isAutoClosed == true;

    final Color badgeBg;
    final Color badgeBorder;
    final Color badgeText;
    final IconData statusIcon;

    if (isActive) {
      badgeBg = AppColors.stateCalmBg;
      badgeBorder = AppColors.stateCalmBorder;
      badgeText = AppColors.stateCalm;
      statusIcon = Icons.play_circle_filled_rounded;
    } else if (session.isOffline || isAutoClosed || isLoading) {
      badgeBg = AppColors.stateGettingReadyBg;
      badgeBorder = AppColors.stateGettingReadyBorder;
      badgeText = AppColors.stateGettingReady;
      statusIcon = session.isOffline
          ? Icons.cloud_off_rounded
          : Icons.schedule_rounded;
    } else {
      badgeBg = AppColors.primarySoft;
      badgeBorder = AppColors.borderSubtle;
      badgeText = AppColors.textSecondary;
      statusIcon = Icons.pause_circle_outline_rounded;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: badgeBorder),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isLoading)
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: badgeText,
                          ),
                        )
                      else
                        Icon(statusIcon, size: 16, color: badgeText),
                      const SizedBox(width: 6),
                      Text(
                        session.statusLabel,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: badgeText,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Refresh session status',
                  onPressed: session.isBusy
                      ? null
                      : () => session.refreshActiveSession(),
                  icon: const Icon(
                    Icons.refresh_rounded,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              isActive
                  ? 'Session started at ${session.formattedStartTime ?? '--'}'
                  : isAutoClosed
                  ? 'Your previous session ended automatically on schedule.'
                  : 'Start a shift session to record your shift data.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (session.queuedBatchCount > 0) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(
                    Icons.cloud_upload_outlined,
                    size: 16,
                    color: AppColors.textMuted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${session.queuedBatchCount} sensor batch(es) queued for upload',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (session.rejectedPackets.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppColors.stateStressedBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.stateStressedBorder),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: AppColors.stateStressed,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${session.rejectedPackets.length} sensor packet(s) were rejected by the server.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.stateStressed,
                        ),
                      ),
                    ),
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: AppColors.stateStressed,
                      ),
                      onPressed: session.clearRejections,
                    ),
                  ],
                ),
              ),
            ],
            if (session.errorMessage != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.errorBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.errorBorder),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      color: AppColors.error,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        session.errorMessage!,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.error,
                        ),
                      ),
                    ),
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: AppColors.error,
                      ),
                      onPressed: session.clearError,
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            SizedBox(
              height: 52,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isActive
                      ? AppColors.error
                      : AppColors.primary,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(double.infinity, 52),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: session.isBusy
                    ? null
                    : (isActive ? onEndTap : onStartTap),
                icon: (isStarting || isEnding || isLoading)
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white,
                        ),
                      )
                    : Icon(
                        isActive
                            ? Icons.stop_circle_outlined
                            : Icons.play_circle_outline_rounded,
                      ),
                label: Text(
                  isEnding
                      ? 'Ending session...'
                      : isStarting
                      ? 'Starting session...'
                      : isLoading
                      ? 'Checking session...'
                      : isActive
                      ? 'End session'
                      : 'Start session',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
