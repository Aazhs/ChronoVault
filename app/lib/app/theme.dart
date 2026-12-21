import 'package:material_ui/material_ui.dart';

const _seed = Color(0xFF2F5D8A);

ThemeData buildTheme(Brightness brightness) => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(seedColor: _seed, brightness: brightness),
  visualDensity: VisualDensity.adaptivePlatformDensity,
);
