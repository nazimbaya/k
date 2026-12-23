import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// Service audio bornes utilisant un pool fixe de lecteurs réutilisables
/// (zéro création/destruction d'AudioPlayer à chaque tap -> aucune fuite de handles natifs).
class SoundService {
  static final SoundService _instance = SoundService._internal();
  factory SoundService() => _instance;
  SoundService._internal();

  static const int _popPoolSize = 3;

  AudioPlayer? _successPlayer;
  final List<AudioPlayer> _popPool = [];
  int _popIndex = 0;
  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;
    try {
      final successPlayer = AudioPlayer();
      await successPlayer.setReleaseMode(ReleaseMode.stop);
      await successPlayer.setSource(AssetSource('sounds/success.mp3'));
      _successPlayer = successPlayer;

      for (int i = 0; i < _popPoolSize; i++) {
        final player = AudioPlayer();
        await player.setReleaseMode(ReleaseMode.stop);
        await player.setSource(AssetSource('sounds/pop.mp3'));
        _popPool.add(player);
      }

      _initialized = true;
      debugPrint('[AUDIO] SoundService prêt (pool=$_popPoolSize).');
    } catch (e) {
      debugPrint('[AUDIO] Erreur init audio: $e');
    }
  }

  Future<void> playPop() async {
    if (!_initialized || _popPool.isEmpty) return;
    try {
      final player = _popPool[_popIndex];
      _popIndex = (_popIndex + 1) % _popPool.length;
      await player.stop();
      await player.seek(Duration.zero);
      await player.resume();
    } catch (e) {
      debugPrint('[AUDIO] Erreur pop: $e');
    }
  }

  Future<void> playSuccess() async {
    final player = _successPlayer;
    if (!_initialized || player == null) return;
    try {
      await player.stop();
      await player.seek(Duration.zero);
      await player.resume();
    } catch (e) {
      debugPrint('[AUDIO] Erreur success: $e');
    }
  }

  Future<void> dispose() async {
    for (final player in _popPool) {
      await player.dispose();
    }
    _popPool.clear();
    await _successPlayer?.dispose();
    _successPlayer = null;
    _initialized = false;
  }
}
