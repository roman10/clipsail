import 'package:flutter/material.dart';

import 'app/converter_app.dart';
import 'l10n/app_language.dart';
import 'legal/supplemental_licenses.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerSupplementalLicenses();

  LanguagePreference? languagePreference;
  try {
    languagePreference = await LanguagePreference.open();
  } catch (_) {
    // The app can still follow the system language if storage is unavailable.
  }
  final language = await languagePreference?.read();
  runApp(
    ConverterApp(
      initialLanguage: language,
      saveLanguage: (value) async {
        final preference = languagePreference ??=
            await LanguagePreference.open();
        await preference.write(value);
      },
    ),
  );
}
