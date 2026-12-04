/// Offline guideline pack value types. Pure Dart: no Flutter, no I/O.
///
/// Mirrors the server's `guideline_pack.py` (`GuidelinePointer`,
/// `GuidelinePack`); the wire form is the pack entry served by the
/// guideline-packs endpoint, including its `scopes`.
library;

/// Trimester for a gestational age in weeks; null when unknown.
///
/// Weeks 1-12, 13-28, 29 onwards. Zero or negative counts as missing.
int? trimesterOf(int? weeks) {
  if (weeks == null || weeks < 1) return null;
  if (weeks <= 12) return 1;
  if (weeks <= 28) return 2;
  return 3;
}

/// One citable clinical statement.
class GuidelinePointer {
  GuidelinePointer({
    required this.id,
    required this.text,
    required this.section,
    this.bn,
    Set<int> trimesters = const {},
    this.minWeeks,
  }) : trimesters = Set.unmodifiable(trimesters);

  /// Throws [FormatException] for any malformed shape.
  factory GuidelinePointer.fromJson(Map<String, dynamic> json) {
    try {
      return GuidelinePointer(
        id: _string(json, 'id'),
        text: _string(json, 'text'),
        section: _string(json, 'section'),
        bn: json['bn'] as String?,
        trimesters: ((json['trimesters'] as List?) ?? const [])
            .cast<int>()
            .toSet(),
        minWeeks: json['minWeeks'] as int?,
      );
    } on TypeError catch (e) {
      throw FormatException('guideline pointer: malformed field ($e)');
    }
  }

  final String id;
  final String text;
  final String section;
  final String? bn;
  final Set<int> trimesters;
  final int? minWeeks;

  /// The wire entry this pointer was parsed from.
  Map<String, Object?> toJson() => {
    'id': id,
    'section': section,
    'text': text,
    'bn': bn,
    'trimesters': trimesters.toList()..sort(),
    'minWeeks': minWeeks,
  };

  bool get isStaged => trimesters.isNotEmpty || minWeeks != null;

  /// The tag as written in the pack, e.g. `T1,T3` or `W35+`.
  String get stageLabel => [
    for (final t in (trimesters.toList()..sort())) 'T$t',
    if (minWeeks != null) 'W$minWeeks+',
  ].join(',');

  /// Whether this pointer belongs to a visit at [weeks]. Unknown weeks: yes.
  bool appliesAt(int? weeks) {
    final trimester = trimesterOf(weeks);
    if (trimester == null) return true;
    if (trimesters.isNotEmpty && !trimesters.contains(trimester)) return false;
    final min = minWeeks;
    if (min != null && weeks! < min) return false;
    return true;
  }
}

/// One programme's guideline document, in document order.
class GuidelinePack {
  GuidelinePack({
    required this.programme,
    required this.packVersion,
    required this.packHash,
    required this.source,
    required List<GuidelinePointer> pointers,
    int? fullPointerCount,
    Map<String, Set<String>> scopes = const {},
    this.fetchedAt,
  }) : pointers = List.unmodifiable(pointers),
       fullPointerCount = fullPointerCount ?? pointers.length,
       scopes = Map.unmodifiable({
         for (final e in scopes.entries)
           e.key: Set<String>.unmodifiable(e.value),
       });

  /// Throws [FormatException] for any malformed shape.
  factory GuidelinePack.fromJson(Map<String, dynamic> json) {
    try {
      final rawScopes = (json['scopes'] as Map?) ?? const {};
      return GuidelinePack(
        programme: _string(json, 'programme'),
        packVersion: _string(json, 'packVersion'),
        packHash: _string(json, 'packHash'),
        source: _string(json, 'source'),
        pointers: [
          for (final p in (json['pointers'] as List? ?? const []))
            GuidelinePointer.fromJson(p as Map<String, dynamic>),
        ],
        scopes: {
          for (final e in rawScopes.entries)
            e.key as String: (e.value as List).cast<String>().toSet(),
        },
      );
    } on TypeError catch (e) {
      throw FormatException('guideline pack: malformed field ($e)');
    }
  }

  final String programme;
  final String packVersion;
  final String packHash;
  final String source;
  final List<GuidelinePointer> pointers;

  /// Pointer count of the whole pack this one was narrowed from.
  final int fullPointerCount;

  /// Wire tag (normalised, upper-case) -> the pointer ids it loads.
  final Map<String, Set<String>> scopes;

  /// When this device downloaded the pack; null for a pack not read from
  /// storage. Local metadata only: never part of [toJson] or the wire entry.
  final DateTime? fetchedAt;

  /// This pack stamped with its stored download time.
  GuidelinePack withFetchedAt(DateTime fetchedAt) => GuidelinePack(
    programme: programme,
    packVersion: packVersion,
    packHash: packHash,
    source: source,
    pointers: pointers,
    fullPointerCount: fullPointerCount,
    scopes: scopes,
    fetchedAt: fetchedAt,
  );

  /// The wire entry this pack was parsed from (whole packs only: the count
  /// is that of [pointers]).
  Map<String, Object?> toJson() => {
    'programme': programme,
    'packVersion': packVersion,
    'packHash': packHash,
    'source': source,
    'pointerCount': pointers.length,
    'scopes': {for (final e in scopes.entries) e.key: e.value.toList()..sort()},
    'pointers': [for (final p in pointers) p.toJson()],
  };

  /// A pack with no pointers has no guidance to give: it is never stored and
  /// never used for a care plan.
  bool get hasContent => pointers.isNotEmpty;

  GuidelinePointer? byId(String id) {
    for (final p in pointers) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// The subset of [ids] this pack does not contain, so a caller can report
  /// what [scopedTo] drops.
  Set<String> missingIds(Iterable<String> ids) {
    final known = {for (final p in pointers) p.id};
    return ids.toSet().difference(known);
  }

  /// This pack narrowed to [ids], in document order. Ids absent from the
  /// pack are dropped; see [missingIds].
  GuidelinePack scopedTo(Iterable<String> ids) {
    final wanted = ids.toSet();
    return _narrowed([
      for (final p in pointers)
        if (wanted.contains(p.id)) p,
    ]);
  }

  /// This pack without stage-tagged pointers outside [weeks]. Unchanged when
  /// the pack has no staged pointers or [weeks] is unknown.
  GuidelinePack forGestation(int? weeks) {
    if (!pointers.any((p) => p.isStaged) || trimesterOf(weeks) == null) {
      return this;
    }
    return _narrowed([
      for (final p in pointers)
        if (p.appliesAt(weeks)) p,
    ]);
  }

  GuidelinePack _narrowed(List<GuidelinePointer> kept) => GuidelinePack(
    programme: programme,
    packVersion: packVersion,
    packHash: packHash,
    source: source,
    pointers: kept,
    fullPointerCount: fullPointerCount,
    scopes: scopes,
    fetchedAt: fetchedAt,
  );
}

String _string(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is String) return value;
  throw FormatException('guideline pack: "$key" is missing or not a string');
}
