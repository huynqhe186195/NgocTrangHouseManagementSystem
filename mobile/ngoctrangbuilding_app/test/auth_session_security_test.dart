import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:ngoctrangbuilding_app/core/auth/app_session.dart';
import 'package:ngoctrangbuilding_app/core/auth/auth_models.dart';
import 'package:ngoctrangbuilding_app/core/auth/auth_repository.dart';
import 'package:ngoctrangbuilding_app/core/network/api_client.dart';
import 'package:ngoctrangbuilding_app/core/network/api_exception.dart';
import 'package:ngoctrangbuilding_app/features/tenant/tenant_account_repository.dart';

void main() {
  test(
    '401 while loading rental account clears the authenticated session',
    () async {
      final auth = _FakeAuthRepository();
      final session = AppSession(
        auth,
        TenantAccountRepository(
          (_) async => throw const ApiException(
            message: 'Phiên đăng nhập không hợp lệ hoặc đã hết hạn.',
            statusCode: 401,
            code: 'HTTP:401',
          ),
        ),
      );
      addTearDown(session.dispose);

      await expectLater(
        session.signIn('user', 'password'),
        throwsA(
          isA<ApiException>().having(
            (error) => error.isUnauthorized,
            'isUnauthorized',
            isTrue,
          ),
        ),
      );

      expect(session.isAuthenticated, isFalse);
      expect(session.user, isNull);
      expect(session.lastError?.isUnauthorized, isTrue);
      expect(auth.clearSessionCalls, 2);
    },
  );

  test(
    '403 while loading rental account remains a nonfatal account state',
    () async {
      final auth = _FakeAuthRepository();
      final session = AppSession(
        auth,
        TenantAccountRepository(
          (_) async => throw const ApiException(
            message: 'Bạn không có quyền thực hiện thao tác này.',
            statusCode: 403,
            code: 'HTTP:403',
          ),
        ),
      );
      addTearDown(session.dispose);

      await session.signIn('user', 'password');

      expect(session.isAuthenticated, isTrue);
      expect(session.tenantAccountError?.isForbidden, isTrue);
      expect(auth.clearSessionCalls, 1);
    },
  );

  test('owner login does not call tenant self-service endpoint', () async {
    final auth = _FakeAuthRepository(role: 'owner');
    var tenantRequestCount = 0;
    final session = AppSession(
      auth,
      TenantAccountRepository((_) async {
        tenantRequestCount++;
        throw StateError('Owner must not call tenant APIs');
      }),
    );
    addTearDown(session.dispose);

    await session.signIn('owner', 'password');

    expect(session.isAuthenticated, isTrue);
    expect(session.user?.roles, <String>['owner']);
    expect(tenantRequestCount, 0);
  });

  test(
    'unexpected account parsing errors are normalized and clear the session',
    () async {
      final auth = _FakeAuthRepository();
      final session = AppSession(
        auth,
        TenantAccountRepository(
          (_) async => throw const FormatException('bad payload'),
        ),
      );
      addTearDown(session.dispose);

      await expectLater(
        session.signIn('user', 'password'),
        throwsA(
          isA<ApiException>().having(
            (error) => error.code,
            'code',
            'Common:UnexpectedError',
          ),
        ),
      );

      expect(session.isAuthenticated, isFalse);
      expect(auth.clearSessionCalls, 2);
    },
  );

  test(
    'application configuration rejects malformed authenticated user fields',
    () {
      expect(
        () => ApplicationConfiguration.fromJson(<String, dynamic>{
          'currentUser': <String, dynamic>{
            'isAuthenticated': true,
            'id': 'user-1',
            'userName': 42,
          },
        }),
        throwsA(
          isA<ApiException>().having(
            (error) => error.code,
            'code',
            'Common:InvalidCurrentUser',
          ),
        ),
      );
    },
  );

  test('application configuration rejects malformed roles and policies', () {
    expect(
      () => ApplicationConfiguration.fromJson(<String, dynamic>{
        'currentUser': <String, dynamic>{
          'isAuthenticated': true,
          'id': 'user-1',
          'roles': <dynamic>['tenant', 42],
        },
      }),
      throwsA(
        isA<ApiException>().having(
          (error) => error.code,
          'code',
          'Common:InvalidCurrentUser',
        ),
      ),
    );
    expect(
      () => ApplicationConfiguration.fromJson(<String, dynamic>{
        'currentUser': <String, dynamic>{
          'isAuthenticated': true,
          'id': 'user-1',
        },
        'auth': <String, dynamic>{
          'grantedPolicies': <String, dynamic>{'Tenant.Read': 'true'},
        },
      }),
      throwsA(
        isA<ApiException>().having(
          (error) => error.code,
          'code',
          'Common:InvalidConfiguration',
        ),
      ),
    );
  });
  test('application configuration accepts nullable optional user fields', () {
    final configuration = ApplicationConfiguration.fromJson(<String, dynamic>{
      'currentUser': <String, dynamic>{
        'isAuthenticated': true,
        'id': 'user-1',
        'userName': null,
        'email': null,
        'name': null,
      },
    });

    expect(configuration.user?.id, 'user-1');
    expect(configuration.user?.userName, isEmpty);
    expect(configuration.user?.email, isNull);
    expect(configuration.user?.name, isNull);
  });

  test('ignores a stale concurrent sign-in result', () async {
    final auth = _DeferredAuthRepository();
    final session = AppSession(
      auth,
      TenantAccountRepository((_) async => <dynamic>[]),
    );
    addTearDown(session.dispose);

    final first = session.signIn('first', 'password');
    await auth.signInStarted(0);
    final second = session.signIn('second', 'password');
    await auth.signInStarted(1);

    auth.completeSignIn(1, _token('second'));
    await auth.configurationStarted(0);
    auth.completeConfiguration(0, _configuration('second'));
    await second;
    expect(session.user?.id, 'second');
    expect(session.busy, isFalse);

    auth.completeSignIn(0, _token('first'));
    await first;
    expect(session.user?.id, 'second');
    expect(session.busy, isFalse);
  });

  test('sign-out invalidates an in-flight sign-in', () async {
    final auth = _DeferredAuthRepository();
    final session = AppSession(
      auth,
      TenantAccountRepository((_) async => <dynamic>[]),
    );
    addTearDown(session.dispose);

    final login = session.signIn('user', 'password');
    await auth.signInStarted(0);
    session.signOut();
    auth.completeSignIn(0, _token('late'));

    await login;
    expect(session.isAuthenticated, isFalse);
    expect(session.user, isNull);
    expect(session.tenantOverview, isNull);
    expect(session.busy, isFalse);
  });

  test('dispose invalidates an in-flight sign-in without notifying', () async {
    final auth = _DeferredAuthRepository();
    final session = AppSession(
      auth,
      TenantAccountRepository((_) async => <dynamic>[]),
    );
    var notifications = 0;
    session.addListener(() => notifications++);

    final login = session.signIn('user', 'password');
    await auth.signInStarted(0);
    final beforeDispose = notifications;
    session.dispose();
    auth.completeSignIn(0, _token('late'));

    await login;
    expect(notifications, beforeDispose);
  });

  test('a stale selection response cannot overwrite a newer account', () async {
    final auth = _FakeAuthRepository();
    final detailRequests = <String, Completer<dynamic>>{};
    final session = AppSession(
      auth,
      TenantAccountRepository((path) {
        if (path == '/api/mobile/rental-account') {
          return Future.value(_accountListJson('account-a', 'account-b'));
        }
        if (path == '/api/mobile/rental-account/account-a' ||
            path == '/api/mobile/rental-account/account-b') {
          final id = path.split('/').last;
          final request = Completer<dynamic>();
          detailRequests[id] = request;
          return request.future;
        }
        throw StateError('Unexpected tenant API path: $path');
      }),
    );
    addTearDown(session.dispose);
    await session.signIn('user', 'password');
    expect(session.tenantOverview, isNull);

    final first = session.selectTenantAccount('account-a');
    final second = session.selectTenantAccount('account-b');
    while (detailRequests.length < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    detailRequests['account-b']!.complete(
      _overviewJson('new-account-b', accountId: 'account-b'),
    );
    await second;
    detailRequests['account-a']!.complete(
      _overviewJson('old-account-a', accountId: 'account-a'),
    );
    await first;

    expect(session.selectedTenantAccountId, 'account-b');
    expect(session.tenantOverview?.account.id, 'account-b');
    expect(session.tenantOverview?.account.displayName, 'new-account-b');
    expect(session.tenantAccountBusy, isFalse);
  });

  test('dispose invalidates an in-flight tenant load', () async {
    final auth = _FakeAuthRepository();
    final request = Completer<dynamic>();
    var listCall = 0;
    final session = AppSession(
      auth,
      TenantAccountRepository((path) {
        if (path == '/api/mobile/rental-account') {
          return Future.value(_accountListJson('account-1'));
        }
        if (path == '/api/mobile/rental-account/account-1') {
          if (listCall++ == 0) {
            return Future.value(
              _overviewJson('initial', accountId: 'account-1'),
            );
          }
          return request.future;
        }
        throw StateError('Unexpected tenant API path: $path');
      }),
    );
    await session.signIn('user', 'password');
    final load = session.loadTenantAccount();
    while (listCall < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    var notifications = 0;
    session.addListener(() => notifications++);
    final beforeDispose = notifications;
    session.dispose();
    request.complete(_overviewJson('late', accountId: 'account-1'));
    await load;
    expect(notifications, beforeDispose);
  });

  test('does not render an overview bound to another identity', () async {
    final session = AppSession(
      _FakeAuthRepository(),
      TenantAccountRepository((path) async {
        if (path == '/api/mobile/rental-account') {
          return _accountListJson('account-1');
        }
        return _overviewJson(
          'foreign',
          accountId: 'account-1',
          identityId: 'other-user',
        );
      }),
    );
    addTearDown(session.dispose);

    await expectLater(
      session.signIn('user', 'password'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.code,
          'code',
          'Common:RentalAccountIdentityMismatch',
        ),
      ),
    );

    expect(session.tenantOverview, isNull);
    expect(session.selectedTenantAccountId, isNull);
    expect(session.tenantAccountError, isNull);
    expect(session.isAuthenticated, isFalse);
  });

  test('token expiry uses the safety skew', () {
    expect(
      TokenSet(
        accessToken: 'expired',
        expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
      ).isExpired,
      isTrue,
    );
    expect(
      TokenSet(
        accessToken: 'valid',
        expiresAt: DateTime.now().add(const Duration(minutes: 5)),
      ).isExpired,
      isFalse,
    );
  });
}

class _DeferredAuthRepository extends AuthRepository {
  _DeferredAuthRepository() : super(ApiClient(baseUrl: 'http://127.0.0.1'));

  final _signInResults = <Completer<TokenSet>>[];
  final _configurationResults = <Completer<ApplicationConfiguration>>[];

  Future<void> signInStarted(int index) async {
    while (_signInResults.length <= index) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> configurationStarted(int index) async {
    while (_configurationResults.length <= index) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void completeSignIn(int index, TokenSet token) {
    _signInResults[index].complete(token);
  }

  void completeConfiguration(int index, ApplicationConfiguration value) {
    _configurationResults[index].complete(value);
  }

  @override
  Future<TokenSet> signIn({
    required String username,
    required String password,
  }) {
    final result = Completer<TokenSet>();
    _signInResults.add(result);
    return result.future;
  }

  @override
  Future<ApplicationConfiguration> loadConfiguration() {
    final result = Completer<ApplicationConfiguration>();
    _configurationResults.add(result);
    return result.future;
  }

  @override
  void clearSession() {}
}

class _FakeAuthRepository extends AuthRepository {
  _FakeAuthRepository({this.role = 'tenant'})
    : super(ApiClient(baseUrl: 'http://127.0.0.1'));

  final String role;
  int clearSessionCalls = 0;

  @override
  Future<TokenSet> signIn({
    required String username,
    required String password,
  }) async => TokenSet(
    accessToken: 'test-access-token',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
  );

  @override
  Future<ApplicationConfiguration> loadConfiguration() async =>
      ApplicationConfiguration(
        user: CurrentUser(
          id: 'user-1',
          userName: 'user',
          name: 'Nguyễn An',
          roles: <String>[role],
        ),
        grantedPolicies: <String, bool>{},
      );

  @override
  void clearSession() {
    clearSessionCalls++;
  }
}

TokenSet _token(String id) => TokenSet(
  accessToken: '$id-token',
  expiresAt: DateTime.now().add(const Duration(hours: 1)),
);

ApplicationConfiguration _configuration(String id) => ApplicationConfiguration(
  user: CurrentUser(
    id: id,
    userName: id,
    name: id,
    roles: const <String>['tenant'],
  ),
  grantedPolicies: const <String, bool>{},
);

Map<String, dynamic> _overviewJson(
  String id, {
  String? accountId,
  String identityId = 'user-1',
}) =>
    <String, dynamic>{
      'currentUser': <String, dynamic>{
        'identityUserId': identityId,
        'tenantId': id,
        'displayName': id,
        'accessRole': 'PrimaryTenant',
      },
      'account': <String, dynamic>{
        'id': accountId ?? id,
        'accountNumber': 'RA-${accountId ?? id}',
        'displayName': id,
        'isActive': true,
      },
      'activeContract': null,
      'members': <dynamic>[],
    };

List<Map<String, dynamic>> _accountListJson(String id, [String? secondId]) =>
    <Map<String, dynamic>>[
      <String, dynamic>{
        'id': id,
        'accountNumber': 'RA-$id',
        'displayName': 'Account $id',
      },
      if (secondId != null)
        <String, dynamic>{
          'id': secondId,
          'accountNumber': 'RA-$secondId',
          'displayName': 'Account $secondId',
        },
    ];
