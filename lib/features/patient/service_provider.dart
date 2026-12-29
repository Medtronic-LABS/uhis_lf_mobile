import 'dart:convert';

/// Who performed a visit (LEAP-329): "Name (role)", as Spice
/// `AssessmentUtil.formatServiceProviderDisplay`. The backend fills
/// `serviceProvidedByName` / `serviceProvidedByRole` on each
/// member-assessment-history row from the visit's practitioner. Returns
/// null when neither is known.
String? serviceProviderLabel(Map<String, dynamic> rawJson) {
  final name = _field(rawJson, 'serviceProvidedByName');
  final role = serviceProviderRoleLabel(
    _field(rawJson, 'serviceProvidedByRole'),
  );
  if (name != null && role != null) return '$name ($role)';
  return name ?? role;
}

/// SK, PO and FO as their short names (the ticket's labels); other roles
/// as the backend sends them (the role's display name, e.g. "Nurse").
String? serviceProviderRoleLabel(String? role) {
  final r = role?.trim();
  if (r == null || r.isEmpty) return null;
  final key = r.toUpperCase().replaceAll(RegExp(r'[\s_]'), '');
  return switch (key) {
    'SK' || 'SHASTIYAKORMI' || 'SHASTHYAKORMI' => 'SK',
    'PO' || 'PROGRAMORGANIZER' => 'PO',
    'FO' || 'FIELDORGANIZER' => 'FO',
    _ => r,
  };
}

/// The field from the row itself, or from a stored server payload under
/// `raw` (local `assessments` rows keep it there, as a map or JSON text).
String? _field(Map<String, dynamic> rawJson, String key) {
  final direct = _text(rawJson[key]);
  if (direct != null) return direct;
  var nested = rawJson['raw'];
  if (nested is String) {
    try {
      nested = jsonDecode(nested);
    } on FormatException {
      return null;
    }
  }
  return nested is Map ? _text(nested[key]) : null;
}

String? _text(Object? v) {
  final t = v?.toString().trim();
  return t == null || t.isEmpty ? null : t;
}
