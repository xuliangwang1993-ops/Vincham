import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/components/port_green_key_badge.dart';
import 'package:soundtitle/design/soundtitle_tokens.dart';
import 'package:soundtitle/pages/port_verify_page.dart';
import 'package:soundtitle/port/incoming_verification.dart';
import 'package:soundtitle/port/port_backend_client.dart';

const MethodChannel _mediaChannel = MethodChannel('vincham.port/media');

IncomingVerification _sampleSmsIncoming() => IncomingVerification(
  id: 'sms_flow_1',
  source: IncomingVerificationSource.smsDeepLink,
  rawText: '【测试银行】您的验证码是 482913，5分钟内有效。',
  extractedCode: '482913',
  sourceApp: 'Safari',
  returnTarget: const ReturnTarget(
    appName: 'Safari',
    urlScheme: 'x-web-search://',
  ),
  receivedAt: DateTime(2027, 1, 1, 5, 20),
);

Uint8List _fakeWavBytes() => Uint8List.fromList(utf8.encode('RIFFfakeWAVE'));

http.Response _jsonResponse(Map<String, dynamic> body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  final List<String> clipboardWrites = <String>[];
  int startCalls = 0;
  int stopCalls = 0;

  setUp(() {
    clipboardWrites.clear();
    startCalls = 0;
    stopCalls = 0;

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      switch (call.method) {
        case 'startRecording':
          startCalls++;
          return <String, dynamic>{'ok': true, 'message': '正在录音'};
        case 'stopRecording':
          stopCalls++;
          return <String, dynamic>{
            'ok': true,
            'bytes': _fakeWavBytes(),
            'message': '录音完成',
          };
        case 'getCoarseLocation':
          return 'Sydney';
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments;
        if (args is Map && args['text'] is String) {
          clipboardWrites.add(args['text'] as String);
        }
      }
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pumpVerifyPage(
    WidgetTester tester, {
    required PortBackendClient client,
    required IncomingVerification incoming,
    Future<bool> Function(String url)? onOpenReturnUrl,
  }) async {
    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: PortVerifyPage(
          incoming: incoming,
          backendClient: client,
          autoStartRecording: false,
          deviceId: 'test-device-1',
          onOpenReturnUrl: onOpenReturnUrl,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> recordAndSubmit(WidgetTester tester) async {
    final startBtn = find.text('开始录音朗读');
    await tester.ensureVisible(startBtn);
    await tester.tap(startBtn);
    await tester.pumpAndSettle();

    final submitBtn = find.text('说完并提交核验');
    await tester.ensureVisible(submitBtn);
    await tester.tap(submitBtn);
    await tester.pumpAndSettle();
  }

  group('红钥匙流程（PortVerifyPage 统一完整验证码 + 录音核验）', () {
    testWidgets('1. 红钥匙主路径：完整验证码录音提交后写入剪贴板并跳回目标应用', (tester) async {
      // 说明：源码中的 PortVerifyPage 未按 PortKeyStatus.stage 做三阶段分流，
      // 这里测的是实际存在的统一完整验证码 + 录音 STT/声纹核验主路径。
      final capturedRequests = <http.Request>[];
      final mockHttp = MockClient((req) async {
        capturedRequests.add(req);
        return _jsonResponse({
          'ok': true,
          'unlocked': true,
          'status': 'allow',
          'code_ok': true,
          'code_reason': 'ok',
          'stt_text': '482913',
          'extracted_digits': '482913',
          'verified_code': '482913',
          'voiceprint_ok': true,
          'voiceprint_code': 'ok',
          'voiceprint_reason': 'matched',
          'voiceprint_score': 88.5,
          'pad_result': 'pass',
          'audit_seq': 42,
        });
      });
      final client = PortBackendClient(
        baseUrl: 'https://port.example.test',
        httpClient: mockHttp,
        sessionToken: 'tok_red_1',
      );
      String? returnedUrl;

      await pumpVerifyPage(
        tester,
        client: client,
        incoming: _sampleSmsIncoming(),
        onOpenReturnUrl: (url) async {
          returnedUrl = url;
          return true;
        },
      );

      await recordAndSubmit(tester);

      expect(startCalls, 1);
      expect(stopCalls, 1);
      expect(capturedRequests, hasLength(1));
      final req = capturedRequests.single;
      expect(req.method, 'POST');
      expect(req.url.path, '/api/verify/incoming');
      expect(req.headers['Authorization'], 'Bearer tok_red_1');
      expect(req.body, contains('name="expected_code"'));
      expect(req.body, contains('482913'));
      expect(req.body, contains('sms_deeplink'));
      expect(req.body, contains('test-device-1'));
      expect(req.body, contains('Sydney'));
      expect(req.body, contains('port-verify.wav'));

      expect(clipboardWrites, ['482913']);
      expect(returnedUrl, 'x-web-search://');
      expect(find.textContaining('已复制到剪贴板并跳回 Safari'), findsOneWidget);
      expect(find.textContaining('识别文本：482913'), findsOneWidget);
      expect(find.textContaining('声纹：88.5'), findsOneWidget);
      expect(find.textContaining('防伪(PAD)：pass'), findsOneWidget);
      expect(find.textContaining('审计链 #42'), findsOneWidget);
      expect(find.text('复制并返回 Safari'), findsOneWidget);
    });

    testWidgets('1b. 红钥匙主路径补充：未登录直接提交时阻止上传并提示先登录', (tester) async {
      int httpCalls = 0;
      final mockHttp = MockClient((req) async {
        httpCalls++;
        return _jsonResponse({'ok': false});
      });
      final client = PortBackendClient(
        baseUrl: 'https://port.example.test',
        httpClient: mockHttp,
      );
      String? returnedUrl;

      await pumpVerifyPage(
        tester,
        client: client,
        incoming: _sampleSmsIncoming(),
        onOpenReturnUrl: (url) async {
          returnedUrl = url;
          return true;
        },
      );

      await recordAndSubmit(tester);

      expect(httpCalls, 0);
      expect(clipboardWrites, isEmpty);
      expect(returnedUrl, isNull);
      expect(find.text('尚未登录 Port 后端，请先在上方输入访问口令登录后重试。'), findsOneWidget);
    });

    testWidgets('1c. 红钥匙主路径补充：行为漂移触发升级挑战并携带确认参数重提', (tester) async {
      final capturedBodies = <String>[];
      final mockHttp = MockClient((req) async {
        capturedBodies.add(req.body);
        if (capturedBodies.length == 1) {
          return _jsonResponse({
            'ok': false,
            'unlocked': false,
            'status': 'stepup',
            'code_ok': true,
            'code_reason': 'ok',
            'stt_text': '482913',
            'extracted_digits': '482913',
            'verified_code': '',
            'voiceprint_ok': true,
            'voiceprint_code': 'ok',
            'voiceprint_reason': 'matched',
            'stepup_required': true,
            'stepup': {
              'stepup_id': 'su_001',
              'challenge_code': '905124',
              'remaining_seconds': 120,
            },
            'drift': {
              'drift_score': 72.5,
              'threshold': 50.0,
              'stepup_required': true,
              'reasons': ['new_device'],
            },
          });
        }
        return _jsonResponse({
          'ok': true,
          'unlocked': true,
          'status': 'allow',
          'code_ok': true,
          'code_reason': 'ok',
          'stt_text': '905124',
          'extracted_digits': '905124',
          'verified_code': '482913',
          'voiceprint_ok': true,
          'voiceprint_code': 'ok',
          'voiceprint_reason': 'matched',
          'voiceprint_score': 91.0,
          'audit_seq': 43,
        });
      });
      final client = PortBackendClient(
        baseUrl: 'https://port.example.test',
        httpClient: mockHttp,
        sessionToken: 'tok_stepup',
      );
      String? returnedUrl;

      await pumpVerifyPage(
        tester,
        client: client,
        incoming: _sampleSmsIncoming(),
        onOpenReturnUrl: (url) async {
          returnedUrl = url;
          return true;
        },
      );

      await recordAndSubmit(tester);

      expect(find.text('升级验证（检测到行为漂移）'), findsOneWidget);
      expect(find.textContaining('905124'), findsWidgets);
      expect(clipboardWrites, isEmpty);
      expect(returnedUrl, isNull);

      final checkbox = find.text('我明确确认这是本人本次主动发起的验证操作');
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();

      await recordAndSubmit(tester);

      expect(capturedBodies, hasLength(2));
      expect(capturedBodies[1], contains('su_001'));
      expect(capturedBodies[1], contains('name="stepup_confirmed"'));
      expect(capturedBodies[1], contains('true'));
      expect(clipboardWrites, ['482913']);
      expect(returnedUrl, 'x-web-search://');
      expect(find.text('升级验证（检测到行为漂移）'), findsNothing);
    });

    testWidgets('2. 红钥匙失败路径：验证码错误时展示失败原因且不写剪贴板不跳回', (tester) async {
      final mockHttp = MockClient(
        (req) async => _jsonResponse({
          'ok': false,
          'unlocked': false,
          'status': 'deny',
          'code_ok': false,
          'code_reason': '口播验证码与短信验证码不一致',
          'stt_text': '111111',
          'extracted_digits': '111111',
          'verified_code': '',
          'voiceprint_ok': true,
          'voiceprint_code': 'ok',
          'voiceprint_reason': 'matched',
          'voiceprint_score': 85.0,
          'audit_seq': 44,
        }),
      );
      final client = PortBackendClient(
        baseUrl: 'https://port.example.test',
        httpClient: mockHttp,
        sessionToken: 'tok_red_fail',
      );
      String? returnedUrl;

      await pumpVerifyPage(
        tester,
        client: client,
        incoming: _sampleSmsIncoming(),
        onOpenReturnUrl: (url) async {
          returnedUrl = url;
          return true;
        },
      );

      await recordAndSubmit(tester);

      expect(find.text('核验未通过：口播验证码与短信验证码不一致'), findsOneWidget);
      expect(clipboardWrites, isEmpty);
      expect(returnedUrl, isNull);
      expect(find.text('复制并返回 Safari'), findsNothing);
    });

    testWidgets('2b. 红钥匙失败路径：验证码通过但声纹未通过时展示声纹失败原因', (tester) async {
      final mockHttp = MockClient(
        (req) async => _jsonResponse({
          'ok': false,
          'unlocked': false,
          'status': 'deny',
          'code_ok': true,
          'code_reason': 'ok',
          'stt_text': '482913',
          'extracted_digits': '482913',
          'verified_code': '',
          'voiceprint_ok': false,
          'voiceprint_code': 'mismatch',
          'voiceprint_reason': '声纹分值低于阈值',
          'voiceprint_score': 41.2,
          'audit_seq': 45,
        }),
      );
      final client = PortBackendClient(
        baseUrl: 'https://port.example.test',
        httpClient: mockHttp,
        sessionToken: 'tok_vp_fail',
      );
      String? returnedUrl;

      await pumpVerifyPage(
        tester,
        client: client,
        incoming: _sampleSmsIncoming(),
        onOpenReturnUrl: (url) async {
          returnedUrl = url;
          return true;
        },
      );

      await recordAndSubmit(tester);

      expect(find.text('核验未通过：声纹分值低于阈值'), findsOneWidget);
      expect(clipboardWrites, isEmpty);
      expect(returnedUrl, isNull);
      expect(find.text('复制并返回 Safari'), findsNothing);
    });

    testWidgets('2c. 红钥匙失败路径：后端返回 HTTP 401 时提示未登录且不解锁', (tester) async {
      final mockHttp = MockClient(
        (req) async => _jsonResponse({'error': 'unauthorized'}, status: 401),
      );
      final client = PortBackendClient(
        baseUrl: 'https://port.example.test',
        httpClient: mockHttp,
        sessionToken: 'tok_expired',
      );
      String? returnedUrl;

      await pumpVerifyPage(
        tester,
        client: client,
        incoming: _sampleSmsIncoming(),
        onOpenReturnUrl: (url) async {
          returnedUrl = url;
          return true;
        },
      );

      await recordAndSubmit(tester);

      expect(find.text('核验未通过：请先使用访问口令登录 Vincham Port'), findsOneWidget);
      expect(clipboardWrites, isEmpty);
      expect(returnedUrl, isNull);
    });
  });

  group('黄钥匙流程（语义口令前置与降级）', () {
    test(
      '3. 黄钥匙主路径：每次语义口令前置流程',
      () {},
      skip:
          'lib/ 中未实现黄钥匙「每次语义口令前置」交互流程；' 'PortVerifyPage 未调用 getKeyStatus() 也无语义口令步骤，' '仅 PortKeyStatus 与静态徽章 PortGreenKeyBadge 定义了黄钥匙字段/文案。',
    );

    test(
      '4. 黄钥匙回退路径：口令失败/声纹未达标时的降级',
      () {},
      skip:
          'lib/ 中未实现黄钥匙口令失败或声纹未达标时的降级逻辑及状态机；' 'PortKeyStatus 仅做后端 JSON 反序列化，客户端无降级分支。',
    );

    test('黄钥匙已实现部分：PortKeyStatus.fromJson 解析 shadow_mode 与进度并做边界钳制', () {
      final yellow = PortKeyStatus.fromJson({
        'stage': 'yellow',
        'maturity_score': 0.68,
        'is_green': false,
        'shadow_mode': true,
        'usable_as_pass_credential': false,
        'yellow_progress': {
          'days_elapsed': 3.5,
          'days_required': 7,
          'agree_count': 8,
          'agree_required': 15,
        },
      });
      expect(yellow.stage, 'yellow');
      expect(yellow.maturityScore, 0.68);
      expect(yellow.isGreen, isFalse);
      expect(yellow.shadowMode, isTrue);
      expect(yellow.usableAsPassCredential, isFalse);
      expect(yellow.yellowDaysElapsed, 3.5);
      expect(yellow.yellowDaysRequired, 7);
      expect(yellow.yellowAgreeCount, 8);
      expect(yellow.yellowAgreeRequired, 15);

      final fallback = PortKeyStatus.fromJson({'maturity_score': 1.8});
      expect(fallback.stage, 'red');
      expect(fallback.maturityScore, 1.0);
      expect(fallback.yellowDaysRequired, 7);
      expect(fallback.yellowAgreeRequired, 15);

      final clampedLow = PortKeyStatus.fromJson({'maturity_score': -0.5});
      expect(clampedLow.maturityScore, 0.0);
    });

    testWidgets('三阶段静态徽章：PortGreenKeyBadge 渲染红/黄/绿文案与观察期提示', (tester) async {
      const redStatus = PortKeyStatus(
        stage: 'red',
        maturityScore: 0.2,
        isGreen: false,
        shadowMode: false,
        usableAsPassCredential: false,
      );
      const yellowStatus = PortKeyStatus(
        stage: 'yellow',
        maturityScore: 0.68,
        isGreen: false,
        shadowMode: true,
        usableAsPassCredential: false,
        yellowDaysElapsed: 3.5,
        yellowDaysRequired: 7,
        yellowAgreeCount: 8,
        yellowAgreeRequired: 15,
      );
      const greenStatus = PortKeyStatus(
        stage: 'green',
        maturityScore: 0.96,
        isGreen: true,
        shadowMode: false,
        usableAsPassCredential: true,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                PortGreenKeyBadge(status: redStatus),
                PortGreenKeyBadge(status: yellowStatus),
                PortGreenKeyBadge(status: greenStatus),
              ],
            ),
          ),
        ),
      );

      expect(find.text('红钥匙（声纹成长期） · 20%'), findsOneWidget);
      expect(find.text('黄钥匙（影子验证观察期） · 68%'), findsOneWidget);
      expect(find.text('绿钥匙（可作单步通行凭证） · 96%'), findsOneWidget);
      expect(find.textContaining('安全期：3.5/7 天'), findsOneWidget);
      expect(find.textContaining('8/15 次'), findsOneWidget);
      expect(find.textContaining('安全期：'), findsOneWidget);
    });
  });

  group('绿钥匙流程（简洁模式与短信兜底）', () {
    test(
      '5. 绿钥匙主路径：「说句话」简洁模式',
      () {},
      skip:
          'lib/ 中未实现绿钥匙「说句话」简洁验证模式 UI 或后台比对逻辑；' 'PortVerifyPage 无阶段分支，且 PortGreenKeyBadge 在 lib/ 页面中尚未挂载。',
    );

    test(
      '6. 绿钥匙短信兜底：后台比对失败走短信',
      () {},
      skip: 'lib/ 中未实现后台比对失败后自动或手动切换至短信兜底的流程。',
    );

    test('绿钥匙已实现部分：getKeyStatus 请求 /api/key/status 并解析 green 阶段', () async {
      http.Request? captured;
      final mockHttp = MockClient((req) async {
        captured = req;
        return _jsonResponse({
          'stage': 'green',
          'maturity_score': 0.96,
          'is_green': true,
          'shadow_mode': false,
          'usable_as_pass_credential': true,
        });
      });
      final client = PortBackendClient(
        baseUrl: 'https://port.example.test/',
        httpClient: mockHttp,
        sessionToken: 'tok_green',
      );

      final status = await client.getKeyStatus();

      expect(captured?.method, 'GET');
      expect(captured?.url.toString(), 'https://port.example.test/api/key/status');
      expect(captured?.headers['Authorization'], 'Bearer tok_green');
      expect(status.stage, 'green');
      expect(status.maturityScore, 0.96);
      expect(status.isGreen, isTrue);
      expect(status.shadowMode, isFalse);
      expect(status.usableAsPassCredential, isTrue);
    });

    test('PortGreenKeyBadge.colorForScore 颜色插值遵循红/黄/绿阶段上限规则', () {
      expect(PortGreenKeyBadge.colorForScore(0.0, 'red'), StColors.redKey);
      expect(PortGreenKeyBadge.colorForScore(0.5, 'yellow'), StColors.warning);
      expect(PortGreenKeyBadge.colorForScore(0.95, 'green'), StColors.greenKey);
      // 非 green 阶段即使分数达到 0.95，也应停留在 yellow->green 的 0.75 插值上限，不变纯绿。
      expect(
        PortGreenKeyBadge.colorForScore(0.95, 'yellow'),
        Color.lerp(StColors.warning, StColors.greenKey, 0.75),
      );
    });
  });
}
