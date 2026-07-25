import 'dart:convert';
import 'dart:io';

import 'package:flutter_skill/src/drivers/flutter_driver.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opt-in release gate against the running macOS application.
///
/// This uses the existing application container, configured Provider, media
/// library, and playback progress. It does not confirm or execute a plan.
void main() {
  final vmUri = Platform.environment['FLUTTER_SKILL_URI']?.trim() ?? '';
  final enabled =
      Platform.environment['FILMLY_AGENT_LIVE_E2E'] == '1' &&
      vmUri.startsWith('ws://');

  test(
    'uses the real Provider then renders actionable real-library results',
    () async {
      final client = FlutterSkillClient(vmUri);
      addTearDown(client.disconnect);
      await client.connect();

      await client.tap(key: 'sidebar_/agent');
      await _waitForKey(client, 'agent_request_input');

      // Provider connectivity check deliberately contains no library data and
      // requests no tool call.
      final providerReply =
          'Provider 真实连接 ${DateTime.now().microsecondsSinceEpoch}';
      await client.tap(key: 'agent_request_input');
      await client.enterText(
        'agent_request_input',
        '请只回答“$providerReply”，不要调用任何工具。',
      );
      final providerPrompt = await client.getTextValue('agent_request_input');
      if (providerPrompt?.contains(providerReply) != true) {
        throw StateError('The Provider prompt was not entered');
      }
      await client.tap(key: 'agent_gemini_plan_button');
      await _waitForExactText(
        client,
        providerReply,
        timeout: const Duration(seconds: 60),
      );
      await _waitForKey(client, 'agent_latest_response');
      await client.scrollTo(key: 'agent_latest_response');
      await _saveScreenshot(client, '01-provider-connected');

      // The second turn is handled by the shipped local tool router over the
      // real playback-progress repository. Result titles are not fixtures.
      await client.tap(key: 'agent_request_input');
      await client.enterText('agent_request_input', '继续看我上次没看完的');
      final localPrompt = await client.getTextValue('agent_request_input');
      if (localPrompt != '继续看我上次没看完的') {
        throw StateError('The local-library prompt was not entered');
      }
      await client.tap(key: 'agent_gemini_plan_button');
      await _waitForTurnToFinish(client);
      await _waitForTextEntryContaining(client, const [
        '部尚未看完的内容',
        '点击下方条目即可从上次位置继续',
      ]);
      await _waitForText(client, '播放 ');
      await _waitForKey(client, 'agent_latest_response');
      await client.scrollTo(key: 'agent_latest_response');
      await _saveScreenshot(client, '02-actionable-continue-watching');
    },
    timeout: const Timeout(Duration(seconds: 100)),
    skip: enabled
        ? false
        : 'Set FILMLY_AGENT_LIVE_E2E=1 and FLUTTER_SKILL_URI to run the real app gate.',
  );

  test(
    'runs the read-only Library Doctor against the real media library',
    () async {
      final client = FlutterSkillClient(vmUri);
      addTearDown(client.disconnect);
      await client.connect();

      await client.tap(key: 'sidebar_/agent');
      await _waitForKey(client, 'agent_request_input');
      await client.tap(key: 'agent_request_input');
      await client.enterText('agent_request_input', '检查一下我的影视库');
      if (await client.getTextValue('agent_request_input') != '检查一下我的影视库') {
        throw StateError('The Library Doctor prompt was not entered');
      }
      await client.tap(key: 'agent_gemini_plan_button');
      await _waitForTurnToFinish(client, timeout: const Duration(seconds: 75));
      await _waitForTextEntryContaining(client, const [
        'Library Doctor 已只读检查',
        '未分类普通视频',
        '不会修改媒体库或文件',
      ], timeout: const Duration(seconds: 75));
      await _waitForText(client, '确定');
      await _waitForText(client, '候选');
      await _waitForKey(client, 'agent_latest_response');
      await client.scrollTo(key: 'agent_latest_response');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await _saveScreenshot(client, '03-library-doctor-real');
    },
    timeout: const Timeout(Duration(seconds: 90)),
    skip: enabled
        ? false
        : 'Set FILMLY_AGENT_LIVE_E2E=1 and FLUTTER_SKILL_URI to run the real app gate.',
  );
}

Future<void> _waitForKey(
  FlutterSkillClient client,
  String key, {
  Duration timeout = const Duration(seconds: 12),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await client.getWidgetProperties(key) != null) return;
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }
  throw StateError('Timed out waiting for key: $key');
}

Future<void> _waitForText(
  FlutterSkillClient client,
  String expected, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final values = await client.getTextContent();
    final visibleText = values
        .whereType<Map>()
        .map((value) => value['text']?.toString() ?? '')
        .join('\n');
    if (visibleText.contains(expected)) return;
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }
  throw StateError('Timed out waiting for text: $expected');
}

Future<void> _waitForExactText(
  FlutterSkillClient client,
  String expected, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final values = await client.getTextContent();
    if (values.whereType<Map>().any(
      (value) => value['text']?.toString().trim() == expected,
    )) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }
  throw StateError('Timed out waiting for exact text: $expected');
}

Future<String?> _waitForTextEntryContaining(
  FlutterSkillClient client,
  List<String> expectedParts, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final values = await client.getTextContent();
    for (final value in values.whereType<Map>()) {
      final text = value['text']?.toString() ?? '';
      if (expectedParts.every(text.contains)) {
        return value['key']?.toString();
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }
  throw StateError(
    'Timed out waiting for text entry containing: ${expectedParts.join(', ')}',
  );
}

Future<void> _waitForTurnToFinish(
  FlutterSkillClient client, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final appearanceDeadline = DateTime.now().add(const Duration(seconds: 2));
  var appeared = false;
  while (DateTime.now().isBefore(appearanceDeadline)) {
    if (await client.getWidgetProperties('agent_thinking_indicator') != null) {
      appeared = true;
      break;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  if (!appeared) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return;
  }

  final completionDeadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(completionDeadline)) {
    if (await client.getWidgetProperties('agent_thinking_indicator') == null) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  throw StateError('Timed out waiting for the Agent turn to finish');
}

Future<void> _saveScreenshot(FlutterSkillClient client, String name) async {
  final encoded = await client.takeScreenshot();
  if (encoded == null) throw StateError('Could not capture screenshot: $name');
  final directory = Directory('/tmp/open-filmly-agent-live-e2e');
  await directory.create(recursive: true);
  await File('${directory.path}/$name.png').writeAsBytes(base64Decode(encoded));
}
