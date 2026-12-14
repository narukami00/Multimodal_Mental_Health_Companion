import 'package:flutter/foundation.dart';

import '../../core/models/consent.dart';
import '../../data/contracts/consent_repository.dart';

/// Holds what the user has agreed to, for the few things that need it.
///
/// Everything fails closed: until [load] completes, and for anything never
/// asked, declined, revoked or out of date, [isGranted] is false.
class ConsentController extends ChangeNotifier {
  ConsentController({
    required ConsentRepository repository,
    DateTime Function()? clock,
  }) : _repository = repository,
       _clock = clock ?? DateTime.now;

  final ConsentRepository _repository;
  final DateTime Function() _clock;
  ConsentLedger _ledger = const ConsentLedger();
  bool _isLoaded = false;

  bool get isLoaded => _isLoaded;

  /// Every decision made so far, oldest first.
  List<ConsentEvent> get history => _ledger.events;

  Future<void> load() async {
    _ledger = await _repository.load();
    _isLoaded = true;
    notifyListeners();
  }

  /// Whether the feature behind [key] may run right now.
  bool isGranted(ConsentKey key) => _ledger.isGranted(key);

  ConsentStatus statusOf(ConsentKey key) => _ledger.statusOf(key);

  /// Records agreement to the text currently on offer for [key].
  Future<void> grant(ConsentKey key) =>
      _decide(key, ConsentStatus.granted);

  /// Records a considered "no". A completed choice, so callers must not ask
  /// again unprompted. Also withdraws any active sub-grants that depend on
  /// [key] so re-granting [key] later can never silently resurrect them.
  Future<void> decline(ConsentKey key) async {
    _recordLocal(key, ConsentStatus.declined);
    _revokeChildrenLocal(key);
    await _repository.save(_ledger);
    notifyListeners();
  }

  /// Withdraws an earlier grant along with any active sub-grants that depend on
  /// [key] (so re-granting the parent later never silently resurrects a child).
  /// A key never granted is left alone, since "revoked" would claim something
  /// that did not happen.
  Future<void> revoke(ConsentKey key) async {
    var changed = false;
    final status = _ledger.statusOf(key);
    if (status == ConsentStatus.granted ||
        status == ConsentStatus.needsReconsent) {
      _recordLocal(key, ConsentStatus.revoked);
      changed = true;
    }
    if (_revokeChildrenLocal(key)) {
      changed = true;
    }
    if (!changed) return;
    await _repository.save(_ledger);
    notifyListeners();
  }

  bool _revokeChildrenLocal(ConsentKey parent) {
    var changed = false;
    for (final child in ConsentKey.all) {
      if (child.parent != parent) continue;
      final childStatus = _ledger.statusOf(child);
      if (childStatus == ConsentStatus.granted ||
          childStatus == ConsentStatus.needsReconsent) {
        _recordLocal(child, ConsentStatus.revoked);
        changed = true;
      }
      if (_revokeChildrenLocal(child)) {
        changed = true;
      }
    }
    return changed;
  }

  void _recordLocal(ConsentKey key, ConsentStatus status) {
    _ledger = _ledger.record(
      ConsentEvent(
        key: key.key,
        status: status,
        textVersion: key.currentVersion,
        occurredAt: _clock(),
      ),
    );
  }

  Future<void> _decide(ConsentKey key, ConsentStatus status) async {
    _recordLocal(key, status);
    await _repository.save(_ledger);
    notifyListeners();
  }
}
