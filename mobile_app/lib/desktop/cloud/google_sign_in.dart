import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import 'cloud_queue.dart';

/// A sign-in problem, worded for the user. Never contains a token.
class GoogleSignInException implements Exception {
  const GoogleSignInException(this.message);

  final String message;

  @override
  String toString() => message;
}

enum GoogleSignInStatus {
  /// The OAuth client file from Google Cloud has not been chosen yet.
  noClient,
  signedOut,

  /// The browser is open and the user has not finished there.
  waiting,
  signedIn,

  /// Google no longer accepts the saved sign-in.
  expired,
}

/// Signs the edge node in to Google and hands out access tokens for
/// `GooglePhotosUploader.accessToken`.
///
/// This is Google's flow for desktop apps, read on 2026-12-26 at
/// developers.google.com/identity/protocols/oauth2/native-app. The user signs
/// in in their own browser, so this app never sees the password. The browser is
/// then sent to a small web server that runs here only for that moment.
///
/// The OAuth client and the refresh token are kept in [directory]. That must be
/// the app's own data folder and not the storage folder. They are plain files,
/// readable by anyone who can read this user's files.
class GoogleSignIn extends ChangeNotifier {
  GoogleSignIn({
    required this.directory,
    Future<bool> Function(Uri url)? openBrowser,
    Uri? tokenServer,
    this.timeout = const Duration(minutes: 5),
  })  : _openBrowser = openBrowser ??
            ((url) => launchUrl(url, mode: LaunchMode.externalApplication)),
        _tokenServer = tokenServer ?? Uri.parse('https://oauth2.googleapis.com');

  /// Only allows adding new items. The app cannot see the user's library.
  static const scope =
      'https://www.googleapis.com/auth/photoslibrary.appendonly';

  final Directory directory;

  /// How long the user has to finish in the browser.
  final Duration timeout;

  final Future<bool> Function(Uri url) _openBrowser;
  final Uri _tokenServer;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30);

  File get _clientFile => File(p.join(directory.path, 'client_secret.json'));
  File get _tokenFile => File(p.join(directory.path, 'token.json'));

  ({String id, String? secret})? _client;
  String? _refreshToken;
  String? _accessToken;
  DateTime _accessTokenEnds = DateTime.fromMillisecondsSinceEpoch(0);
  Future<String>? _refreshing;
  Completer<String>? _pending;
  bool _disposed = false;

  GoogleSignInStatus get status => _status;
  GoogleSignInStatus _status = GoogleSignInStatus.noClient;

  /// Reads what an earlier run saved. A damaged file counts as missing.
  Future<void> load() async {
    try {
      _client = _parseClient(await _clientFile.readAsString());
    } on Exception {
      _client = null;
    }
    try {
      final json = jsonDecode(await _tokenFile.readAsString());
      _refreshToken = (json as Map)['refresh_token'] as String;
    } catch (_) {
      _refreshToken = null;
    }
    _setStatus(_restingStatus);
  }

  /// Keeps a copy of the JSON file that Google Cloud offers for a client of the
  /// type "Desktop app".
  Future<void> useClientFile(File file) async {
    final String text;
    try {
      text = await file.readAsString();
    } on IOException {
      throw const GoogleSignInException('This file could not be read.');
    }
    final client = _parseClient(text);
    await _write(_clientFile, text);
    if (client.id != _client?.id) await _forget(); // tokens belong to a client
    _client = client;
    _setStatus(_restingStatus);
  }

  /// Opens the browser and completes when the user is signed in.
  Future<void> signIn() async {
    final client = _client;
    if (client == null) {
      throw const GoogleSignInException('Choose the OAuth client file first.');
    }
    if (_pending != null) {
      throw const GoogleSignInException('A sign-in is already open.');
    }
    final pending = _pending = Completer<String>();
    // Cancelling before anybody waits must not count as an unhandled error.
    pending.future.ignore();
    _setStatus(GoogleSignInStatus.waiting);

    HttpServer? server;
    try {
      // Loopback only: nobody else on the network can reach this port.
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final redirect = 'http://127.0.0.1:${server.port}';

      // state proves that the answer belongs to this sign-in. The verifier
      // makes a stolen code useless: Google only saw its hash (PKCE).
      final state = _randomText();
      final verifier = _randomText();
      final challenge = _base64(sha256.convert(ascii.encode(verifier)).bytes);
      server.listen((req) => _receive(req, state, pending));

      final opened = await _openBrowser(
          Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': client.id,
        'redirect_uri': redirect,
        'response_type': 'code',
        'scope': scope,
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'prompt': 'consent', // always gives a new refresh token
      }));
      if (!opened) {
        throw const GoogleSignInException('The browser could not be opened.');
      }

      final code = await pending.future.timeout(timeout,
          onTimeout: () => throw const GoogleSignInException(
              'The sign-in was not finished in time.'));
      final (status, json) = await _post('/token', {
        'grant_type': 'authorization_code',
        'client_id': client.id,
        'client_secret': ?client.secret,
        'code': code,
        'code_verifier': verifier,
        'redirect_uri': redirect,
      });
      if (status != HttpStatus.ok) {
        throw GoogleSignInException(
            'Google refused the sign-in (${json['error'] ?? status}).');
      }
      // The user can untick the permission and still finish.
      final granted = '${json['scope'] ?? ''}'.split(' ');
      final refresh = json['refresh_token'];
      if (!granted.contains(scope) || refresh is! String) {
        throw const GoogleSignInException(
            'Permission to add to Google Photos was not given.');
      }
      await _write(_tokenFile, jsonEncode({'refresh_token': refresh}));
      _refreshToken = refresh;
      _keepAccessToken(json);
    } on GoogleSignInException {
      rethrow;
    } on Exception {
      throw const GoogleSignInException(
          'The sign-in failed. Check the internet connection and try again.');
    } finally {
      _pending = null;
      // Not forced, so that the browser still gets its page.
      unawaited(server?.close());
      _setStatus(_restingStatus);
    }
  }

  /// Gives up waiting for the browser.
  void cancel() {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(
          const GoogleSignInException('The sign-in was cancelled.'));
    }
  }

  /// Forgets the sign-in here, then asks Google to end it too. Without internet
  /// only the first half works, and the user can finish it at
  /// myaccount.google.com/connections.
  Future<void> signOut() async {
    final token = _refreshToken;
    await _forget();
    _setStatus(_restingStatus);
    if (token == null) return;
    try {
      await _post('/revoke', {'token': token});
    } on Exception {
      // Gone from this computer, which is what the user can count on.
    }
  }

  /// A token that is valid for at least another minute. Pass this function to
  /// `GooglePhotosUploader`.
  ///
  /// Every failure is temporary for the queue: the files must wait until the
  /// user has signed in again, and not be given up.
  Future<String> accessToken() {
    final token = _accessToken;
    if (token != null && DateTime.now().isBefore(_accessTokenEnds)) {
      return Future.value(token);
    }
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<String> _refresh() async {
    final client = _client;
    final refresh = _refreshToken;
    if (client == null || refresh == null) {
      throw const CloudUploadException.temporary('Sign in to Google first');
    }
    final (status, json) = await _post('/token', {
      'grant_type': 'refresh_token',
      'client_id': client.id,
      'client_secret': ?client.secret,
      'refresh_token': refresh,
    });
    if (refresh != _refreshToken) {
      throw const CloudUploadException.temporary('The Google sign-in changed');
    }
    if (status == HttpStatus.ok) return _keepAccessToken(json);

    // Revoked, unused for months, or older than 7 days while the Google Cloud
    // project is in testing. Only a new sign-in helps.
    if (json['error'] == 'invalid_grant') {
      await _forget();
      _setStatus(GoogleSignInStatus.expired);
      throw const CloudUploadException.temporary('Sign in to Google again');
    }
    throw CloudUploadException.temporary(
        'Google gave no access token (${json['error'] ?? status})');
  }

  /// Answers the browser. Requests that do not carry our [state] are ignored,
  /// because any page or program on this computer can call this port.
  Future<void> _receive(
      HttpRequest req, String state, Completer<String> pending) async {
    final query = req.uri.queryParameters;
    final code = query['code'];
    final ours = query['state'] == state && !pending.isCompleted;
    final String text;
    if (ours && code != null) {
      text = 'You can close this page and go back to Photo Bridge.';
    } else if (ours) {
      text = 'You are not signed in. Go back to Photo Bridge to try again.';
    } else {
      text = 'Nothing to see here.';
      req.response.statusCode = HttpStatus.notFound;
    }
    try {
      req.response
        ..headers.contentType = ContentType.text
        ..persistentConnection = false
        ..write(text);
      await req.response.close();
    } on Exception {
      // The browser closed the page early. Its answer still counts.
    }
    if (!ours || pending.isCompleted) return;
    if (code != null) {
      pending.complete(code);
    } else {
      pending.completeError(GoogleSignInException(query['error'] ==
              'access_denied'
          ? 'The sign-in was refused in the browser.'
          : 'Google could not sign you in.'));
    }
  }

  String _keepAccessToken(Map<String, dynamic> json) {
    final token = json['access_token'];
    if (token is! String) {
      throw const CloudUploadException.temporary('Google gave no access token');
    }
    final seconds = (json['expires_in'] as num?)?.toInt() ?? 0;
    _accessTokenEnds = DateTime.now().add(Duration(seconds: seconds - 60));
    return _accessToken = token;
  }

  /// Status code and JSON body. The body is empty if it was not JSON.
  Future<(int, Map<String, dynamic>)> _post(
      String path, Map<String, String> form) async {
    const limit = Duration(seconds: 30);
    final req = await _http.postUrl(_tokenServer.replace(path: path));
    req.headers.contentType =
        ContentType('application', 'x-www-form-urlencoded');
    req.write(Uri(queryParameters: form).query);
    final res = await req.close().timeout(limit);
    final body = await utf8.decodeStream(res).timeout(limit);
    try {
      return (res.statusCode, jsonDecode(body) as Map<String, dynamic>);
    } catch (_) {
      return (res.statusCode, <String, dynamic>{});
    }
  }

  static ({String id, String? secret}) _parseClient(String text) {
    try {
      final client = (jsonDecode(text) as Map)['installed'] as Map;
      return (
        id: client['client_id'] as String,
        secret: client['client_secret'] as String?,
      );
    } catch (_) {
      throw const GoogleSignInException(
          'This is not an OAuth client file of the type "Desktop app".');
    }
  }

  Future<void> _forget() async {
    _refreshToken = _accessToken = null;
    if (await _tokenFile.exists()) await _tokenFile.delete();
  }

  /// Written to a second file and renamed, so a crash cannot leave half a file.
  Future<void> _write(File file, String text) async {
    await directory.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(file.path);
  }

  GoogleSignInStatus get _restingStatus => _client == null
      ? GoogleSignInStatus.noClient
      : _refreshToken == null
          ? GoogleSignInStatus.signedOut
          : GoogleSignInStatus.signedIn;

  void _setStatus(GoogleSignInStatus status) {
    if (_disposed) return;
    _status = status;
    notifyListeners();
  }

  /// 32 random bytes as 43 characters, the shortest verifier PKCE allows.
  static String _randomText() {
    final random = Random.secure();
    return _base64([for (var i = 0; i < 32; i++) random.nextInt(256)]);
  }

  static String _base64(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  @override
  void dispose() {
    cancel();
    _disposed = true;
    _http.close(force: true);
    super.dispose();
  }
}
