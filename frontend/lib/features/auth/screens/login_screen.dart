import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/api_config.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/kitten_decorations.dart';
import '../../../shared/services/diary_api_service.dart';
import '../../memories_diary/screens/memories_diary_screen.dart';

class LoginScreen extends ConsumerStatefulWidget {
  final String? initialNotice;

  const LoginScreen({super.key, this.initialNotice});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final TextEditingController _userIdController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();

  bool _isCreateAccount = false;
  bool _obscurePassword = true;
  bool _isLoading = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _errorMessage = widget.initialNotice;
  }

  @override
  void dispose() {
    _userIdController.dispose();
    _passwordController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _handleAuthSubmit() async {
    final userId = _userIdController.text.trim();
    final password = _passwordController.text;
    final name = _nameController.text.trim();

    if (userId.length < 3) {
      setState(() => _errorMessage = 'Please enter a User ID (at least 3 characters).');
      return;
    }
    if (password.length < 4) {
      setState(() => _errorMessage = 'Please enter a Password (at least 4 characters).');
      return;
    }
    if (_isCreateAccount && name.isEmpty) {
      setState(() => _errorMessage = 'Please enter your name to get started!');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final api = ref.read(diaryApiServiceProvider);
      if (_isCreateAccount) {
        await api.registerAccount(userId: userId, password: password, name: name);
      } else {
        await api.loginAccount(userId: userId, password: password);
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const MemoriesDiaryScreen()),
      );
    } catch (e) {
      final raw = e.toString().replaceFirst('Exception: ', '');
      if (!_isCreateAccount && raw.toLowerCase().contains('already logged in on another device')) {
        if (!mounted) return;
        setState(() => _isLoading = false);
        await _showTakeoverDialog(userId: userId, password: password);
        return;
      }
      setState(() {
        _errorMessage = raw.contains('SocketException') ||
                raw.contains('ClientException') ||
                raw.contains('TimeoutException')
            ? 'Unable to reach the server (${ApiConfig.baseUrl}). Please check your internet connection and ensure the backend is running.'
            : raw;
        _isLoading = false;
      });
    }
  }

  Future<void> _showTakeoverDialog({
    required String userId,
    required String password,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Account Active Elsewhere'),
        content: const Text(
          'This account is currently logged in on another device or a previous installation.\n\n'
          'Do you want to log out that session and sign in on this device?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Switch to This Device'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      await ref.read(diaryApiServiceProvider).loginAccount(
            userId: userId,
            password: password,
            forceLogin: true,
          );
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const MemoriesDiaryScreen()),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
      });
    }
  }

  Future<void> _openForgotPasswordOptions() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.help_outline_rounded, color: AppColors.primaryDark, size: 22),
            SizedBox(width: 8),
            Expanded(child: Text('Forgot User ID or Password?')),
          ],
        ),
        content: const Text(
          'You can either view a step-by-step guide to find your credentials in Google Drive, or connect Google Drive to fetch your password automatically (which also logs out other sessions).',
          style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary, height: 1.45),
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _showForgotGuideDialog();
            },
            icon: const Icon(Icons.menu_book_rounded, size: 18),
            label: const Text('Guide'),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _fetchPasswordFromDrive();
            },
            icon: const Icon(Icons.cloud_download_rounded, size: 18),
            label: const Text('Fetch from Drive'),
          ),
        ],
      ),
    );
  }

  void _showForgotGuideDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('How to Find Your Password'),
        content: const Text(
          'Your Minimee credentials are saved privately in your own Google Drive:\n\n'
          '1. Open Google Drive on your phone or browser.\n'
          '2. Open the "MemoriesDiary" folder and check "minimee_account.json".\n\n'
          'Or tap "Fetch from Drive" to connect Google Drive and retrieve it automatically.',
          style: TextStyle(fontSize: 13.5, color: AppColors.textPrimary, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(ctx);
              _fetchPasswordFromDrive();
            },
            child: const Text('Fetch from Drive'),
          ),
        ],
      ),
    );
  }

  Future<void> _fetchPasswordFromDrive() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final api = ref.read(diaryApiServiceProvider);
      final session = await api.getGoogleAuthSession(purpose: 'drive_recover');
      final url = session['auth_url'] ?? '';
      final sessionId = session['session_id'] ?? '';
      final uri = Uri.parse(url);
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication, webOnlyWindowName: '_self')) {
        throw Exception('Could not open browser for Google Drive sign-in.');
      }

      if (!kIsWeb && sessionId.isNotEmpty && mounted) {
        bool connected = false;
        for (var i = 0; i < 60; i++) {
          await Future.delayed(const Duration(seconds: 2));
          if (!mounted) return;
          connected = await api.pollAndSaveGoogleDriveAuth(sessionId);
          if (connected) break;
        }
        if (!connected) {
          throw Exception('Google Drive sign-in timed out. Please try again.');
        }
      }

      final recovered = await api.recoverCredentialsFromDrive();
      if (!mounted) return;
      final uid = recovered['user_id'] ?? '';
      final pw = recovered['password'] ?? '';
      setState(() {
        _isCreateAccount = false;
        _userIdController.text = uid;
        _passwordController.text = pw;
        _obscurePassword = false;
        _isLoading = false;
        _errorMessage = null;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 5),
          content: Text(
            'Password fetched from Google Drive & other sessions logged out! Tap Sign In to continue.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Stack(
          children: [
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xFFFDF0EE),
                    Color(0xFFFCE6E4),
                    Color(0xFFFFF8F6),
                  ],
                ),
              ),
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 18, 22, 96),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 430),
                    child: Column(
                      children: [
                        const PinkBowWidget(width: 52, height: 28),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.pets_rounded,
                              size: 16,
                              color: AppColors.textSecondary.withValues(alpha: 0.75),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Minimee',
                              style: AppTheme.displaySerif(
                                fontSize: 30,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        const Text(
                          '💗 Cozy Kitten Calendar & Memory Space 💗',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primaryDark,
                          ),
                        ),
                        const SizedBox(height: 30),

                        // Auth card with peeking kitten & bow
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: AppColors.surface,
                                borderRadius: BorderRadius.circular(26),
                                border: Border.all(color: AppColors.border, width: 1.3),
                                boxShadow: [
                                  BoxShadow(
                                    color: AppColors.primary.withValues(alpha: 0.12),
                                    blurRadius: 18,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                              child: DashedBorderBox(
                                borderRadius: 21,
                                color: AppColors.border,
                                padding: const EdgeInsets.fromLTRB(18, 22, 18, 20),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        ClipRRect(
                                          borderRadius: BorderRadius.circular(14),
                                          child: Image.asset(
                                            'assets/images/kitten_avatar.jpg',
                                            width: 48,
                                            height: 48,
                                            fit: BoxFit.cover,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                _isCreateAccount ? 'Create Your Diary' : 'Welcome Back',
                                                style: AppTheme.displaySerif(
                                                  fontSize: 20,
                                                  fontWeight: FontWeight.w700,
                                                  color: AppColors.textPrimary,
                                                ),
                                              ),
                                              const Text(
                                                'One active device session for your privacy',
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  color: AppColors.textSecondary,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 16),

                                    // Sign In / Create Account segmented toggle
                                    Container(
                                      padding: const EdgeInsets.all(4),
                                      decoration: BoxDecoration(
                                        color: AppColors.surfaceVariant,
                                        borderRadius: BorderRadius.circular(22),
                                        border: Border.all(color: AppColors.border),
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: _buildModeButton(
                                              label: 'Sign In',
                                              selected: !_isCreateAccount,
                                              onTap: () => setState(() {
                                                _isCreateAccount = false;
                                                _errorMessage = null;
                                              }),
                                            ),
                                          ),
                                          Expanded(
                                            child: _buildModeButton(
                                              label: 'Create Account',
                                              selected: _isCreateAccount,
                                              onTap: () => setState(() {
                                                _isCreateAccount = true;
                                                _errorMessage = null;
                                              }),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 16),

                                    if (_isCreateAccount) ...[
                                      TextField(
                                        controller: _nameController,
                                        textInputAction: TextInputAction.next,
                                        decoration: const InputDecoration(
                                          labelText: 'Your Name',
                                          hintText: 'e.g. Ramya',
                                          prefixIcon: Icon(Icons.face_rounded, color: AppColors.primary),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                    ],

                                    TextField(
                                      controller: _userIdController,
                                      textInputAction: TextInputAction.next,
                                      autocorrect: false,
                                      decoration: const InputDecoration(
                                        labelText: 'User ID',
                                        hintText: 'Enter your Minimee User ID',
                                        prefixIcon: Icon(Icons.pets_rounded, color: AppColors.primary),
                                      ),
                                    ),
                                    const SizedBox(height: 12),

                                    TextField(
                                      controller: _passwordController,
                                      obscureText: _obscurePassword,
                                      onSubmitted: (_) => _isLoading ? null : _handleAuthSubmit(),
                                      decoration: InputDecoration(
                                        labelText: 'Password',
                                        hintText: 'Enter your password',
                                        prefixIcon: const Icon(Icons.lock_outline_rounded, color: AppColors.primary),
                                        suffixIcon: IconButton(
                                          icon: Icon(
                                            _obscurePassword
                                                ? Icons.visibility_outlined
                                                : Icons.visibility_off_outlined,
                                            color: AppColors.textSecondary,
                                          ),
                                          onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                                        ),
                                      ),
                                    ),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton(
                                        onPressed: _isLoading ? null : _openForgotPasswordOptions,
                                        style: TextButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        child: const Text(
                                          'Forgot User ID or Password?',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.primaryDark,
                                          ),
                                        ),
                                      ),
                                    ),

                                    if (_errorMessage != null) ...[
                                      const SizedBox(height: 12),
                                      Container(
                                        padding: const EdgeInsets.all(11),
                                        decoration: BoxDecoration(
                                          color: AppColors.expenseBackground,
                                          borderRadius: BorderRadius.circular(14),
                                          border: Border.all(color: AppColors.expense.withValues(alpha: 0.35)),
                                        ),
                                        child: Text(
                                          _errorMessage!,
                                          style: const TextStyle(
                                            color: AppColors.expense,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],

                                    const SizedBox(height: 18),

                                    Container(
                                      decoration: BoxDecoration(
                                        gradient: const LinearGradient(
                                          colors: [Color(0xFFEE7B94), Color(0xFFD25B76)],
                                        ),
                                        borderRadius: BorderRadius.circular(28),
                                        boxShadow: [
                                          BoxShadow(
                                            color: AppColors.primary.withValues(alpha: 0.32),
                                            blurRadius: 10,
                                            offset: const Offset(0, 4),
                                          ),
                                        ],
                                      ),
                                      padding: const EdgeInsets.all(3),
                                      child: DashedBorderBox(
                                        borderRadius: 25,
                                        color: Colors.white.withValues(alpha: 0.75),
                                        strokeWidth: 1.2,
                                        dashWidth: 4,
                                        dashSpace: 3,
                                        child: Material(
                                          color: Colors.transparent,
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(25),
                                            onTap: _isLoading ? null : _handleAuthSubmit,
                                            child: Padding(
                                              padding: const EdgeInsets.symmetric(vertical: 13),
                                              child: Center(
                                                child: _isLoading
                                                    ? const SizedBox(
                                                        width: 20,
                                                        height: 20,
                                                        child: CircularProgressIndicator(
                                                          strokeWidth: 2.2,
                                                          color: Colors.white,
                                                        ),
                                                      )
                                                    : Row(
                                                        mainAxisSize: MainAxisSize.min,
                                                        children: [
                                                          const Icon(Icons.pets_rounded, color: Colors.white, size: 18),
                                                          const SizedBox(width: 8),
                                                          Text(
                                                            _isCreateAccount ? 'Create Account' : 'Sign In to Minimee',
                                                            style: const TextStyle(
                                                              color: Colors.white,
                                                              fontWeight: FontWeight.w800,
                                                              fontSize: 15,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Positioned(
                              left: 14,
                              top: -32,
                              child: IgnorePointer(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(14),
                                  child: Image.asset(
                                    'assets/images/kitten_peek.jpg',
                                    width: 58,
                                    height: 44,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ),
                            ),
                            const Positioned(
                              right: 10,
                              top: -12,
                              child: IgnorePointer(
                                child: PinkBowWidget(width: 42, height: 24),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 14,
              bottom: 10,
              child: IgnorePointer(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/images/kitten_sit.jpg',
                    width: 80,
                    height: 80,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModeButton({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: selected ? AppColors.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: selected ? Colors.white : AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
