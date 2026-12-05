import '../media/media_types.dart';
import '../media/video_plan.dart';
import 'job_record.dart';

void _keys(Map<String, dynamic> json, Set<String> keys) {
  if (json.keys.any((key) => !keys.contains(key)) ||
      !keys.every(json.containsKey)) {
    throw const FormatException('Invalid job snapshot fields');
  }
}

String _id(dynamic value) {
  if (value is! String || !RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(value)) {
    throw const FormatException('Invalid snapshot identifier');
  }
  return value;
}

/// Initial admission position is immutable; the queue owns subsequent order.
class BatchSnapshot {
  const BatchSnapshot({
    required this.id,
    required this.position,
    required this.total,
  });
  final String id;
  final int position, total;
  Map<String, Object?> toJson() => {
    'id': id,
    'position': position,
    'total': total,
  };
  factory BatchSnapshot.fromJson(Map<String, dynamic> json) {
    _keys(json, {'id', 'position', 'total'});
    final id = _id(json['id']);
    final position = json['position'] as int, total = json['total'] as int;
    if (total < 2 || total > 20 || position < 0 || position >= total) {
      throw const FormatException('Invalid batch membership');
    }
    return BatchSnapshot(id: id, position: position, total: total);
  }
}

class PresetSnapshot {
  const PresetSnapshot({
    required this.id,
    required this.version,
    required this.name,
    required this.request,
  });
  final String id, name;
  final int version;
  final JobRequest request;
  Map<String, Object?> toJson() => {
    'id': id,
    'version': version,
    'name': name,
    'request': request.toJson(),
  };
  factory PresetSnapshot.fromJson(Map<String, dynamic> json) {
    _keys(json, {'id', 'version', 'name', 'request'});
    final id = _id(json['id']), name = json['name'] as String;
    final version = json['version'] as int;
    if (version < 1 || name.trim().isEmpty || name.length > 100) {
      throw const FormatException('Invalid preset snapshot');
    }
    return PresetSnapshot(
      id: id,
      version: version,
      name: name,
      request: JobRequest.fromJson(json['request'] as Map<String, dynamic>),
    );
  }
}

/// Resolved limits at admission; current runtime admission is still required.
class CapabilitySnapshot {
  CapabilitySnapshot({
    required Iterable<String> encoders,
    required this.maxLongEdge,
    required this.maxShortEdge,
    required this.maxFrameRate,
  }) : encoders = Set.unmodifiable(encoders);

  /// Admission evidence for the product's qualified encoder choices only.
  /// The runtime inventory can contain hundreds of unrelated codecs; persisting
  /// it exceeds the strict snapshot schema and adds no admission authority.
  /// Missing product encoders stay missing; callers must still re-admit their
  /// actual request against fresh runtime capabilities before creating a job.
  factory CapabilitySnapshot.forProduct(Iterable<String> availableEncoders) {
    final product = {
      for (final encoder in VideoEncoder.values) encoder.name,
      for (final target in AudioTarget.values) target.encoder,
    };
    return CapabilitySnapshot(
      encoders: availableEncoders.where(product.contains),
      maxLongEdge: 1920,
      maxShortEdge: 1080,
      maxFrameRate: 30,
    );
  }

  final Set<String> encoders;
  final int maxLongEdge, maxShortEdge, maxFrameRate;
  Map<String, Object?> toJson() => {
    'encoders': encoders.toList()..sort(),
    'maxLongEdge': maxLongEdge,
    'maxShortEdge': maxShortEdge,
    'maxFrameRate': maxFrameRate,
  };
  factory CapabilitySnapshot.fromJson(Map<String, dynamic> json) {
    _keys(json, {'encoders', 'maxLongEdge', 'maxShortEdge', 'maxFrameRate'});
    final encoders = (json['encoders'] as List).cast<String>();
    final long = json['maxLongEdge'] as int,
        short = json['maxShortEdge'] as int,
        fps = json['maxFrameRate'] as int;
    if (encoders.isEmpty ||
        encoders.length > 100 ||
        encoders.any((e) => !RegExp(r'^[a-zA-Z0-9_]{1,100}$').hasMatch(e)) ||
        long < 2 ||
        short < 2 ||
        short > long ||
        long > 8192 ||
        fps < 1 ||
        fps > 240) {
      throw const FormatException('Invalid capability snapshot');
    }
    return CapabilitySnapshot(
      encoders: encoders,
      maxLongEdge: long,
      maxShortEdge: short,
      maxFrameRate: fps,
    );
  }
}

enum EntitlementEvidence {
  free,
  internalPreview,
  verifiedStore,
  communityBuild,
}

/// Evidence at admission only. Never grants current access on restore/relaunch.
class EntitlementSnapshot {
  const EntitlementSnapshot({
    required this.evidence,
    required this.admittedAt,
    this.expiresAt,
  });
  final EntitlementEvidence evidence;
  final DateTime admittedAt;
  final DateTime? expiresAt;
  Map<String, Object?> toJson() => {
    'evidence': evidence.name,
    'admittedAt': admittedAt.toUtc().toIso8601String(),
    'expiresAt': expiresAt?.toUtc().toIso8601String(),
  };
  factory EntitlementSnapshot.fromJson(Map<String, dynamic> json) {
    _keys(json, {'evidence', 'admittedAt', 'expiresAt'});
    final admitted = DateTime.parse(json['admittedAt'] as String).toUtc();
    final expiry = json['expiresAt'] == null
        ? null
        : DateTime.parse(json['expiresAt'] as String).toUtc();
    if (expiry != null && !expiry.isAfter(admitted)) {
      throw const FormatException('Invalid entitlement dates');
    }
    return EntitlementSnapshot(
      evidence: EntitlementEvidence.values.byName(json['evidence'] as String),
      admittedAt: admitted,
      expiresAt: expiry,
    );
  }
}

class JobSnapshots {
  const JobSnapshots({
    this.batch,
    this.preset,
    this.capability,
    this.entitlement,
  });
  final BatchSnapshot? batch;
  final PresetSnapshot? preset;
  final CapabilitySnapshot? capability;
  final EntitlementSnapshot? entitlement;
  Map<String, Object?> toJson() => {
    'version': 1,
    if (batch != null) 'batch': batch!.toJson(),
    if (preset != null) 'preset': preset!.toJson(),
    if (capability != null) 'capability': capability!.toJson(),
    if (entitlement != null) 'entitlement': entitlement!.toJson(),
  };
  factory JobSnapshots.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1 ||
        json.keys.any(
          (key) => !{
            'version',
            'batch',
            'preset',
            'capability',
            'entitlement',
          }.contains(key),
        )) {
      throw const FormatException('Unsupported job snapshots');
    }
    return JobSnapshots(
      batch: json['batch'] == null
          ? null
          : BatchSnapshot.fromJson(json['batch'] as Map<String, dynamic>),
      preset: json['preset'] == null
          ? null
          : PresetSnapshot.fromJson(json['preset'] as Map<String, dynamic>),
      capability: json['capability'] == null
          ? null
          : CapabilitySnapshot.fromJson(
              json['capability'] as Map<String, dynamic>,
            ),
      entitlement: json['entitlement'] == null
          ? null
          : EntitlementSnapshot.fromJson(
              json['entitlement'] as Map<String, dynamic>,
            ),
    );
  }
}
