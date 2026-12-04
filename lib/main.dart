import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'core/config.dart';
import 'core/constants.dart';
import 'core/theme.dart';
import 'data/repositories/api_auth_repository.dart';
import 'data/repositories/api_data_repository.dart';
import 'data/repositories/auth_repository.dart';
import 'data/repositories/data_repository.dart';
import 'data/repositories/local_store.dart';
import 'data/repositories/mock_auth_repository.dart';
import 'data/repositories/mock_data_repository.dart';
import 'data/services/connectivity_service.dart';
import 'data/services/offline_sync_service.dart';
import 'data/sources/mock_wearable_source.dart';
import 'data/sources/wearable_source.dart';
import 'features/auth/presentation/forgot_password_screen.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/auth/state/auth_provider.dart';
import 'features/checkin/presentation/checkin_screen.dart';
import 'features/connection/presentation/band_screen.dart';
import 'features/connection/state/connection_provider.dart';
import 'features/history/presentation/history_screen.dart';
import 'features/history/state/history_provider.dart';
import 'features/home/presentation/home_screen.dart';
import 'features/home/state/home_provider.dart';
import 'features/session/state/shift_session_provider.dart';
import 'features/settings/presentation/settings_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  void Function(String code)? unauthorizedBridge;

  // Choose repository implementation based on USE_MOCKS flag.
  final AuthRepository authRepository = AppConfig.useMocks
      ? MockAuthRepository()
      : ApiAuthRepository();
  final WearableSource wearableSource = AppConfig.useMocks
      ? MockWearableSource()
      : MockWearableSource(); // Real impl in T-10
  final DataRepository dataRepository = AppConfig.useMocks
      ? MockDataRepository(
          initialActiveSession: false,
          autoStartEligible: false,
        )
      : ApiDataRepository(
          fallbackMockRepository: MockDataRepository(
            initialActiveSession: false,
          ),
          onUnauthorized: (code) => unauthorizedBridge?.call(code),
        );

  // Offline Queue & Sync (T-09: FR-4.4, FR-4.5, NFR-2.2, NFR-2.4)
  final LocalStore localStore = SqfliteLocalStore();
  final ConnectivityService connectivityService = MockConnectivityService();
  final OfflineSyncService offlineSyncService = OfflineSyncService(
    localStore: localStore,
    connectivityService: connectivityService,
  );

  runApp(
    HealthNestApp(
      authRepository: authRepository,
      wearableSource: wearableSource,
      dataRepository: dataRepository,
      offlineSyncService: offlineSyncService,
      connectivityService: connectivityService,
      onRegisterUnauthorizedBridge: (callback) => unauthorizedBridge = callback,
    ),
  );
}

class HealthNestApp extends StatelessWidget {
  HealthNestApp({
    super.key,
    required this.authRepository,
    WearableSource? wearableSource,
    DataRepository? dataRepository,
    this.offlineSyncService,
    this.connectivityService,
    this.onRegisterUnauthorizedBridge,
  }) : wearableSource = wearableSource ?? MockWearableSource(),
       dataRepository = dataRepository ?? MockDataRepository();

  final AuthRepository authRepository;
  final WearableSource wearableSource;
  final DataRepository dataRepository;
  final OfflineSyncService? offlineSyncService;
  final ConnectivityService? connectivityService;
  final void Function(void Function(String code))? onRegisterUnauthorizedBridge;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<DataRepository>.value(value: dataRepository),
        ChangeNotifierProvider<AuthProvider>(
          create: (_) {
            final provider = AuthProvider(authRepository: authRepository)
              ..tryRestoreSession();
            onRegisterUnauthorizedBridge?.call((_) {
              provider.handleUnauthorized();
            });
            return provider;
          },
        ),
        ChangeNotifierProxyProvider<AuthProvider, ShiftSessionProvider>(
          create: (context) {
            final auth = context.read<AuthProvider>();
            return ShiftSessionProvider(
              dataRepository: dataRepository,
              wearableSource: wearableSource,
              offlineSyncService: offlineSyncService,
              connectivityService: connectivityService,
              userId: auth.currentUser?.id ?? 1,
              isAuthenticated: auth.status == AuthStatus.authenticated,
              onUnauthorized: (msg) =>
                  context.read<AuthProvider>().handleUnauthorized(msg),
            );
          },
          update: (context, auth, session) {
            final provider =
                session ??
                ShiftSessionProvider(
                  dataRepository: dataRepository,
                  wearableSource: wearableSource,
                  offlineSyncService: offlineSyncService,
                  connectivityService: connectivityService,
                  userId: auth.currentUser?.id ?? 1,
                  isAuthenticated: auth.status == AuthStatus.authenticated,
                  onUnauthorized: (msg) =>
                      context.read<AuthProvider>().handleUnauthorized(msg),
                );
            unawaited(
              provider.onAuthChanged(
                isAuthenticated: auth.status == AuthStatus.authenticated,
                userId: auth.currentUser?.id,
              ),
            );
            return provider;
          },
        ),
        ChangeNotifierProvider<HomeProvider>(
          create: (context) => HomeProvider(
            wearableSource: wearableSource,
            dataRepository: dataRepository,
            userId: context.read<AuthProvider>().currentUser?.id ?? 1,
          ),
        ),
        ChangeNotifierProvider<ConnectionProvider>(
          create: (_) => ConnectionProvider(wearableSource: wearableSource),
        ),
        ChangeNotifierProvider<HistoryProvider>(
          create: (context) => HistoryProvider(
            dataRepository: dataRepository,
            userId: context.read<AuthProvider>().currentUser?.id ?? 1,
          )..loadHistory(),
        ),
        if (offlineSyncService != null)
          ChangeNotifierProvider<OfflineSyncService>.value(
            value: offlineSyncService!..init(),
          ),
      ],
      child: _AppLifecycleBridge(
        child: MaterialApp(
          title: AppConfig.appTitle,
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          initialRoute: AppConstants.routeLogin,
          routes: {
            AppConstants.routeLogin: (context) => const LoginScreen(),
            AppConstants.routeForgotPassword: (context) =>
                const ForgotPasswordScreen(),
            AppConstants.routeHome: (context) =>
                const _AuthGate(child: HomeScreen()),
            AppConstants.routeBand: (context) =>
                const _AuthGate(child: BandScreen()),
            AppConstants.routeCheckIn: (context) =>
                const _AuthGate(child: CheckInScreen()),
            AppConstants.routeHistory: (context) =>
                const _AuthGate(child: HistoryScreen()),
            AppConstants.routeSettings: (context) =>
                const _AuthGate(child: SettingsScreen()),
          },
        ),
      ),
    );
  }
}

class _AppLifecycleBridge extends StatefulWidget {
  const _AppLifecycleBridge({required this.child});

  final Widget child;

  @override
  State<_AppLifecycleBridge> createState() => _AppLifecycleBridgeState();
}

class _AppLifecycleBridgeState extends State<_AppLifecycleBridge>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<ShiftSessionProvider>().onAppResumed();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Wrapper widget that guards routes behind authentication.
///
/// If the user is not authenticated, they are redirected to the login screen.
/// This satisfies the T-03 requirement: "unauthenticated user cannot reach home screen".
class _AuthGate extends StatelessWidget {
  const _AuthGate({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final authStatus = context.watch<AuthProvider>().status;

    if (authStatus == AuthStatus.unauthenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          Navigator.pushNamedAndRemoveUntil(
            context,
            AppConstants.routeLogin,
            (route) => false,
          );
        }
      });
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (authStatus == AuthStatus.unknown) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return child;
  }
}
