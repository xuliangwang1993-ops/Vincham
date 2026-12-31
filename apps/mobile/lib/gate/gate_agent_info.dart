class GateAgentInfo {
  const GateAgentInfo({
    required this.agentId,
    this.displayName,
    required this.transport,
    required this.online,
    required this.micHandoff,
  });

  final String agentId;
  final String? displayName;
  final String transport;
  final bool online;
  final bool micHandoff;

  String get label =>
      (displayName != null && displayName!.isNotEmpty) ? displayName! : agentId;
}
