import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import 'card_pack.dart';

/// The folder on the phone that holds card packs (`<app support>/packs/*.cardpack`). A pack dropped into this folder is
/// picked up on the next scan; the newest version of each pack id wins. Packs that fail verification are skipped and
/// reported, never used.
class PackStore {
  /// Bumped on every successful import, so a reader that cached its packs knows to load them again.
  static int revision = 0;

  /// Packs bundled in the app, copied into the folder on first run (never overwriting a file already there). A listed pack that is not in the build
  /// is skipped: trained packs are kept out of git, so a build may have none.
  static const seedAssets = ['assets/packs/anc_v9.cardpack'];

  static Future<Directory> directory() async {
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}/packs');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<PackScan> scan() async {
    final d = await directory();
    for (final asset in seedAssets) {
      final f = File('${d.path}/${asset.split('/').last}');
      if (await f.exists()) continue;
      final Uint8List bytes;
      try {
        bytes = (await rootBundle.load(asset)).buffer.asUint8List();
      } on FlutterError {
        continue; // the bundled pack is optional (it is not committed to git): packs are then added through Settings > Card packs
      }
      CardPack.fromBytes(bytes); // a damaged bundled pack must fail loudly, not be copied
      await f.writeAsBytes(bytes, flush: true);
    }
    return scanPackDir(d);
  }

  /// Installs a pack the user brought (picked from a file, shared, downloaded). It must pass the same verification as a bundled pack; one that
  /// fails is never installed, nor is one whose own held-out results show it cannot read ([PackTooWeakException]). An id and version that is already installed is refused, never overwritten. [into] is for tests.
  static Future<PackImport> importBytes(Uint8List bytes, {Directory? into}) async {
    final pack = CardPack.fromBytes(bytes); // throws PackException: a damaged or tampered pack stops here
    if (!pack.canRead) throw PackTooWeakException(pack.name, pack.version, pack.heldOutExact!); // its own test results say it cannot read
    final dir = into ?? await directory();
    if (!await dir.exists()) await dir.create(recursive: true);
    for (final e in await dir.list().toList()) {
      if (e is! File || !e.path.endsWith('.cardpack')) continue;
      try {
        final have = CardPack.fromBytes(await e.readAsBytes());
        if (have.id == pack.id && have.version == pack.version) {
          throw PackException('${pack.name} v${pack.version} is already installed: a pack is never overwritten');
        }
      } on PackException catch (x) {
        if (x.message.contains('already installed')) rethrow; // an unreadable file in the folder does not block a good import
      }
    }
    final name = '${pack.id}_v${pack.version}.cardpack';
    await File('${dir.path}/$name').writeAsBytes(bytes, flush: true);
    revision++;
    return PackImport(pack, name);
  }
}

/// A pack that was just installed.
class PackImport {
  final CardPack pack;
  final String file;
  const PackImport(this.pack, this.file);

  /// The pack records no held-out results, so nothing says how well it reads: the person is told to check its readings.
  bool get untested => pack.untested;
}

