// Holds the recording-app login session (JWT, user, server base URL) and
// persists it with SharedPreferences.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_client.dart';
import '../models/recording.dart';

// Holds auth state and persists the JWT. UI listens via ChangeNotifier.
class SessionStore extends ChangeNotifier {
  SessionStore(this._api) {
    _api.token = null;
  }

  final ApiClient _api;

  String? _token;
  User? _user;
  String _baseUrl = 'http://10.0.2.2:8080';

  String? get token => _token;
  User? get user => _user;
  bool get isLoggedIn => _token != null;
  String get baseUrl => _baseUrl;

  static const _kToken = 'jwt';
  static const _kUser = 'user';
  static const _kBaseUrl = 'base_url';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _baseUrl = prefs.getString(_kBaseUrl) ?? _baseUrl;
    _applyBaseUrl(_baseUrl);

    final token = prefs.getString(_kToken);
    final userJson = prefs.getString(_kUser);
    if (token != null && userJson != null) {
      _token = token;
      _user = User.fromJson(jsonDecode(userJson) as Map<String, dynamic>);
      _api.token = token;
    }
    notifyListeners();
  }

  Future<void> setBaseUrl(String url) async {
    _baseUrl = url.trim();
    _applyBaseUrl(_baseUrl);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, _baseUrl);
    notifyListeners();
  }

  void _applyBaseUrl(String url) => _api.baseUrl = url;

  Future<void> login(String email, String password) async {
    final (token, user) = await _api.login(email, password);
    await _persist(token, user);
  }

  Future<void> register(String email, String password) async {
    final (token, user) = await _api.register(email, password);
    await _persist(token, user);
  }

  Future<void> _persist(String token, User user) async {
    _token = token;
    _user = user;
    _api.token = token;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kToken, token);
    await prefs.setString(_kUser, jsonEncode({'id': user.id, 'email': user.email}));
    notifyListeners();
  }

  Future<void> logout() async {
    _token = null;
    _user = null;
    _api.token = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kToken);
    await prefs.remove(_kUser);
    notifyListeners();
  }
}
