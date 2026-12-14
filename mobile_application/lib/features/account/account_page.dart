import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../core/widgets/detail_disclosure.dart';
import '../../services/account_service.dart';
import '../profile/profile_controller.dart';

/// One optional online account; local journals are never uploaded by this page.
class AccountPage extends StatefulWidget {
  const AccountPage({required this.profile, this.service, super.key});
  final ProfileController profile;
  final AccountService? service;
  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  AccountService get _service => widget.service ?? AccountService.instance;
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _create = false, _useEmail = false, _editing = false;
  bool _obscurePassword = true;
  bool _working = false;
  String? _message;
  String? _localPhoto;
  String? _googlePhoto;
  bool _clearPhoto = false;

  static const _sage = Color(0xFF3F9A7C);
  static const _danger = Color(0xFFC2453F);

  InputDecoration _inputDecoration(
    String label, {
    IconData? icon,
    Widget? suffix,
  }) {
    final palette = SolaceColors.from(context);
    final edge = palette.ink.withValues(alpha: 0.14);
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      labelText: label,
      labelStyle: TextStyle(
        color: palette.mutedInk,
        fontWeight: FontWeight.w600,
      ),
      prefixIcon: icon == null
          ? null
          : Icon(icon, size: 20, color: palette.mutedInk),
      suffixIcon: suffix,
      filled: true,
      fillColor: palette.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      border: border(edge),
      enabledBorder: border(edge),
      focusedBorder: border(kitAmber, 1.7),
      errorBorder: border(kitCoral),
      focusedErrorBorder: border(kitCoral, 1.7),
    );
  }

  // The app theme's own buttons (amber filled, outlined on the surface), only
  // stretched to the card width here.
  ButtonStyle _primaryButtonStyle() =>
      FilledButton.styleFrom(minimumSize: const Size.fromHeight(50));

  ButtonStyle _secondaryButtonStyle() =>
      OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48));

  static const _bodyStyle = TextStyle(
    fontSize: 13,
    height: 1.45,
    fontWeight: FontWeight.w600,
    color: kitSoft,
  );

  @override
  void initState() {
    super.initState();
    _name.text = widget.profile.profile.displayName ?? '';
    _localPhoto = widget.profile.profile.avatarPath;
    _service.initialize().then((_) {
      final identity = _service.identity;
      if (identity != null) _prefill(identity, edit: false);
    });
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_working) return;
    setState(() {
      _working = true;
      _message = null;
    });
    try {
      await action();
    } on AccountProblem catch (error) {
      if (mounted) {
        setState(() => _message = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'Could not finish. Your local history has not changed. Please try again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _working = false);
      }
    }
  }

  void _prefill(AccountIdentity identity, {bool edit = true}) {
    if (!mounted) return;
    setState(() {
      if (edit) _editing = true;
      if (_name.text.trim().isEmpty) _name.text = identity.displayName ?? '';
      if (_localPhoto == null) _googlePhoto = identity.photoUrl;
    });
  }

  Future<void> _emailAuth() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    await _run(() async {
      final identity = _create
          ? await _service.create(_email.text, _password.text)
          : await _service.signIn(_email.text, _password.text);
      _password.clear();
      _prefill(identity);
    });
  }

  Future<void> _pickPhoto() async {
    try {
      final photo = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 85,
      );
      if (photo != null && mounted) {
        setState(() {
          _localPhoto = photo.path;
          _googlePhoto = null;
          _clearPhoto = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'Could not open your photos. You can add a photo later.',
        );
      }
    }
  }

  Future<void> _confirmDeleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFFFFFDF7),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Text(
          'Delete online account?',
          style: TextStyle(fontWeight: FontWeight.w800, color: kitInk),
        ),
        content: const Text(
          'Removes your Firebase sign-in. Journal, forest and settings stay on this phone unless you erase them in Profile -> Your data.',
          style: TextStyle(color: kitSoft, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('account-delete-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFD9534F),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete account'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _attemptDelete();
  }

  void _clearAccountDraft() {
    _googlePhoto = null;
    _password.clear();
    _email.clear();
    _editing = _useEmail = _create = false;
    _obscurePassword = true;
    _name.text = widget.profile.profile.displayName ?? '';
    _localPhoto = widget.profile.profile.avatarPath;
    _clearPhoto = false;
  }

  Future<void> _attemptDelete() async {
    if (_working) return;
    setState(() {
      _working = true;
      _message = null;
    });
    var needsReauth = false;
    try {
      await _service.deleteAccount();
      if (mounted) _clearAccountDraft();
      if (mounted) {
        setState(() {
          _message =
              'Your online account was deleted. Your local history is still on this device.';
        });
      }
    } on AccountReauthRequired {
      needsReauth = true;
    } on AccountProblem catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'Could not delete the account. Your local history has not changed.',
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
    if (needsReauth && mounted) {
      final reauthed = await _promptReauth();
      if (reauthed && mounted) {
        await _attemptDelete();
      }
    }
  }

  Future<bool> _promptReauth() async {
    final passwordController = TextEditingController();
    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFFFFFDF7),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: const Text(
            'Confirm it is you',
            style: TextStyle(fontWeight: FontWeight.w800, color: kitInk),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Please sign in again before deleting your online account.',
                style: TextStyle(color: kitSoft, height: 1.35),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey('account-reauth-password'),
                controller: passwordController,
                obscureText: true,
                decoration: _inputDecoration(
                  'Password',
                  icon: Icons.lock_outline_rounded,
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const ValueKey('account-reauth-google'),
                style: _secondaryButtonStyle(),
                onPressed: () async {
                  try {
                    await _service.reauthenticateWithGoogle();
                    if (dialogContext.mounted) {
                      Navigator.of(dialogContext).pop(true);
                    }
                  } on AccountProblem catch (error) {
                    if (mounted) setState(() => _message = error.message);
                    if (dialogContext.mounted) {
                      Navigator.of(dialogContext).pop(false);
                    }
                  }
                },
                icon: const Icon(Icons.login_rounded),
                label: const Text('Confirm with Google'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('account-reauth-submit'),
              onPressed: () async {
                final pwd = passwordController.text;
                if (pwd.isEmpty) return;
                try {
                  await _service.reauthenticateWithPassword(pwd);
                  if (dialogContext.mounted) {
                    Navigator.of(dialogContext).pop(true);
                  }
                } on AccountProblem catch (error) {
                  if (mounted) setState(() => _message = error.message);
                  if (dialogContext.mounted) {
                    Navigator.of(dialogContext).pop(false);
                  }
                }
              },
              child: const Text('Confirm'),
            ),
          ],
        ),
      );
      return result == true;
    } finally {
      passwordController.dispose();
    }
  }

  Future<void> _saveProfile() => _run(() async {
    String? path = _localPhoto;
    if (_googlePhoto != null) {
      path = await _saveGooglePhoto(_googlePhoto!);
      if (path == null) {
        if (mounted) {
          setState(
            () => _message =
                'Your account is connected, but the photo could not be saved. Choose a photo or remove the suggestion and continue.',
          );
        }
        return;
      }
    } else if (path != null && path != widget.profile.profile.avatarPath) {
      path = await copyProfilePhoto(File(path));
    }
    await widget.profile.saveIdentity(
      displayName: _name.text.trim().isEmpty ? null : _name.text.trim(),
      avatarPath: path,
      clearDisplayName: _name.text.trim().isEmpty,
      clearAvatarPath: _clearPhoto,
    );
    if (mounted) Navigator.of(context).pop(true);
  });

  @override
  Widget build(BuildContext context) {
    final palette = SolaceColors.from(context);
    return Scaffold(
      backgroundColor: palette.background,
      body: ListenableBuilder(
        listenable: _service,
        builder: (context, _) {
          final identity = _service.identity;
          final disabled = _working || _service.busy;
          final ImageProvider? photo =
              _localPhoto != null && File(_localPhoto!).existsSync()
              ? FileImage(File(_localPhoto!))
              : _googlePhoto != null
              ? NetworkImage(_googlePhoto!)
              : null;
          Widget padded(Widget child, {double top = 0}) => Padding(
            padding: EdgeInsets.fromLTRB(20, top, 20, 0),
            child: child,
          );
          return HeroPageList(
            padding: const EdgeInsets.only(bottom: 36),
            children: [
              PageHero(
                scene: HeroScene.privacy,
                title: identity == null ? 'Solace account' : 'Your account',
                height: 152,
              ),
              if (identity == null) ...[
                if (!_service.ready)
                  padded(top: 14, _unavailableCard(disabled)),
                padded(top: 14, _signInCard(disabled)),
              ] else ...[
                padded(top: 14, _profileCard(identity, photo, disabled)),
                padded(_accountActions(disabled)),
              ],
              if (disabled)
                const Padding(
                  padding: EdgeInsets.all(14),
                  child: Center(
                    child: CircularProgressIndicator(color: kitAmber),
                  ),
                ),
              if (_message != null)
                padded(
                  top: 14,
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF4E2),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: kitAmber.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      _message!,
                      key: const ValueKey('account-message'),
                      semanticsLabel: _message,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: kitInk,
                      ),
                    ),
                  ),
                ),
              if (identity == null)
                padded(
                  top: 8,
                  Center(
                    child: TextButton(
                      key: const ValueKey('account-offline'),
                      onPressed: disabled
                          ? null
                          : () => Navigator.of(context).pop(false),
                      child: const Text('Continue on this device'),
                    ),
                  ),
                ),
              padded(top: 22, _whyAccountCard()),
            ],
          );
        },
      ),
    );
  }

  /// Clear split between local-only capabilities (no account needed) and
  /// server-backed features (authenticated via Firebase).
  Widget _whyAccountCard() {
    final colors = SolaceColors.from(context);
    Widget heading(String title) => Text(
      title,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w800,
        color: colors.ink,
      ),
    );
    return Column(
      key: const ValueKey('account-scope-card'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading('What needs an account?'),
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 16),
          child: Text(
            'Only managed servers need a Solace account. Pair your own server in Chat > Connection without signing in.',
            style: TextStyle(
              color: colors.mutedInk,
              height: 1.45,
              fontSize: 15,
            ),
          ),
        ),
        DetailDisclosure(
          title: 'See all features',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              heading('On this phone · No sign-in'),
              const SizedBox(height: 6),
              Text(
                'Check-ins and journals\nInsights and forest\nPhone patterns and goals\nTherapist PDF\nLocal backups',
                style: TextStyle(color: colors.mutedInk, height: 1.8),
              ),
              const SizedBox(height: 16),
              heading('With either server'),
              const SizedBox(height: 6),
              Text(
                'Sol chat and calls\nBackground AI features',
                style: TextStyle(color: colors.mutedInk, height: 1.8),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _unavailableCard(bool disabled) {
    return KitCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _service.initializing
                ? 'Checking online sign-in...'
                : 'Online sign-in unavailable',
            style: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w800,
              color: kitInk,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _service.initializing
                ? 'Checking online sign-in. You can continue on this device now.'
                : 'Online sign-in is unavailable. You can keep using Solace on this device.',
            style: _bodyStyle,
          ),
          TextButton(
            onPressed: disabled || _service.initializing
                ? null
                : () => _run(_service.retryInitialization),
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            child: const Text('Try online sign-in again'),
          ),
        ],
      ),
    );
  }

  Widget _signInCard(bool disabled) {
    final usable = !disabled && _service.ready;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _create ? 'Create an account' : 'Sign in',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: SolaceColors.from(context).ink,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Signing in won’t upload your history.',
              style: _bodyStyle.copyWith(
                color: SolaceColors.from(context).mutedInk,
              ),
            ),
            const SizedBox(height: 18),
            OutlinedButton.icon(
              key: const ValueKey('account-google'),
              style: _secondaryButtonStyle(),
              onPressed: usable
                  ? () => _run(() async => _prefill(await _service.google()))
                  : null,
              icon: const Icon(Icons.login_rounded, size: 20),
              label: const Text('Continue with Google'),
            ),
            if (!_useEmail) ...[
              TextButton(
                onPressed: usable
                    ? () => setState(() {
                        _useEmail = true;
                        _create = false;
                      })
                    : null,
                child: const Text('Use email'),
              ),
              TextButton(
                onPressed: usable
                    ? () => setState(() {
                        _useEmail = true;
                        _create = true;
                      })
                    : null,
                child: const Text('Create an account'),
              ),
            ] else ...[
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('account-email'),
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                autocorrect: false,
                decoration: _inputDecoration(
                  'Email',
                  icon: Icons.mail_outline_rounded,
                ),
                validator: (value) =>
                    value != null &&
                        RegExp(
                          r'^[^\s@]+@[^\s@]+\.[^\s@]+$',
                        ).hasMatch(value.trim())
                    ? null
                    : 'Enter a valid email address.',
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('account-password'),
                controller: _password,
                obscureText: _obscurePassword,
                autocorrect: false,
                enableSuggestions: false,
                autofillHints: [
                  _create ? AutofillHints.newPassword : AutofillHints.password,
                ],
                decoration: _inputDecoration(
                  'Password',
                  icon: Icons.lock_outline_rounded,
                  suffix: IconButton(
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 20,
                      color: kitMuted,
                    ),
                    tooltip: _obscurePassword
                        ? 'Show password'
                        : 'Hide password',
                  ),
                ),
                validator: (value) => value == null || value.isEmpty
                    ? 'Enter your password.'
                    : _create && value.length < 6
                    ? 'Use at least 6 characters.'
                    : null,
                onFieldSubmitted: (_) {
                  if (usable) _emailAuth();
                },
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('account-email-submit'),
                style: _primaryButtonStyle(),
                onPressed: usable ? _emailAuth : null,
                child: Text(_create ? 'Create account' : 'Sign in with email'),
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: disabled
                        ? null
                        : () => setState(() {
                            _create = !_create;
                            _message = null;
                          }),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                    child: Text(
                      _create
                          ? 'Already have an account? Sign in'
                          : 'New here? Create an account',
                    ),
                  ),
                  if (!_create)
                    TextButton(
                      onPressed: usable
                          ? () => _run(() async {
                              if (_email.text.trim().isEmpty) {
                                throw const AccountProblem(
                                  'Enter your email address first.',
                                );
                              }
                              await _service.resetPassword(_email.text);
                              if (mounted) {
                                setState(
                                  () => _message =
                                      'If an account uses this address, a password reset email will arrive.',
                                );
                              }
                            })
                          : null,
                      style: TextButton.styleFrom(
                        foregroundColor: kitSoft,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                      ),
                      child: const Text('Forgot password?'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Who is signed in, then the name and photo Solace greets them with.
  Widget _profileCard(
    AccountIdentity identity,
    ImageProvider? photo,
    bool disabled,
  ) {
    final verified = identity.emailVerified;
    const unverifiedColor = Color(0xFFB57A12);
    final smallButton = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      minimumSize: const Size(0, 34),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Semantics(
                button: true,
                label: 'Choose a photo',
                child: GestureDetector(
                  onTap: disabled
                      ? null
                      : () {
                          setState(() => _editing = true);
                          _pickPhoto();
                        },
                  child: CircleAvatar(
                    radius: 30,
                    backgroundColor: const Color(0xFFFFF3DC),
                    foregroundImage: photo,
                    onForegroundImageError: photo == null ? null : (_, _) {},
                    child: Icon(
                      Icons.person_outline_rounded,
                      size: 28,
                      color: SolaceColors.from(context).mutedInk,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.profile.profile.displayName != null)
                      Text(
                        widget.profile.profile.displayName!,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    Text(
                      identity.email ?? 'Solace account',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: SolaceColors.from(context).ink,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(
                          verified
                              ? Icons.check_circle_rounded
                              : Icons.error_outline_rounded,
                          size: 15,
                          color: verified ? _sage : unverifiedColor,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            verified
                                ? 'Email verified'
                                : 'Email not verified yet',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: verified ? _sage : unverifiedColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (!verified)
                      TextButton(
                        style: smallButton,
                        onPressed: disabled
                            ? null
                            : () => _run(() async {
                                await _service.verifyEmail();
                                if (mounted) {
                                  setState(
                                    () => _message =
                                        'Verification email requested. Check your inbox.',
                                  );
                                }
                              }),
                        child: const Text('Send verification email'),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: SolaceColors.from(context).border),
          if (!_editing)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Edit profile'),
              subtitle: const Text('Name and photo'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: disabled ? null : () => setState(() => _editing = true),
            )
          else ...[
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('account-display-name'),
              controller: _name,
              maxLength: 24,
              textCapitalization: TextCapitalization.words,
              decoration: _inputDecoration(
                'Name or nickname (optional)',
              ).copyWith(counterText: ''),
            ),
            Wrap(
              spacing: 14,
              children: [
                TextButton(
                  style: smallButton,
                  onPressed: disabled ? null : _pickPhoto,
                  child: Text(
                    photo == null ? 'Choose a photo' : 'Change photo',
                  ),
                ),
                if (_googlePhoto != null)
                  TextButton(
                    style: smallButton,
                    onPressed: disabled
                        ? null
                        : () => setState(() => _googlePhoto = null),
                    child: const Text('Skip suggested photo'),
                  ),
                if (_localPhoto != null)
                  TextButton(
                    style: smallButton.copyWith(
                      foregroundColor: const WidgetStatePropertyAll(_danger),
                    ),
                    onPressed: disabled
                        ? null
                        : () => setState(() {
                            _localPhoto = null;
                            _googlePhoto = null;
                            _clearPhoto = true;
                          }),
                    child: const Text('Remove photo'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey('account-save-profile'),
              style: _primaryButtonStyle(),
              onPressed: disabled ? null : _saveProfile,
              child: const Text('Save'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _accountActions(bool disabled) {
    Widget row({
      Key? key,
      required IconData icon,
      required String title,
      required String subtitle,
      required Color color,
      required VoidCallback? onTap,
    }) => InkWell(
      key: key,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        child: Row(
          children: [
            Icon(icon, size: 21, color: color),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                      color: SolaceColors.from(context).mutedInk,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return Column(
      children: [
        Divider(height: 1, color: SolaceColors.from(context).border),
        row(
          icon: Icons.logout_rounded,
          title: 'Sign out',
          subtitle: 'Your journals stay on this device.',
          color: SolaceColors.from(context).ink,
          onTap: disabled
              ? null
              : () => _run(() async {
                  await _service.signOut();
                  if (mounted) _clearAccountDraft();
                }),
        ),
        Divider(
          height: 1,
          thickness: 1,
          indent: 55,
          color: SolaceColors.from(context).border,
        ),
        row(
          key: const ValueKey('account-delete'),
          icon: Icons.delete_outline_rounded,
          title: 'Delete online account',
          subtitle: 'Removes your sign-in only. Local data stays here.',
          color: _danger,
          onTap: disabled ? null : _confirmDeleteAccount,
        ),
      ],
    );
  }
}

/// Also used by optional onboarding photo selection; no account required.
Future<String> copyProfilePhoto(File source) async {
  final dir = await getApplicationDocumentsDirectory();
  final target = File(
    '${dir.path}/avatar_${DateTime.now().microsecondsSinceEpoch}.jpg',
  );
  await source.copy(target.path);
  return target.path;
}

Future<String?> _saveGooglePhoto(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https') return null;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final response = await (await client.getUrl(
      uri,
    )).close().timeout(const Duration(seconds: 10));
    if (response.statusCode != 200 ||
        !(response.headers.contentType?.mimeType.startsWith('image/') ??
            false)) {
      return null;
    }
    final bytes = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 10))) {
      bytes.addAll(chunk);
      if (bytes.length > 5 * 1024 * 1024) return null;
    }
    final dir = await getApplicationDocumentsDirectory();
    final file = File(
      '${dir.path}/avatar_${DateTime.now().microsecondsSinceEpoch}.jpg',
    );
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

class AccountEntryCard extends StatelessWidget {
  const AccountEntryCard({
    required this.profile,
    this.service,
    this.onProfileSaved,
    super.key,
  });
  final ProfileController profile;
  final AccountService? service;
  final VoidCallback? onProfileSaved;
  @override
  Widget build(BuildContext context) {
    final account = service ?? AccountService.instance;
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) {
        final identity = account.identity;
        const sage = Color(0xFF3F9A7C);
        Future<void> openAccount() async {
          final saved = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => AccountPage(profile: profile, service: account),
            ),
          );
          if (saved == true) onProfileSaved?.call();
        }

        final email = identity?.email?.trim();
        return KitCard(
          onTap: openAccount,
          child: Row(
            children: [
              Icon(
                identity == null
                    ? Icons.person_add_alt_1_rounded
                    : Icons.verified_user_outlined,
                size: 24,
                color: identity == null ? const Color(0xFFB57A12) : sage,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      identity == null
                          ? 'Sign in or create an account'
                          : 'Your account',
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: kitInk,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      identity == null
                          ? 'For managed access only. Journaling and self-hosting need no account.'
                          : (email == null || email.isEmpty
                                ? 'Signed in'
                                : email),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: kitSoft,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(
                Icons.arrow_forward_ios_rounded,
                key: ValueKey('open-account'),
                size: 12,
                color: kitMuted,
              ),
            ],
          ),
        );
      },
    );
  }
}
