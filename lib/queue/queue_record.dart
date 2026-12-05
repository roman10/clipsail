enum QueueMemberState {
  waiting,
  running,
  completed,
  failed,
  canceled,
  interrupted,
  removed,
}

class QueueMember {
  const QueueMember({
    required this.jobId,
    this.state = QueueMemberState.waiting,
  });
  final String jobId;
  final QueueMemberState state;
  QueueMember withState(QueueMemberState next) =>
      QueueMember(jobId: jobId, state: next);
  Map<String, Object?> toJson() => {'jobId': jobId, 'state': state.name};
  factory QueueMember.fromJson(Map<String, dynamic> json) {
    if (json.length != 2 ||
        !json.containsKey('jobId') ||
        !json.containsKey('state') ||
        json['jobId'] is! String ||
        !RegExp(r'^[a-z0-9-]{8,100}$').hasMatch(json['jobId'] as String)) {
      throw const FormatException('Invalid queue member');
    }
    return QueueMember(
      jobId: json['jobId'] as String,
      state: QueueMemberState.values.byName(json['state'] as String),
    );
  }
}

class QueueRecord {
  QueueRecord({
    required this.id,
    required Iterable<QueueMember> members,
    this.revision = 0,
    this.stopAfterCurrent = false,
  }) : members = List.unmodifiable(members);
  final String id;
  final List<QueueMember> members;
  final int revision;
  final bool stopAfterCurrent;
  int count(QueueMemberState state) =>
      members.where((member) => member.state == state).length;
  bool get hasWaiting => count(QueueMemberState.waiting) > 0;
  QueueRecord update({
    Iterable<QueueMember>? members,
    bool? stopAfterCurrent,
  }) => QueueRecord(
    id: id,
    members: members ?? this.members,
    revision: revision + 1,
    stopAfterCurrent: stopAfterCurrent ?? this.stopAfterCurrent,
  );
  Map<String, Object?> toJson() => {
    'version': 1,
    'id': id,
    'revision': revision,
    'stopAfterCurrent': stopAfterCurrent,
    'members': members.map((m) => m.toJson()).toList(),
  };
  factory QueueRecord.fromJson(Map<String, dynamic> json) {
    if (json.length != 5 ||
        json['version'] != 1 ||
        json['id'] is! String ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(json['id'] as String) ||
        json['revision'] is! int ||
        (json['revision'] as int) < 0 ||
        json['stopAfterCurrent'] is! bool) {
      throw const FormatException('Invalid queue record');
    }
    final members = (json['members'] as List)
        .map((m) => QueueMember.fromJson(m as Map<String, dynamic>))
        .toList();
    if (members.isEmpty ||
        members.length > 20 ||
        members.map((m) => m.jobId).toSet().length != members.length ||
        members.where((m) => m.state == QueueMemberState.running).length > 1) {
      throw const FormatException('Invalid queue membership');
    }
    return QueueRecord(
      id: json['id'] as String,
      members: members,
      revision: json['revision'] as int,
      stopAfterCurrent: json['stopAfterCurrent'] as bool,
    );
  }
}
