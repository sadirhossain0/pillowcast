import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Settings, read synchronously after [Prefs.load]. Changes notify listeners so screens update.
class Prefs extends ChangeNotifier {
  Prefs._(this._p);
  static late Prefs instance;
  final SharedPreferences _p;

  static Future<Prefs> load() async {
    instance = Prefs._(await SharedPreferences.getInstance());
    return instance;
  }

  static const quality = 'streamQuality';
  static const autoplay = 'autoplayNext';
  static const sleepFade = 'sleepFadeOut';
  static const sleepAction = 'sleepEndAction';
  static const volume = 'playerVolume';
  static const autoSkipIntro = 'autoSkipIntro';
  static const backgroundPlayback = 'backgroundPlayback';
  static const shakeToSnooze = 'shakeToSnooze';
  static const autoSkipCredits = 'autoSkipCredits';
  static const stillWatching = 'stillWatchingMinutes';
  static const bedtimeLook = 'bedtimeLook';
  static const sleptThrough = 'sleptThroughEpisodes';
  static const keepOnTop = 'keepPlayerOnTop';
  static const miniOpacity = 'miniPlayerOpacity';
  static const autoPiP = 'autoPictureInPicture';
  static const sleepMixMinutes = 'sleepMixMinutes';
  static const mixWatchedOnly = 'sleepMixWatchedOnly';
  static const hardwareVideo = 'hardwareVideo';
  static const autoUpdate = 'updateAutomatically';
  static const sleepFadeMinutes = 'sleepFadeMinutes';
  static const subtitleSize = 'subtitleSize';
  static const subtitleBackground = 'subtitleBackground';
  static const hideSubtitlesWhenSleeping = 'hideSubtitlesWhenSleeping';
  static const goToSleepMinutes = 'goToSleepMinutes';
  static const goToSleepDims = 'goToSleepDimsScreen';
  static const didBedtimeSetup = 'didBedtimeSetup';
  static const look = 'look';

  static const _defaults = <String, Object>{
    quality: 'original',
    autoplay: true,
    sleepFade: true,
    sleepAction: 'pause',
    volume: 100.0,
    backgroundPlayback: true,
    shakeToSnooze: true,
    autoSkipIntro: true,
    autoSkipCredits: true,
    mixWatchedOnly: true,
    stillWatching: 60,
    bedtimeLook: true,
    sleptThrough: 'ask',
    keepOnTop: false,
    miniOpacity: 1.0,
    autoPiP: true,
    hardwareVideo: true,
    sleepMixMinutes: 60,
    sleepFadeMinutes: 3,
    subtitleSize: 100,
    subtitleBackground: 'shadow',
    hideSubtitlesWhenSleeping: false,
    goToSleepMinutes: 60,
    goToSleepDims: false,
    didBedtimeSetup: false,
    look: 'sidebar',
    autoUpdate: true,
  };

  bool getBool(String k) => _p.getBool(k) ?? (_defaults[k] as bool? ?? false);
  int getInt(String k) => _p.getInt(k) ?? (_defaults[k] as int? ?? 0);
  double getDouble(String k) => _p.getDouble(k) ?? (_defaults[k] as double? ?? 0);
  String getString(String k) => _p.getString(k) ?? (_defaults[k] as String? ?? '');
  String? getStringOrNull(String k) => _p.getString(k);

  void setBool(String k, bool v) {
    _p.setBool(k, v);
    notifyListeners();
  }

  void setInt(String k, int v) {
    _p.setInt(k, v);
    notifyListeners();
  }

  void setDouble(String k, double v) {
    _p.setDouble(k, v);
    notifyListeners();
  }

  void setString(String k, String v) {
    _p.setString(k, v);
    notifyListeners();
  }

  void remove(String k) {
    _p.remove(k);
    notifyListeners();
  }

  /// Back to the defaults. For tests.
  Future<void> clear() async {
    await _p.clear();
    notifyListeners();
  }
}

/// The Plex sign-in token: the system's secure store (Windows Credential Manager, Android Keystore,
/// Linux Secret Service). Falls back to ordinary settings where no secure store is available.
class SecretStore {
  SecretStore({FlutterSecureStorage? storage}) : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  static const _fallbackPrefix = 'secret.';

  /// Tests use memory only.
  static bool inMemory = false;
  static final Map<String, String> _memory = {};

  Future<String?> read(String key) async {
    if (inMemory) return _memory[key];
    try {
      final v = await _storage.read(key: key);
      if (v != null) return v;
    } catch (_) {}
    return Prefs.instance.getStringOrNull(_fallbackPrefix + key);
  }

  Future<void> write(String key, String value) async {
    if (inMemory) {
      _memory[key] = value;
      return;
    }
    try {
      await _storage.write(key: key, value: value);
      Prefs.instance.remove(_fallbackPrefix + key);
      return;
    } catch (_) {}
    Prefs.instance.setString(_fallbackPrefix + key, value);
  }

  Future<void> delete(String key) async {
    if (inMemory) {
      _memory.remove(key);
      return;
    }
    try {
      await _storage.delete(key: key);
    } catch (_) {}
    Prefs.instance.remove(_fallbackPrefix + key);
  }
}
