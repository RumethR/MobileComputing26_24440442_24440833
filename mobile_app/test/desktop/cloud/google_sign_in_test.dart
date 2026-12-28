import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:photo_bridge/desktop/cloud/cloud_queue.dart';
import 'package:photo_bridge/desktop/cloud/google_sign_in.dart';

/// Stands in for Google and for the browser. Written from Google's
/// documentation, so it does not prove that the real Google accepts this.
void main() {
  late Directory root;
  late HttpServer google;
  late GoogleSignIn account;
  late Uri opened; // the page the browser was sent to

  final requests = <(String, Map<String, String>)>[];
  late int status;
  late Map<String, Object> answer;

  Future<void> Function(Uri url) user = (_) async {};

  /// What Google makes the browser do at the end: call our address.
  Future<int> visit(Map<String, String> query) async {
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse(opened
            .queryParameters['redirect_uri']!)
        .replace(path: '/', queryParameters: query));
    final res = await req.close();
    await res.drain<void>();
    client.close();
    return res.statusCode;
  }

  Future<void> agree(Uri url) =>
      visit({'code': 'c1', 'state': url.queryParameters['state']!});

  GoogleSignIn create({Duration timeout = const Duration(seconds: 10)}) =>
      GoogleSignIn(
        directory: Directory(p.join(root.path, 'google')),
        tokenServer: Uri.parse('http://127.0.0.1:${google.port}'),
        timeout: timeout,
        openBrowser: (url) async {
          opened = url;
          user(url); // like a real browser, not waited for
          return true;
        },
      );

  Future<File> clientFile([String type = 'installed', String id = 'id1']) =>
      File(p.join(root.path, 'download.json')).writeAsString(jsonEncode({
        type: {'client_id': id, 'client_secret': 's1'},
      }));

  File tokenFile() => File(p.join(root.path, 'google', 'token.json'));

  setUp(() async {
    requests.clear();
    status = 200;
    answer = {
      'access_token': 'a1',
      'refresh_token': 'r1',
      'expires_in': 3600,
      'scope': GoogleSignIn.scope,
    };
    user = agree;
    root = await Directory.systemTemp.createTemp('sign_in_test');
    google = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    google.listen((req) async {
      requests.add((
        req.uri.path,
        Uri.splitQueryString(await utf8.decodeStream(req)),
      ));
      req.response
        ..statusCode = status
        ..write(jsonEncode(answer));
      await req.response.close();
    });
    account = create();
    await account.useClientFile(await clientFile());
  });

  tearDown(() async {
    account.dispose();
    await google.close(force: true);
    await root.delete(recursive: true);
  });

  Matcher failsWith(String text) => throwsA(isA<GoogleSignInException>()
      .having((e) => e.message, 'message', contains(text)));

  final waits = throwsA(isA<CloudUploadException>()
      .having((e) => e.permanent, 'permanent', isFalse));

  test('sign-in asks only to add items, and proves itself with PKCE', () async {
    await account.signIn();

    expect(account.status, GoogleSignInStatus.signedIn);
    expect(opened.host, 'accounts.google.com');
    final asked = opened.queryParameters;
    expect(asked['scope'], GoogleSignIn.scope);
    expect(asked['redirect_uri'], startsWith('http://127.0.0.1:'));

    final (path, sent) = requests.single;
    expect(path, '/token');
    expect(sent['code'], 'c1');
    expect(sent['client_secret'], 's1');
    expect(sent['redirect_uri'], asked['redirect_uri']);
    final verifier = sent['code_verifier']!;
    expect(verifier.length, greaterThanOrEqualTo(43));
    expect(
        asked['code_challenge'],
        base64Url
            .encode(sha256.convert(ascii.encode(verifier)).bytes)
            .replaceAll('=', ''));

    expect(await account.accessToken(), 'a1');
    expect(requests, hasLength(1), reason: 'a fresh token is used again');
  });

  test('an answer with the wrong state is ignored', () async {
    late int stranger;
    user = (url) async {
      stranger = await visit({'code': 'evil', 'state': 'guess'});
      await agree(url);
    };
    await account.signIn();
    expect(stranger, HttpStatus.notFound);
    expect(requests.single.$2['code'], 'c1');
  });

  test('refusing, cancelling and waiting too long all end signed out',
      () async {
    user = (url) => visit(
        {'error': 'access_denied', 'state': url.queryParameters['state']!});
    await expectLater(account.signIn(), failsWith('refused in the browser'));

    user = (_) async => account.cancel();
    await expectLater(account.signIn(), failsWith('cancelled'));
    expect(account.status, GoogleSignInStatus.signedOut);

    user = (_) async {};
    final hasty = create(timeout: const Duration(milliseconds: 50));
    addTearDown(hasty.dispose);
    await hasty.load();
    await expectLater(hasty.signIn(), failsWith('in time'));

    expect(requests, isEmpty);
    expect(await tokenFile().exists(), isFalse);
  });

  test('the port is closed after the sign-in', () async {
    await account.signIn();
    await expectLater(visit({}), throwsA(isA<SocketException>()));
  });

  test('a sign-in without the Google Photos permission does not count',
      () async {
    answer['scope'] = 'openid';
    await expectLater(account.signIn(), failsWith('Permission'));
    expect(account.status, GoogleSignInStatus.signedOut);
    expect(await tokenFile().exists(), isFalse);
  });

  test('after a restart the saved sign-in gets a new access token', () async {
    await account.signIn();
    requests.clear();
    answer = {'access_token': 'a2', 'expires_in': 3600};

    final restarted = create();
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.status, GoogleSignInStatus.signedIn);
    expect(
        await Future.wait([restarted.accessToken(), restarted.accessToken()]),
        ['a2', 'a2']);
    final (_, sent) = requests.single; // both calls shared one request
    expect(sent['grant_type'], 'refresh_token');
    expect(sent['refresh_token'], 'r1');
  });

  test('a token that is about to end is replaced', () async {
    answer['expires_in'] = 30;
    await account.signIn();
    answer = {'access_token': 'a2', 'expires_in': 3600};
    expect(await account.accessToken(), 'a2');
  });

  test('an expired sign-in asks for a new one, and files keep waiting',
      () async {
    answer['expires_in'] = 0;
    await account.signIn();
    status = 400;
    answer = {'error': 'invalid_grant'};
    await expectLater(account.accessToken(), waits);
    expect(account.status, GoogleSignInStatus.expired);
    expect(await tokenFile().exists(), isFalse);
  });

  test('a fault at Google does not end the sign-in', () async {
    answer['expires_in'] = 0;
    await account.signIn();
    status = 503;
    await expectLater(account.accessToken(), waits);
    expect(account.status, GoogleSignInStatus.signedIn);
  });

  test('sign-out removes the token here and revokes it at Google', () async {
    await account.signIn();
    requests.clear();
    await account.signOut();
    expect(account.status, GoogleSignInStatus.signedOut);
    expect(await tokenFile().exists(), isFalse);
    expect(requests.single.$1, '/revoke');
    expect(requests.single.$2, {'token': 'r1'});
    await expectLater(account.accessToken(), waits);
  });

  test('only a desktop client file is accepted, and a new one signs out',
      () async {
    await account.signIn();
    await expectLater(account.useClientFile(await clientFile('web')),
        failsWith('Desktop app'));
    expect(account.status, GoogleSignInStatus.signedIn);
    await account.useClientFile(await clientFile('installed', 'id2'));
    expect(account.status, GoogleSignInStatus.signedOut);
  });

  test('a damaged token file counts as signed out', () async {
    await account.signIn();
    await tokenFile().writeAsString('{');
    final restarted = create();
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.status, GoogleSignInStatus.signedOut);
  });
}
