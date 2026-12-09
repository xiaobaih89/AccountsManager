import 'dart:io';

import 'package:accounts_manager/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_path_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    supportDir = Directory.systemTemp.createTempSync('am_conflict_flag_test');
    PathProviderPlatform.instance = FakePathProvider(supportDir.path);
  });

  tearDown(() {
    try {
      if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
    } catch (_) {/* ignore */}
  });

  test('完整同步结束后清空冲突标记，并通知监听者重绘', () async {
    final state = await AppState.bootstrap();
    await state.createVault('CorrectHorse1!');

    var notified = 0;
    state.addListener(() => notified++);

    // 模拟同步时发现的冲突标记（账号列表的 ⚠️ 就是读这个集合）
    state.cloudConflictGuids.addAll(['guid-a', 'guid-b']);
    expect(state.cloudConflictGuids, hasLength(2));

    final before = notified;
    state.clearCloudConflicts();

    expect(state.cloudConflictGuids, isEmpty, reason: '同步完成后不应残留标记');
    expect(notified, greaterThan(before), reason: '必须通知界面重绘，否则图标要等重启才消失');
  });

  test('标记为空时不做无谓通知', () async {
    final state = await AppState.bootstrap();
    await state.createVault('CorrectHorse1!');

    var notified = 0;
    state.addListener(() => notified++);

    state.clearCloudConflicts();
    expect(notified, 0);
  });
}
