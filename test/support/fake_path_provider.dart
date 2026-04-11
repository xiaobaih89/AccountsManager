import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Widget/集成测试里没有真实 path_provider 通道时，避免 `getApplicationSupportDirectory()` 挂起。
class FakePathProvider extends Fake with MockPlatformInterfaceMixin implements PathProviderPlatform {
  FakePathProvider(this._root);
  final String _root;

  @override
  Future<String?> getTemporaryPath() async => _root;

  @override
  Future<String?> getApplicationCachePath() async => _root;

  @override
  Future<String?> getApplicationSupportPath() async => _root;

  @override
  Future<String?> getLibraryPath() async => _root;

  @override
  Future<String?> getApplicationDocumentsPath() async => _root;

  @override
  Future<String?> getExternalStoragePath() async => _root;

  @override
  Future<List<String>?> getExternalCachePaths() async => <String>[_root];

  @override
  Future<List<String>?> getExternalStoragePaths({StorageDirectory? type}) async => <String>[_root];

  @override
  Future<String?> getDownloadsPath() async => _root;
}
