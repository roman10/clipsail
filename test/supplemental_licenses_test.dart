import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/legal/supplemental_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'iOS shows native LGPL/JPEG notices without Android-only inputs',
    () async {
      final entries = await supplementalLicenses(TargetPlatform.iOS).toList();
      final names = entries.expand((e) => e.packages).toSet();
      expect(
        names,
        containsAll([
          'FFmpeg native libraries',
          'FFmpegKitNext native libraries',
          'LAME MP3 encoder',
          'Independent JPEG Group (FFmpeg)',
        ]),
      );
      expect(names.any((name) => name.startsWith('androidx.')), isFalse);
      expect(names, isNot(contains('CPU-features native support')));
      expect(
        names.any(
          (name) =>
              name.startsWith('com.google.android.play:') ||
              name.startsWith('com.google.android.gms:') ||
              name.startsWith('com.android.billingclient:') ||
              name.startsWith('com.google.android.datatransport:') ||
              name.startsWith('javax.inject:'),
        ),
        isFalse,
      );
      final ffmpeg = entries.firstWhere(
        (e) => e.packages.contains('FFmpeg native libraries'),
      );
      final text = ffmpeg.paragraphs.map((p) => p.text).join('\n');
      expect(text, contains('GNU LESSER GENERAL PUBLIC LICENSE'));
      expect(text, contains('Version 3, 29 June 2007'));
      expect(text, contains('GNU GENERAL PUBLIC LICENSE'));
    },
  );

  test(
    'Android retains source-file BSD copyrights and inherited Apache terms',
    () async {
      final entries = await supplementalLicenses(TargetPlatform.android)
          .toList();
      String textFor(String name) => entries
          .firstWhere((e) => e.packages.contains(name))
          .paragraphs
          .map((p) => p.text)
          .join('\n');
      expect(
        textFor('com.arthenica:smart-exception-java:0.2.1'),
        contains('Copyright (c) 2021, Taner Sener'),
      );
      expect(
        textFor(
          'com.google.guava:listenablefuture:9999.0-empty-to-avoid-conflict-with-guava',
        ),
        contains('Version 2.0, January 2004'),
      );
      for (final name in [
        'com.google.android.play:review:2.0.2',
        'com.google.android.play:core-common:2.0.4',
      ]) {
        expect(
          textFor(name),
          contains('Play Core Software Development Kit Terms of Service'),
        );
        expect(textFor(name), contains('Last modified: September 24, 2020'));
        expect(textFor(name), contains('Changes will not be retroactive.'));
        expect(textFor(name), contains('Section 10: General Provisions'));
        expect(
          textFor(name),
          contains(
            'the parties agree to remain silent regarding governing law and venue.',
          ),
        );
      }
      for (final name in [
        'com.android.billingclient:billing:9.1.0',
        'com.google.android.gms:play-services-base:18.5.0',
        'com.google.android.gms:play-services-basement:18.9.0',
        'com.google.android.gms:play-services-location:19.0.0',
        'com.google.android.gms:play-services-places-placereport:17.0.0',
        'com.google.android.gms:play-services-tasks:18.2.0',
      ]) {
        expect(
          textFor(name),
          contains(
            'This is the Android Software Development Kit License Agreement',
          ),
        );
        expect(textFor(name), contains('1. Introduction'));
        expect(textFor(name), contains('14.7'));
        expect(
          textFor(name),
          contains(
            'apply for injunctive remedies (or an equivalent type of urgent legal relief) in any jurisdiction.',
          ),
        );
        expect(textFor(name), contains('April 28, 2026'));
      }
      final names = entries.expand((e) => e.packages).toSet();
      expect(
        names,
        isNot(contains('com.google.android.gms:play-services-basement:18.4.0')),
      );
      expect(
        textFor('com.google.android.datatransport:transport-api:3.0.0'),
        contains('Copyright 2019 Google LLC'),
      );
      expect(
        textFor('com.google.android.datatransport:transport-api:3.0.0'),
        contains('Version 2.0, January 2004'),
      );
      expect(
        textFor('javax.inject:javax.inject:1'),
        contains('Copyright (C) 2009 The JSR-330 Expert Group'),
      );
      expect(
        textFor('javax.inject:javax.inject:1'),
        contains('Version 2.0, January 2004'),
      );
      expect(
        textFor('CPU-features native support'),
        contains('Apache License'),
      );
    },
  );
}
