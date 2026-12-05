import 'package:flutter/material.dart';

import 'app/converter_app.dart';
import 'legal/supplemental_licenses.dart';

void main() {
  registerSupplementalLicenses();
  runApp(const ConverterApp());
}
