import 'package:material_ui/material_ui.dart';

import '../bridge/st_bridge.dart';
import '../components/st_card.dart';
import '../design/soundtitle_tokens.dart';
import '../port/email_inbox_stub.dart';
import '../port/incoming_verification.dart';
import '../port/otpauth_migration.dart';
import '../port/port_native_channels.dart';
import 'port_verify_page.dart';

/// Port 2FA Import, OCR, and Multi-Source Verification Hub.
class PortImportPage extends StatefulWidget {
  const PortImportPage({super.key});

  @override
  State<PortImportPage> createState() => _PortImportPageState();
}

class _PortImportPageState extends State<PortImportPage> {
  final TextEditingController _uriController = TextEditingController();
  final TextEditingController _manualIssuerController = TextEditingController();
  final TextEditingController _manualAccountController =
      TextEditingController();
  final TextEditingController _manualSecretController = TextEditingController();
  final TextEditingController _emailPasteController = TextEditingController();
  final StubEmailInboxAdapter _emailAdapter = StubEmailInboxAdapter();

  List<ImportedOtpAccount> _previewAccounts = const [];
  String _status = '';
  bool _busy = false;

  @override
  void dispose() {
    _uriController.dispose();
    _manualIssuerController.dispose();
    _manualAccountController.dispose();
    _manualSecretController.dispose();
    _emailPasteController.dispose();
    super.dispose();
  }

  void _parsePastedUri() {
    final parsed = OtpAuthCodec.parseAny(_uriController.text);
    setState(() {
      _previewAccounts = parsed;
      _status = parsed.isEmpty
          ? '未能解析出有效的 otpauth:// 或 Google Authenticator otpauth-migration:// 账号'
          : '已解析出 ${parsed.length} 个账号，请点击「确认导入保险库」';
    });
  }

  void _addManualSecret() {
    final secret = _manualSecretController.text.toUpperCase().replaceAll(
      RegExp(r'[^A-Z2-7]'),
      '',
    );
    if (secret.length < 8) {
      setState(() => _status = '请输入有效的 Base32 密钥（至少 8 位）');
      return;
    }
    final acc = ImportedOtpAccount(
      issuer: _manualIssuerController.text.trim(),
      accountName: _manualAccountController.text.trim().isEmpty
          ? 'Manual Account'
          : _manualAccountController.text.trim(),
      secretBase32: secret,
    );
    setState(() {
      _previewAccounts = [..._previewAccounts, acc];
      _manualSecretController.clear();
      _status = '已加入待导入列表（共 ${_previewAccounts.length} 个）';
    });
  }

  Future<void> _scanQrOrOcr({
    required bool fromCamera,
    required bool forOcrVerify,
  }) async {
    setState(() {
      _busy = true;
      _status = fromCamera ? '正在打开相机识别...' : '正在打开相册选择截图...';
    });
    final res = await PortNativeChannels.scanImage(fromCamera: fromCamera);
    if (!mounted) return;
    setState(() => _busy = false);

    if (!res.ok) {
      setState(() => _status = res.message);
      return;
    }

    if (!forOcrVerify && res.qrPayloads.isNotEmpty) {
      final all = <ImportedOtpAccount>[];
      for (final qr in res.qrPayloads) {
        all.addAll(OtpAuthCodec.parseAny(qr));
      }
      if (all.isNotEmpty) {
        setState(() {
          _previewAccounts = all;
          _status = '二维码识别成功：共解析 ${all.length} 个 TOTP 账号';
        });
        return;
      }
    }

    if (res.ocrText.isNotEmpty) {
      final code = VerificationCodeParser.extractCode(res.ocrText);
      final incoming = IncomingVerification(
        id: 'ocr_${DateTime.now().microsecondsSinceEpoch}',
        source: fromCamera
            ? IncomingVerificationSource.ocrCamera
            : IncomingVerificationSource.ocrScreenshot,
        rawText: res.ocrText,
        extractedCode: code,
        receivedAt: DateTime.now(),
      );
      await _openVerify(incoming);
      return;
    }

    setState(() => _status = '未在图片中识别到二维码或验证码文字');
  }

  Future<void> _importAllPreview() async {
    if (_previewAccounts.isEmpty) return;
    setState(() {
      _busy = true;
      _status = '正在导入 ${_previewAccounts.length} 个账号到 Rust 保险库并同步至 iOS 自动填充...';
    });
    int imported = 0;
    for (final acc in _previewAccounts) {
      try {
        await StBridge.totpImportAccount(acc.toOtpAuthUri());
        imported++;
      } on Object {
        // Continue importing remaining accounts in batch.
      }
    }
    final synced = await PortNativeChannels.syncCredentialProviderAccounts(
      _previewAccounts,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _previewAccounts = const [];
      _uriController.clear();
      _status =
          '已导入 $imported 个账号到保险库${synced ? "，并已同步至 iOS 18 验证码自动填充扩展" : "（iOS 自动填充同步需在真机运行）"}。';
    });
  }

  Future<void> _openVerify(IncomingVerification incoming) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PortVerifyPage(incoming: incoming),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ListView(
      padding: const EdgeInsets.fromLTRB(StSpace.page, 10, StSpace.page, 28),
      children: [
        const Text('Port 导入、OCR 与多来源核验', style: StType.display),
        const SizedBox(height: 6),
        const Text('扫码、截图与验证码识别', style: StType.subtitle),
        const SizedBox(height: 18),
        // 1. Camera / Gallery QR & OCR
        StCard(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.cardPad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('扫码 / 截图导入与图片验证码 OCR', style: StType.title),
                const SizedBox(height: StSpace.xs),
                Text(
                  '支持网站绑定二维码、Google Authenticator 批量导出二维码（otpauth-migration://），以及直接识别图片型验证码。',
                  style: StType.caption,
                ),
                const SizedBox(height: StSpace.sm),
                Wrap(
                  spacing: StSpace.sm,
                  runSpacing: StSpace.sm,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _scanQrOrOcr(
                              fromCamera: true,
                              forOcrVerify: false,
                            ),
                      icon: const Icon(Icons.qr_code_scanner_rounded),
                      label: const Text('相机扫码导入'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _scanQrOrOcr(
                              fromCamera: false,
                              forOcrVerify: false,
                            ),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('相册截图扫码'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _scanQrOrOcr(
                              fromCamera: false,
                              forOcrVerify: true,
                            ),
                      icon: const Icon(Icons.document_scanner_outlined),
                      label: const Text('截图 OCR 读码'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),

        // 2. Paste otpauth:// or otpauth-migration:// + Manual Secret
        StCard(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.cardPad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('粘贴链接或手动输入密钥', style: StType.title),
                const SizedBox(height: StSpace.sm),
                TextField(
                  controller: _uriController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: '粘贴 otpauth://totp/... 或 otpauth-migration://offline?data=...',
                  ),
                ),
                const SizedBox(height: StSpace.sm),
                OutlinedButton(
                  onPressed: _parsePastedUri,
                  child: const Text('解析导入链接'),
                ),
                const Divider(height: 24),
                TextField(
                  controller: _manualIssuerController,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: '服务商名称（如 GitHub / AWS）',
                  ),
                ),
                const SizedBox(height: StSpace.sm),
                TextField(
                  controller: _manualAccountController,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: '账号（如邮箱）',
                  ),
                ),
                const SizedBox(height: StSpace.sm),
                TextField(
                  controller: _manualSecretController,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: 'Base32 密钥（无法扫码时网站提供）',
                  ),
                ),
                const SizedBox(height: StSpace.sm),
                OutlinedButton(
                  onPressed: _addManualSecret,
                  child: const Text('加入待导入列表'),
                ),
                if (_previewAccounts.isNotEmpty) ...[
                  const SizedBox(height: StSpace.md),
                  Text(
                    '待导入账号（${_previewAccounts.length}）',
                    style: StType.title,
                  ),
                  for (final acc in _previewAccounts)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.key_outlined),
                      title: Text(
                        acc.issuer.isEmpty
                            ? acc.accountName
                            : '${acc.issuer} · ${acc.accountName}',
                      ),
                      subtitle: Text(
                        '当前码预览：${DartTotpEngine.generate(acc.secretBase32, digits: acc.digits, period: acc.period)}',
                      ),
                    ),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _busy ? null : _importAllPreview,
                      child: const Text('确认导入保险库并同步自动填充'),
                    ),
                  ),
                ],
                if (_status.isNotEmpty) ...[
                  const SizedBox(height: StSpace.sm),
                  Text(_status, style: StType.body),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),

        // 3. Other Incoming 2FA Sources (Email, One-Time Link, Voice Readout, Reminder-Only)
        StCard(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.cardPad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('拉回 Port 统一核验的其他 2FA 来源', style: StType.title),
                const SizedBox(height: StSpace.xs),
                Text(
                  '邮箱自动拉取状态：${_emailAdapter.adapterName}',
                  style: StType.caption,
                ),
                const SizedBox(height: StSpace.sm),
                TextField(
                  controller: _emailPasteController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: '粘贴邮件验证码内容或一次性登录链接，点击下方进入统一核验',
                  ),
                ),
                const SizedBox(height: StSpace.sm),
                Wrap(
                  spacing: StSpace.sm,
                  runSpacing: StSpace.sm,
                  children: [
                    FilledButton.icon(
                      onPressed: () {
                        final txt = _emailPasteController.text.trim();
                        if (txt.isEmpty) return;
                        _openVerify(
                          StubEmailInboxAdapter.parsePastedEmail(body: txt),
                        );
                      },
                      icon: const Icon(Icons.mark_email_read_outlined),
                      label: const Text('核验邮件码 / 一次性链接'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _openVerify(
                        IncomingVerification(
                          id: 'voice_${DateTime.now().microsecondsSinceEpoch}',
                          source: IncomingVerificationSource.voiceReadout,
                          note: '适用于语音电话播报、银行实体令牌、WhatsApp/Telegram 验证码',
                          receivedAt: DateTime.now(),
                        ),
                      ),
                      icon: const Icon(Icons.record_voice_over_outlined),
                      label: const Text('语音口播/令牌核验'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _openVerify(
                        IncomingVerification(
                          id: 'rem_${DateTime.now().microsecondsSinceEpoch}',
                          source: IncomingVerificationSource.reminderOnly,
                          note: '推送确认、数字匹配、Passkey、YubiKey 或银行端内验证（不强行接管，完成后返回原应用）',
                          receivedAt: DateTime.now(),
                        ),
                      ),
                      icon: const Icon(Icons.notifications_active_outlined),
                      label: const Text('推送/通行密钥/银行协助'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
