import 'package:flutter/foundation.dart';

import '../../../core/errors/exceptions.dart';
import '../../../data/models/user.dart';
import '../../../data/repositories/auth_repository.dart';

/// Authentication states for the auth flow.
enum AuthStatus {
  /// Initial state — checking for existing session.
  unknown,

  /// User is authenticated.
  authenticated,

  /// User is not authenticated.
  unauthenticated,
}

/// Manages authentication session state.
///
/// Wraps [AuthRepository] for employee login, logout, and session restoration.
class AuthProvider extends ChangeNotifier {
  AuthProvider({required AuthRepository authRepository})
    : _authRepo = authRepository;

  final AuthRepository _authRepo;

  // ---------------------------------------------------------------------------
  // State
  // ---------------------------------------------------------------------------

  AuthStatus _status = AuthStatus.unknown;
  AuthStatus get status => _status;

  User? _currentUser;
  User? get currentUser => _currentUser;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  // ---------------------------------------------------------------------------
  // Bootstrap — call once at app start to restore session
  // ---------------------------------------------------------------------------

  /// Check for a persisted token and restore the session if valid.
  Future<void> tryRestoreSession() async {
    _setLoading(true);

    try {
      final user = await _authRepo.getCurrentUser();
      if (user != null && user.role == 'EMPLOYEE' && user.isActive) {
        _currentUser = user;
        _status = AuthStatus.authenticated;
      } else {
        if (user != null) {
          await _authRepo.logout();
          _errorMessage = 'This app is for active employee accounts only.';
        }
        _currentUser = null;
        _status = AuthStatus.unauthenticated;
      }
    } on AppException catch (error) {
      _currentUser = null;
      _status = AuthStatus.unauthenticated;
      _errorMessage = error.message;
    } finally {
      _setLoading(false);
    }
  }

  // ---------------------------------------------------------------------------
  // Login
  // ---------------------------------------------------------------------------

  /// Authenticate with [email] and [password].
  Future<bool> login({required String email, required String password}) async {
    _clearError();
    _setLoading(true);

    if (email.trim().isEmpty || password.isEmpty) {
      _errorMessage = 'Please enter your email and password.';
      _setLoading(false);
      return false;
    }

    try {
      final user = await _authRepo.login(email: email, password: password);
      if (user == null) {
        _errorMessage = 'Invalid email or password. Please try again.';
        return false;
      }

      if (user.role != 'EMPLOYEE' || !user.isActive) {
        await _authRepo.logout();
        _errorMessage = user.role != 'EMPLOYEE'
            ? 'This app is for employee accounts only.'
            : 'This account is inactive. Please contact Human Resources.';
        return false;
      }

      _currentUser = user;
      _status = AuthStatus.authenticated;
      return true;
    } on AppException catch (error) {
      _errorMessage = error.message;
      return false;
    } finally {
      _setLoading(false);
    }
  }

  // ---------------------------------------------------------------------------
  // Logout & 401 Session Expiration
  // ---------------------------------------------------------------------------

  /// Log out the current user, clear persisted token, reset state.
  Future<bool> logout() async {
    _clearError();
    _setLoading(true);
    try {
      await _authRepo.logout();
      _currentUser = null;
      _status = AuthStatus.unauthenticated;
      return true;
    } on AppException catch (error) {
      _errorMessage = error.message;
      return false;
    } finally {
      _setLoading(false);
    }
  }

  /// Transition to unauthenticated when a protected API route returns 401.
  void handleUnauthorized([String? message]) {
    if (_status == AuthStatus.unauthenticated && _currentUser == null) return;
    _currentUser = null;
    _status = AuthStatus.unauthenticated;
    _isLoading = false;
    _errorMessage =
        message ?? 'Your sign-in has expired. Please sign in again.';
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  void _setLoading(bool value) {
    _isLoading = value;
    notifyListeners();
  }

  void _clearError() {
    _errorMessage = null;
  }
}
