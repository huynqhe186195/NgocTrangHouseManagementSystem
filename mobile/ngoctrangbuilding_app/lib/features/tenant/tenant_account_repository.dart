import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import 'tenant_account_models.dart';

typedef JsonGetter = Future<dynamic> Function(String path);

class TenantAccountRepository {
  TenantAccountRepository(this._getJson);

  factory TenantAccountRepository.fromApi(ApiClient api) =>
      TenantAccountRepository(api.getJson);

  final JsonGetter _getJson;

  Future<List<TenantMobileAccountSummary>> getAccounts() async {
    final payload = await _getJson('/api/mobile/rental-account');
    if (payload is! List ||
        payload.any((item) => item is! Map<String, dynamic>)) {
      throw const ApiException(
        message: 'Máy chủ trả về danh sách tài khoản thuê không hợp lệ.',
        code: 'Common:InvalidRentalAccountList',
      );
    }
    final accounts = payload
        .cast<Map<String, dynamic>>()
        .map(TenantMobileAccountSummary.fromJson)
        .toList(growable: false);
    final ids = <String>{};
    if (accounts.any((account) => !ids.add(account.id))) {
      throw const ApiException(
        message: 'Máy chủ trả về danh sách tài khoản thuê trùng lặp.',
        code: 'Common:DuplicateRentalAccountList',
      );
    }
    return accounts;
  }

  Future<TenantMobileOverview> getAccount(String accountId) async {
    final normalizedId = accountId.trim();
    if (normalizedId.isEmpty ||
        normalizedId != accountId ||
        normalizedId.contains('/') ||
        normalizedId.contains('\\') ||
        normalizedId.contains('?') ||
        normalizedId.contains('#') ||
        normalizedId.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
      throw const ApiException(
        message: 'Tài khoản thuê được chọn không hợp lệ.',
        code: 'Common:InvalidRentalAccountId',
      );
    }
    final payload = await _getJson(
      '/api/mobile/rental-account/${Uri.encodeComponent(normalizedId)}',
    );
    if (payload is! Map<String, dynamic>) {
      throw const ApiException(
        message: 'Máy chủ trả về phạm vi tài khoản thuê không hợp lệ.',
        code: 'Common:InvalidRentalAccountOverview',
      );
    }
    final overview = TenantMobileOverview.fromJson(payload);
    if (overview.account.id != accountId) {
      throw const ApiException(
        message: 'Máy chủ trả về sai tài khoản thuê đã chọn.',
        code: 'Common:RentalAccountSelectionMismatch',
      );
    }
    return overview;
  }

  Future<TenantMobileOverview> getMe() async {
    final payload = await _getJson('/api/mobile/rental-account/me');
    if (payload is! Map<String, dynamic>) {
      throw const ApiException(
        message: 'Máy chủ trả về phạm vi tài khoản thuê không hợp lệ.',
        code: 'Common:InvalidRentalAccountOverview',
      );
    }
    return TenantMobileOverview.fromJson(payload);
  }
}
