import 'package:flutter_test/flutter_test.dart';
import 'package:soundtitle/platform/local_agents.dart';

void main() {
  test('looksLikeAgent matches common agent apps', () {
    expect(looksLikeAgent('com.openai.chatgpt', 'ChatGPT'), isTrue);
    expect(looksLikeAgent('com.anthropic.claude', 'Claude'), isTrue);
    expect(looksLikeAgent('com.microsoft.copilot', 'Copilot'), isTrue);
    expect(looksLikeAgent('ai.perplexity.app.android', 'Perplexity'), isTrue);
    expect(looksLikeAgent('com.example.agent', 'My Agent'), isTrue);
  });

  test('looksLikeAgent ignores ordinary apps', () {
    expect(looksLikeAgent('com.android.chrome', 'Chrome'), isFalse);
    expect(looksLikeAgent('com.tencent.mm', '微信'), isFalse);
    expect(looksLikeAgent('com.google.android.gm', 'Gmail'), isFalse);
  });

  test('LocalAgent id is stable', () {
    const a = LocalAgent(packageName: 'com.openai.chatgpt', label: 'ChatGPT');
    expect(a.agentId, 'local:com.openai.chatgpt');
  });
}
