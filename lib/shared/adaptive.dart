import 'package:flutter/material.dart';

/// True where screens should follow iOS conventions (tab bar, large titles,
/// inset grouped lists). Uses the theme's platform so tests can override it.
bool usesCupertino(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.iOS || TargetPlatform.macOS => true,
      _ => false,
    };
