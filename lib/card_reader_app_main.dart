// Standalone entry for the card-reader experiment: identify a card from a photo (against every installed card pack), read it on the phone,
// and draw each cell with a border and the text read. Add card packs from inside the app. No sign-in or backend needed.
//   flutter run -t lib/card_reader_app_main.dart --flavor prod
import 'package:flutter/material.dart';

import 'features/visit/local_reader/ui/card_reader_screen.dart';

void main() => runApp(const CardReaderApp());

class CardReaderApp extends StatelessWidget {
  const CardReaderApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Card reader',
        theme: ThemeData(colorSchemeSeed: const Color(0xFF1F3A5F), useMaterial3: true),
        home: const CardReaderScreen(),
      );
}
