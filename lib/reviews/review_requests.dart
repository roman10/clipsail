import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// An attempt says nothing about whether the store displayed a prompt or rating.
abstract interface class ReviewPlatform {
  Future<bool> prepare();
  Future<void> request();
}

class MethodReviewPlatform implements ReviewPlatform {
  MethodReviewPlatform({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('video_converter/reviews');
  final MethodChannel _channel;
  @override
  Future<bool> prepare() async =>
      await _channel.invokeMethod<bool>('prepare') ?? false;
  @override
  Future<void> request() => _channel.invokeMethod<void>('request');
}

/// Bounded installation-local policy, independent of satisfaction or payment.
class ReviewPolicy {
  ReviewPolicy({
    this.completions = const [],
    this.first,
    this.last,
    this.attempts = 0,
  });
  final List<String> completions;
  final DateTime? first, last;
  final int attempts;
  ReviewPolicy completed(String id, DateTime now) => completions.contains(id)
      ? this
      : ReviewPolicy(
          completions: [
            ...completions,
            id,
          ].skip(completions.length < 3 ? 0 : 1).toList(),
          first: first ?? now,
          last: last,
          attempts: attempts,
        );
  bool eligible(DateTime now) =>
      completions.length == 3 &&
      first != null &&
      !now.isBefore(first!.add(const Duration(days: 7))) &&
      attempts < 3 &&
      (last == null || !now.isBefore(last!.add(const Duration(days: 120))));
  ReviewPolicy reserve(DateTime now) => ReviewPolicy(
    completions: completions,
    first: first,
    last: now,
    attempts: attempts + 1,
  );
  Map<String, Object?> toJson() => {
    'version': 1,
    'completions': completions,
    'first': first?.toUtc().toIso8601String(),
    'last': last?.toUtc().toIso8601String(),
    'attempts': attempts,
  };
  factory ReviewPolicy.fromJson(Map<String, dynamic> value) {
    if (value.length != 5 ||
        value.keys.any(
          (key) => !{
            'version',
            'completions',
            'first',
            'last',
            'attempts',
          }.contains(key),
        ) ||
        value['version'] is! int ||
        value['version'] != 1) {
      throw const FormatException();
    }
    final ids = (value['completions'] as List).cast<String>();
    final attempts = value['attempts'] as int;
    final first = value['first'] == null
        ? null
        : DateTime.parse(value['first'] as String);
    final last = value['last'] == null
        ? null
        : DateTime.parse(value['last'] as String);
    if (ids.length > 3 ||
        ids.toSet().length != ids.length ||
        ids.any((id) => !RegExp(r'^[a-zA-Z0-9-]{1,96}$').hasMatch(id)) ||
        attempts < 0 ||
        attempts > 3 ||
        (ids.isEmpty != (first == null)) ||
        ((attempts == 0) != (last == null)) ||
        (last != null && last.isBefore(first!))) {
      throw const FormatException();
    }
    return ReviewPolicy(
      completions: ids,
      first: first,
      last: last,
      attempts: attempts,
    );
  }
}

/// No startup caller. A live verified completion and a foreground idle route
/// are both required. Errors suppress the optional request without UI or retry.
class ReviewRequests {
  ReviewRequests(
    this.file, {
    ReviewPlatform? platform,
    DateTime Function()? clock,
  }) : platform = platform ?? MethodReviewPlatform(),
       clock = clock ?? DateTime.now;
  final File file;
  final ReviewPlatform platform;
  final DateTime Function() clock;
  bool _active = false;
  Future<ReviewPolicy> _read() async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return ReviewPolicy();
    if (type != FileSystemEntityType.file || await file.length() > 2048) {
      throw const FormatException();
    }
    return ReviewPolicy.fromJson(
      jsonDecode(await file.readAsString()) as Map<String, dynamic>,
    );
  }

  Future<void> _write(ReviewPolicy policy) async {
    final temp = File('${file.path}.pending');
    if (await FileSystemEntity.type(temp.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FormatException();
    }
    await temp.create(exclusive: true);
    await temp.writeAsString(jsonEncode(policy.toJson()), flush: true);
    await temp.rename(file.path);
  }

  Future<void> consider(
    String id, {
    required Future<bool> Function() verify,
    required bool Function() canPresent,
    required Future<void> Function(Future<void> Function()) idle,
  }) async {
    if (_active || !canPresent()) return;
    _active = true;
    try {
      var reserved = false;
      await idle(() async {
        if (!canPresent() || !await verify() || !canPresent()) return;
        final now = clock().toUtc();
        final old = await _read();
        if (old.completions.contains(id)) return;
        var policy = old.completed(id, now);
        if (policy.eligible(now)) {
          policy = policy.reserve(now);
          reserved = true;
        }
        await _write(policy); // Durable reservation precedes any store call.
      });
      if (!reserved ||
          !canPresent() ||
          !await platform.prepare().timeout(const Duration(seconds: 5))) {
        return;
      }
      await idle(() async {
        if (canPresent()) {
          // Only wait for the channel acknowledgement, never store-flow completion.
          // A lost reply must not retain the app owner for an optional request.
          await platform.request().timeout(const Duration(seconds: 2));
        }
      });
    } catch (_) {
      // Corrupt policy, unavailable store and failed persistence fail closed.
    } finally {
      _active = false;
    }
  }
}
