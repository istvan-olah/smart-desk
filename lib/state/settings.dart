import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/models.dart';

/// A named target height stored in the app (README §6.2), independent of the desk presets.
class Favourite {
  const Favourite(this.name, this.height, {this.icon = 'desk'});
  final String name;
  final double height;
  final String icon;

  Map<String, dynamic> toJson() => {'name': name, 'height': height, 'icon': icon};
  factory Favourite.fromJson(Map<String, dynamic> j) =>
      Favourite(j['name'] as String, (j['height'] as num).toDouble(), icon: j['icon'] as String? ?? 'desk');

  IconData get iconData => favouriteIcons[icon] ?? Icons.height;

  static const favouriteIcons = <String, IconData>{
    'sit': Icons.event_seat_outlined,
    'stand': Icons.accessibility_new,
    'focus': Icons.center_focus_strong_outlined,
    'desk': Icons.desk_outlined,
  };
}

/// Persistent app settings (shared_preferences).
class AppSettings extends ChangeNotifier {
  AppSettings(this._prefs) {
    _load();
  }

  static Future<AppSettings> load() async => AppSettings(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;

  static const _kAddress = 'address';
  static const _kFavourites = 'favourites';
  static const _kPresets = 'learnedPresets';

  static const defaultFavourites = [
    Favourite('Sit', 72.0, icon: 'sit'),
    Favourite('Stand', 110.0, icon: 'stand'),
  ];

  String? _address;
  List<Favourite> _favourites = defaultFavourites;
  Map<DeskKey, double> _presets = {};

  /// Last working desk address (base URL), or null if never connected.
  String? get address => _address;
  List<Favourite> get favourites => List.unmodifiable(_favourites);

  /// Heights learned by watching where the desk stops after a preset press (README §6.4).
  Map<DeskKey, double> get learnedPresets => Map.unmodifiable(_presets);

  void _load() {
    _address = _prefs.getString(_kAddress);
    final fav = _prefs.getString(_kFavourites);
    if (fav != null) {
      try {
        _favourites = [for (final f in jsonDecode(fav) as List) Favourite.fromJson(f as Map<String, dynamic>)];
      } catch (_) {
        _favourites = defaultFavourites;
      }
    }
    final pr = _prefs.getString(_kPresets);
    if (pr != null) {
      try {
        _presets = {
          for (final e in (jsonDecode(pr) as Map<String, dynamic>).entries)
            DeskKey.parse(e.key): (e.value as num).toDouble(),
        };
      } catch (_) {
        _presets = {};
      }
    }
  }

  Future<void> setAddress(String? value) async {
    if (value == _address) return;
    _address = value;
    if (value == null) {
      await _prefs.remove(_kAddress);
    } else {
      await _prefs.setString(_kAddress, value);
    }
    notifyListeners();
  }

  Future<void> setFavourites(List<Favourite> list) async {
    _favourites = List.of(list);
    await _prefs.setString(_kFavourites, jsonEncode([for (final f in list) f.toJson()]));
    notifyListeners();
  }

  Future<void> learnPreset(DeskKey key, double height) async {
    if (_presets[key] == height) return;
    _presets = {..._presets, key: height};
    await _prefs.setString(_kPresets, jsonEncode({for (final e in _presets.entries) e.key.wire: e.value}));
    notifyListeners();
  }
}
