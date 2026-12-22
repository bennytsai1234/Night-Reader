import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:night_reader/core/sync/google_drive_auth.dart';

/// 不碰真的 Google 登入：[inits] 依序是每次準備的結果。
class _Platform extends GoogleSignInPlatform {
  _Platform(this.inits);

  final List<Future<void> Function()> inits;
  int initCount = 0;

  @override
  Future<void> init(InitParameters params) => inits[initCount++]();

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
    ClientAuthorizationTokensForScopesParameters params,
  ) async => ClientAuthorizationTokenData(
    accessToken: 'token-of-${params.request.email}',
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Google 登入元件只準備一次，準備失敗時下次再試（ADR 0039）。整個 App 共用
/// 一個，所以這裡只有一項測試，從還沒準備好開始走完。
void main() {
  test('準備失敗後再按一次會重新準備；準備好之後不再重複', () async {
    final previous = GoogleSignInPlatform.instance;
    addTearDown(() => GoogleSignInPlatform.instance = previous);
    final gate = Completer<void>();
    final platform = _Platform([() => gate.future, () async {}]);
    GoogleSignInPlatform.instance = platform;
    final auth = GoogleSignInDriveAuth.instance;

    // 同時要的兩個等同一次準備，一起失敗。
    final failures = [
      for (final account in ['a@example.com', 'b@example.com'])
        expectLater(auth.token(account), throwsA(isA<PlatformException>())),
    ];
    gate.completeError(PlatformException(code: 'unavailable'));
    await Future.wait(failures);
    expect(platform.initCount, 1);

    expect(await auth.token('a@example.com'), 'token-of-a@example.com');
    expect(await auth.token('b@example.com'), 'token-of-b@example.com');
    expect(platform.initCount, 2);
  });
}
