import 'incoming_verification.dart';

/// Pluggable adapter interface for pulling 2FA codes & one-time login links
/// from a user's mailbox (Port backend mailbox polling can plug in here later).
abstract class EmailInboxAdapter {
  String get adapterName;
  bool get isLiveBacked;

  /// Fetches recent unread verification emails as [IncomingVerification] items.
  Future<List<IncomingVerification>> fetchRecentVerifications();
}

/// Stub implementation used until the Port backend mailbox reader is wired.
/// Allows testing and manual paste/deep-link flows right away.
class StubEmailInboxAdapter implements EmailInboxAdapter {
  @override
  String get adapterName => '邮箱轮询接口（桩实现，待后端接通 IMAP/Zoho）';

  @override
  bool get isLiveBacked => false;

  @override
  Future<List<IncomingVerification>> fetchRecentVerifications() async =>
      const <IncomingVerification>[];

  /// Converts a manually pasted or Shortcuts-forwarded email body into an
  /// [IncomingVerification] carrying either an extracted code or a one-time link.
  static IncomingVerification parsePastedEmail({
    required String body,
    String subject = '',
    String sourceApp = '',
    ReturnTarget? returnTarget,
  }) {
    final code = VerificationCodeParser.extractCode(body);
    final link = VerificationCodeParser.extractOneTimeLink(body);
    final isLink = link.isNotEmpty && code.isEmpty;
    return IncomingVerification(
      id: 'email_${DateTime.now().microsecondsSinceEpoch}',
      source: isLink
          ? IncomingVerificationSource.oneTimeLink
          : IncomingVerificationSource.emailCode,
      rawText: body,
      extractedCode: code,
      oneTimeLink: link,
      sourceApp: sourceApp,
      returnTarget: returnTarget ?? KnownReturnTargets.matchByName(sourceApp),
      note: subject,
      receivedAt: DateTime.now(),
    );
  }
}
